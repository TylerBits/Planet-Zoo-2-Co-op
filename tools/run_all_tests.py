#!/usr/bin/env python3
"""Unified offline test & invariant runner for PZ2-Coop (run: python tools/run_all_tests.py).

Runs every offline verification check in one command with zero human intervention:
  1. Lua syntax check across all src/ovl_mod/*.lua
  2. C++ DLL selftest (build/proxy_dll/Release/pz2coop_selftest.exe)
  3. DLL vs Python UI overlay byte-for-byte check (test_ui_overlay.py)
  4. All Lua unit & integration tests (buildsync, regionsync, presence, menujoin, watersync,
     staffsync, notifications, two-peer and four-peer E2E wire simulators)
  5. Headless Node.js UI check (test_ui_js.mjs)
  6. Distribution & security invariants (CLAUDE.md rule 8: no Spacewar 480, no Frontier files in zip)
  7. Verification gate (verify_gate.py, live-runner stamp/nonce/build-hash checks, fixture chunk parser)

--quiet prints only failing checks (with their output) and one final line: PASS: N/N or FAIL: K/N.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import autotest_learn  # noqa: E402
import make_installer  # noqa: E402
import verify_gate  # noqa: E402

# Map dirty file substrings -> offline check labels for --fast incremental iteration.
FAST_CHECK_MAP: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("proxy_dll/", ("cpp selftest", "ui overlay (DLL vs Py)", "lua lint rules")),
    ("ovl_ui/", ("ui overlay (DLL vs Py)", "ui JS headless")),
    ("report_worker/", ("report worker",)),
    ("bridge", ("bridge ring", "two-peer E2E wire")),
    ("buildsync", ("buildsync", "two-peer E2E wire")),
    ("regionsync", ("regionsync", "mutation smoke check")),
    ("presence", ("presence + avatar 0x12",)),
    ("avatar", ("presence + avatar 0x12",)),
    ("menujoin", ("menujoin",)),
    ("pz2coop.ui.lua", ("menujoin", "ui commands")),
    ("saveguard", ("saveguard",)),
    ("watersync", ("watersync",)),
    ("terrainsync", ("terrainsync",)),
    ("staffsync", ("staffsync",)),
    ("animalsync", ("animalsync",)),
    ("mobsync", ("mobsync",)),
    ("visitorsync", ("visitorsync",)),
    ("physicssync", ("physicssync",)),
    ("researchsync", ("researchsync",)),
    ("opensync", ("opensync",)),
    ("parksync", ("parksync",)),
    ("educationsync", ("educationsync",)),
    ("careersync", ("careersync",)),
    ("conflictsync", ("drift + conflict",)),
    ("driftsync", ("drift + conflict",)),
    ("selfcheck", ("self-checks",)),
    ("actions", ("AAA locomotion & actions",)),
    ("vehicles", ("4-seat vehicles",)),
    ("seats", ("4-seat vehicles",)),
    ("notifications", ("notifications",)),
    ("make_installer", ("release checks", "release invariants")),
    ("build_ovl_mod", ("ui overlay (DLL vs Py)", "verify gate + live stamp")),
    ("anim_ovl", ("anim clip archive",)),
    ("build_jump_anim", ("anim clip archive", "verify gate + live stamp")),
    ("ual_jump", ("anim clip archive", "verify gate + live stamp")),
    ("pz2coopmanager", ("notifications", "two-peer E2E wire")),
    ("verify_gate", ("verify gate + live stamp",)),
    ("test_live_game", ("verify gate + live stamp",)),
    ("autotest_learn", ("autotest learning",)),
    ("pair", ("two-PC runner",)),
    ("peer", ("two-PC runner",)),
    ("seat_trace", ("seat trace summary",)),
    ("pdb_symbols", ("crash dump symbols",)),
    ("ovl_mod/", ("lua static refs", "lua lint rules")),
    ("lua_static_refs", ("lua static refs",)),
    ("lint_lua_rules", ("lua lint rules",)),
    ("analyze_2pc_logs", ("2-PC log correlator", "report triage")),
    ("triage_report", ("report triage",)),
    ("feature_status.md", ("status site sync",)),
    ("build_status_site", ("status site sync",)),
    ("status_short", ("status site sync",)),
)


LUA_BUILTINS = ("next", "pairs", "ipairs", "pcall", "xpcall", "tostring", "tonumber", "type", "select", "error", "assert",
                "rawget", "rawset", "setmetatable", "getmetatable", "unpack", "load", "loadstring", "require")


def uncaptured_builtins(src: str) -> list[str]:
    """Built-ins called without "local x = global.x": module() hides the globals, so they are nil in game."""
    code = re.sub(r'"(?:\\.|[^"\\\n])*"|--[^\n]*', "", src)
    return [name for name in LUA_BUILTINS
            if re.search(rf"(?<![\w.:]){name}\(", code) and not re.search(rf"\blocal {name}\b", src)]


def check_lua_syntax() -> tuple[bool, str]:
    import lupa

    rt = lupa.LuaRuntime()
    loader = rt.eval("function(s, n) return assert(load(s, n)) end")
    files = sorted((ROOT / "src" / "ovl_mod").glob("*.lua"))
    for p in files:
        src = p.read_text(encoding="utf-8")
        loader(src, p.name)
        for name in uncaptured_builtins(src):
            return False, f"{p.name}: calls {name}() without a local for it"
    return True, f"{len(files)} Lua files ok"


# An app id identifier (SteamAppId, kAppId, AppId_t) or RestartAppIfNecessary given Valve's Spacewar test id.
SPACEWAR = re.compile(r"(?i)(?:app_?id\w*|RestartAppIfNecessary)[^\n;]{1,16}\b480\b")


def check_invariants() -> tuple[bool, str]:
    issues: list[str] = []
    # Never reference Spacewar AppID 480 or ship steam_appid.txt
    for p in (ROOT / "src").rglob("*"):
        if p.is_file() and p.suffix.lower() in (".cpp", ".hpp", ".lua", ".js"):
            txt = p.read_text(encoding="utf-8", errors="ignore")
            if re.search(r"\bsteam_appid\.txt\b", txt):
                issues.append(f"steam_appid.txt referenced in {p.relative_to(ROOT)}")
            if SPACEWAR.search(txt):
                issues.append(f"Spacewar AppID 480 in {p.relative_to(ROOT)}")
    for zip_path in sorted((ROOT / "dist").glob("PZ2Coop*.zip")):
        with zipfile.ZipFile(zip_path) as z:
            issues += [f"banned file in dist/{zip_path.name}: {name}" for name in make_installer.banned_files(z.namelist())]
    if issues:
        return False, "; ".join(issues)
    return True, "release & security invariants clean"


def run_cmd(cmd: list[str], full: bool = False) -> tuple[bool, str]:
    res = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    out = (res.stdout.strip() or res.stderr.strip()).splitlines()
    if full and res.returncode != 0:
        return False, "\n".join((res.stdout.strip() + "\n" + res.stderr.strip()).strip().splitlines()[-40:])
    summary = out[-1] if out else f"exit {res.returncode}"
    return res.returncode == 0, summary


def selftest_command(exe: pathlib.Path, py: str) -> list[str] | None:
    """The built selftest; build_dll.py (build + selftest) when a C++ source is newer; None when never built."""
    if not exe.is_file():
        return None
    sources = [p for p in (ROOT / "src" / "proxy_dll").iterdir() if p.suffix in (".cpp", ".hpp")]
    if max(p.stat().st_mtime for p in sources) > exe.stat().st_mtime:
        return [py, "tools/build_dll.py"]
    return [str(exe)]


def _run_one(label: str, action: object, quiet: bool) -> tuple[str, bool, str, float]:
    t0 = time.monotonic()
    try:
        ok, msg = action() if callable(action) else run_cmd(action, full=quiet)
    except Exception as exc:
        ok, msg = False, str(exc)
    return label, ok, msg, time.monotonic() - t0


def _dirty_repo_files() -> list[str]:
    try:
        out = subprocess.run(["git", "status", "--short"], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return []
    files: list[str] = []
    for row in out.splitlines():
        if len(row) > 3:
            files.append(row[3:].strip().strip('"').replace("\\", "/"))
    return files


def select_fast_labels(all_labels: list[str], dirty_files: list[str]) -> list[str]:
    """Select only the offline checks relevant to currently dirty files (always includes lua syntax)."""
    chosen: set[str] = {"lua syntax"}
    for f in dirty_files:
        low = f.lower()
        for needle, labels in FAST_CHECK_MAP:
            if needle.lower() in low:
                chosen.update(labels)
    if len(chosen) == 1 and dirty_files:
        # Unknown/cross-cutting file changed -> fall back to all checks
        return list(all_labels)
    return [lbl for lbl in all_labels if lbl in chosen]


def main() -> int:
    parser = argparse.ArgumentParser(description="Offline test & invariant runner")
    parser.add_argument("--quiet", action="store_true", help="only failures plus one summary line")
    parser.add_argument("--fast", action="store_true", help="only run checks mapped to dirty files (never stamps)")
    parser.add_argument("--fail-fast", "-x", action="store_true", help="abort as soon as any check fails")
    parser.add_argument("--serial", action="store_true", help="run checks sequentially instead of in parallel")
    parser.add_argument("--workers", type=int, default=min(6, os.cpu_count() or 4), help="parallel worker count")
    args = parser.parse_args()
    quiet = args.quiet
    workers = 1 if args.serial else max(1, args.workers)
    t0 = time.monotonic()
    py = sys.executable
    selftest = ROOT / "build" / "proxy_dll" / "Release" / "pz2coop_selftest.exe"

    checks: list[tuple[str, object]] = [
        ("lua syntax", check_lua_syntax),
        ("cpp selftest", selftest_command(selftest, py)),
        ("ui overlay (DLL vs Py)", [py, "tools/test_ui_overlay.py"]),
        ("bridge ring", [py, "tools/test_bridge.py"]),
        ("buildsync", [py, "tools/test_buildsync.py"]),
        ("regionsync", [py, "tools/test_regionsync.py"]),
        ("presence + avatar 0x12", [py, "tools/test_presence.py"]),
        ("menujoin", [py, "tools/test_menujoin.py"]),
        ("saveguard", [py, "tools/test_saveguard.py"]),
        ("watersync", [py, "tools/test_watersync.py"]),
        ("terrainsync", [py, "tools/test_terrainsync.py"]),
        ("staffsync", [py, "tools/test_staffsync.py"]),
        ("animalsync", [py, "tools/test_animalsync.py"]),
        ("mobsync", [py, "tools/test_mobsync.py"]),
        ("visitorsync", [py, "tools/test_visitorsync.py"]),
        ("physicssync", [py, "tools/test_physicssync.py"]),
        ("researchsync", [py, "tools/test_researchsync.py"]),
        ("opensync", [py, "tools/test_opensync.py"]),
        ("parksync", [py, "tools/test_parksync.py"]),
        ("educationsync", [py, "tools/test_educationsync.py"]),
        ("careersync", [py, "tools/test_careersync.py"]),
        ("drift + conflict", [py, "tools/test_drift_conflict.py"]),
        ("self-checks", [py, "tools/test_selfcheck.py"]),
        ("ui commands", [py, "tools/test_ui_commands.py"]),
        ("AAA locomotion & actions", [py, "tools/test_actions.py"]),
        ("4-seat vehicles", [py, "tools/test_vehicles.py"]),
        ("notifications", [py, "tools/test_notifications.py"]),
        ("two-peer E2E wire", [py, "tools/test_two_peer_e2e.py"]),
        *((f"four-peer E2E wire {k + 1}/4", [py, "tools/test_four_peer_e2e.py", f"--shard={k}/4"]) for k in range(4)),
        ("ui JS headless", [shutil.which("node"), "tools/test_ui_js.mjs"] if shutil.which("node") else None),
        ("report worker", [shutil.which("node"), "tools/report_worker/test.mjs"] if shutil.which("node") else None),
        ("verify gate + live stamp", [py, "tools/test_verify_gate.py"]),
        ("two-PC runner", [py, "tools/test_pair.py"]),
        ("autotest learning", [py, "tools/test_autotest_learn.py"]),
        ("seat trace summary", [py, "tools/test_seat_trace.py"]),
        ("mutation smoke check", [py, "tools/test_assertion_quality.py"]),
        ("crash dump symbols", [py, "tools/test_pdb_symbols.py"]),
        ("lua static refs", [py, "tools/test_lua_static_refs.py"]),
        ("lua lint rules", [py, "tools/lint_lua_rules.py"]),
        ("anim clip archive", [py, "tools/anim_ovl.py"]),
        ("selene lint", [shutil.which("selene"), "src/ovl_mod"] if shutil.which("selene") else None),
        ("report triage", [py, "tools/triage_report.py", "--selftest"]),
        ("2-PC log correlator", [py, "tools/test_analyze_2pc_logs.py"]),
        ("status site sync", [py, "tools/build_status_site.py", "--check"]),
        ("release checks", [py, "tools/test_release_checks.py"]),
        ("release invariants", check_invariants),
    ]

    if args.fast:
        wanted = set(select_fast_labels([lbl for lbl, _ in checks], _dirty_repo_files()))
        checks = [(lbl, act) for lbl, act in checks if lbl in wanted]

    action_by_label = dict(checks)
    results_by_label: dict[str, tuple[bool, str, float]] = {}
    failures = ran = 0
    aborted = False

    def record_result(label: str, ok: bool, msg: str, sec: float) -> None:
        nonlocal failures, ran
        ran += 1
        results_by_label[label] = (ok, msg, sec)
        status = "PASS" if ok else "FAIL"
        if not ok or not quiet:
            print(f"{status} {label:24s} ({sec:.2f}s) {msg}")
        if not ok:
            failures += 1

    # Stage 1: fast serial gates (lua syntax ~0.2s; cpp selftest if it needs a DLL rebuild before ui overlay reads it)
    serial_first = ["lua syntax"]
    cpp_act = action_by_label.get("cpp selftest")
    if isinstance(cpp_act, list) and any("build_dll.py" in str(x) for x in cpp_act):
        serial_first.append("cpp selftest")

    for lbl in serial_first:
        if lbl not in action_by_label:
            continue
        act = action_by_label[lbl]
        if act is None:
            if not quiet:
                print(f"SKIP {lbl:24s} (tool/binary not available)")
            continue
        _, ok, msg, sec = _run_one(lbl, act, quiet)
        record_result(lbl, ok, msg, sec)
        if not ok and (args.fail_fast or lbl == "lua syntax"):
            aborted = True
            break

    # Stage 2: remaining checks, ordered by history (recently failed first, then slowest median first)
    if not aborted:
        remaining_labels = [lbl for lbl, _ in checks if lbl not in serial_first]
        ordered = autotest_learn.order_offline_checks(ROOT, remaining_labels)
        runnable: list[tuple[str, object]] = []
        for lbl in ordered:
            act = action_by_label[lbl]
            if act is None:
                if not quiet:
                    print(f"SKIP {lbl:24s} (tool/binary not available)")
                continue
            runnable.append((lbl, act))

        if workers == 1 or len(runnable) <= 1:
            for lbl, act in runnable:
                _, ok, msg, sec = _run_one(lbl, act, quiet)
                record_result(lbl, ok, msg, sec)
                if not ok and args.fail_fast:
                    break
        else:
            with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
                futs = {pool.submit(_run_one, lbl, act, quiet): lbl for lbl, act in runnable}
                for fut in concurrent.futures.as_completed(futs):
                    lbl, ok, msg, sec = fut.result()
                    record_result(lbl, ok, msg, sec)
                    if not ok and args.fail_fast:
                        for other in futs:
                            other.cancel()
                        break

    elapsed = time.monotonic() - t0
    autotest_learn.record_offline_run(
        ROOT,
        wall_s=elapsed,
        checks=[{"label": lbl, "ok": ok, "sec": sec} for lbl, (ok, _, sec) in results_by_label.items()],
        parallel_workers=workers,
        fast_mode=args.fast,
    )

    if failures == 0 and not args.fast:
        cpp_dirty = any(r.startswith("src/proxy_dll/") for r in verify_gate.dirty_production_files(ROOT))
        if selftest.is_file() or not cpp_dirty:  # changed C++ without a selftest run is not proven
            verify_gate.write_offline_stamp(ROOT)
    mode_tag = " [fast, not stamped]" if args.fast else ""
    if quiet:
        print(f"PASS: {ran}/{ran}{mode_tag}" if failures == 0 else f"FAIL: {failures}/{ran}{mode_tag}")
    else:
        print(f"\n{'ALL PASSED' if failures == 0 else f'{failures} FAILED'}{mode_tag} in {elapsed:.1f}s (workers={workers})")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
