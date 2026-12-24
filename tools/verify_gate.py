#!/usr/bin/env python3
"""Verification gate: workspace hashing, file-to-plan mapping and the Claude Code Stop hook.

Single source of truth for "was this mod code verified in the live game?":
  compute_mod_hash(root)   SHA-256 over every production mod/proxy/build source (what ships in the game).
  compute_test_hash(root)  SHA-256 over the live autotest driver and runner.
  build/verify_stamp.json  written ONLY by tools/test_live_game.py after an ALL PASSED run whose AUTOTEST_META
                           run_id and build_hash matched this workspace (see write_stamp / check_run_meta).
                           Never for a hot run (META hot=1: --warm, --case or --hot-logic).
  build/offline_stamp.json written ONLY by tools/run_all_tests.py after ALL PASSED for this workspace. Accepted
                           instead of a live PASS only while the live plan cannot run on this machine (game or
                           live fixtures missing, see live_blocker); the reply must still say it is unverified.
                           Files with an empty plan list in PLAN_RULES need only this stamp.

Usage:
  python tools/verify_gate.py               Stop hook: exit 0 = allow, exit 2 = block (reason on stderr, <= 3 lines)
  python tools/verify_gate.py --baseline    SessionStart hook: records production files already dirty for this
                                            session id (build/verify_sessions/); per-file baseline without git
  python tools/verify_gate.py --guard-stamp PreToolUse hook: blocks Edit/Write calls on build/verify_stamp.json

Dirty detection is git-anchored (changes against HEAD, untracked included), so a session restart never hides
unverified mod edits. Fail closed: a missing, unreadable or mismatched stamp blocks.
"""
from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import pathlib
import re
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]

STAMP_REL = "build/verify_stamp.json"
OFFLINE_STAMP_REL = "build/offline_stamp.json"
BASELINE_REL = "build/verify_baseline.json"
COUNTER_REL = "build/verify_gate_blocks.txt"
SESSIONS_REL = "build/verify_sessions"  # per-session list of production files already dirty at SessionStart
MAX_CONSECUTIVE_BLOCKS = 2
GENERATED_META = "pz2coop.build_meta.lua"

PLAN_RULES = {
    "src/ovl_mod/database.pz2coopluadatabase.lua": ["coop_ui"],
    "src/ovl_mod/pz2coop.regionsync.lua": ["mirror_place"],
    "src/ovl_mod/pz2coop.regionsync_logic.lua": ["mirror_place"],
    "src/ovl_mod/pz2coop.buildsync.lua": ["mirror_place", "build_water", "build_queue", "join_hold", "outpost_move"],
    "src/ovl_mod/pz2coop.bridge.lua": ["mirror_place", "build_queue", "join_hold"],
    "src/ovl_mod/pz2coop.watersync.lua": ["build_water", "lake_look"],
    "src/ovl_mod/pz2coop.terrainsync.lua": ["mirror_place"],
    "src/ovl_mod/pz2coop.conflictsync.lua": ["mirror_place"],
    "src/ovl_mod/pz2coop.saveguard.lua": ["join_hold"],
    "src/ovl_mod/managers.pz2coopmanager.lua": ["session_ledger", "join_hold", "guest_resync"],
    "src/ovl_mod/pz2coop.animalsync.lua": ["animal_staff", "animal_career", "animal_aquarium_career"],
    "src/ovl_mod/pz2coop.staffsync.lua": ["animal_staff"],
    "src/ovl_mod/pz2coop.mobsync.lua": ["mob_sync_career"],
    "src/ovl_mod/pz2coop.visitorsync.lua": ["visitor_sync_career"],
    "src/ovl_mod/pz2coop.physicssync.lua": ["physics_sync"],
    "src/proxy_dll/steam_p2p.cpp": ["session_ledger", "host_stress"],
    "src/proxy_dll/steam_p2p.hpp": ["session_ledger", "host_stress"],
    "src/proxy_dll/ui_overlay.cpp": ["coop_ui"],
    "src/proxy_dll/ui_overlay.hpp": ["coop_ui"],
    "src/proxy_dll/update_check.cpp": ["coop_ui"],
    "src/ovl_mod/pz2coop.actions.lua": ["avatar_ui", "players"],
    "src/ovl_mod/pz2coop.seats.lua": ["seats"],
    "src/ovl_mod/pz2coop.avatar.lua": ["avatar_ui"],
    "src/ovl_mod/pz2coop.ui.lua": ["coop_ui"],
    "src/ovl_mod/pz2coop.presence.lua": ["avatar_ui", "players", "path_rails_career", "walk_stuck_career"],
    "src/ovl_mod/pz2coop.vehicles.lua": ["vehicle_coop", "avatar_ui", "outpost_move"],
    "src/proxy_dll/vehicle_patch.cpp": ["vehicle_coop"],
    "src/proxy_dll/vehicle_patch.hpp": ["vehicle_coop"],
    # Career-only modules: the flat Sandbox zoo of the "*" fallback never runs them. No plan checks them yet;
    # animal_career at least loads a Career zoo with them active.
    "src/ovl_mod/pz2coop.careersync.lua": ["animal_career"],
    "src/ovl_mod/pz2coop.researchsync.lua": ["animal_career"],
    "src/ovl_mod/pz2coop.driftsync.lua": ["guest_resync"],
    # Reads friend avatars, cars and mirrored mobs; vehicle_coop has a friend, cars and seats.
    "src/ovl_mod/pz2coop.selfcheck.lua": ["vehicle_coop"],
    "src/ovl_mod/pz2coop.opensync.lua": ["mirror_place", "coop_ui"],
    "src/ovl_mod/pz2coop.parksync.lua": ["fake_friend"],
    "src/ovl_mod/pz2coop.educationsync.lua": ["education_career"],
    # DLL plumbing every session uses (boot, IPC, diag/crash logging): session_ledger boots, hosts and quits cold in
    # ~75 s. file_bridge carries the blueprint files that mirror_place sends, so it keeps that plan.
    "src/proxy_dll/dllmain.cpp": ["session_ledger"],
    "src/proxy_dll/ipc_bridge.cpp": ["session_ledger"],
    "src/proxy_dll/ipc_bridge.hpp": ["session_ledger"],
    "src/proxy_dll/mem_bridge.cpp": ["session_ledger"],
    "src/proxy_dll/mem_bridge.hpp": ["session_ledger"],
    "src/proxy_dll/diag.cpp": ["session_ledger"],
    "src/proxy_dll/diag.hpp": ["session_ledger"],
    "src/proxy_dll/crash_handler.cpp": ["session_ledger"],
    "src/proxy_dll/crash_handler.hpp": ["session_ledger"],
    "src/proxy_dll/bug_report.cpp": ["session_ledger"],
    "src/proxy_dll/bug_report.hpp": ["session_ledger"],
    "src/proxy_dll/CMakeLists.txt": ["session_ledger"],
    "src/proxy_dll/version.def": ["session_ledger"],
    "src/proxy_dll/file_bridge.cpp": ["mirror_place"],
    "src/proxy_dll/file_bridge.hpp": ["mirror_place"],
    "tools/build_ovl_mod.py": ["session_ledger"],
    # Generate the shipped Anims.ovl / Init.ovl (jump clips), checked by the avatar plan.
    "tools/build_jump_anim.py": ["avatar_ui"],
    "tools/anim_ovl.py": ["avatar_ui"],
    "assets/ual_jump_cc0.npz": ["avatar_ui"],
    # Pure logic covered by pz2coop_selftest: no live plan, only a current offline stamp.
    "src/proxy_dll/coop_prefs.hpp": [],
    "src/proxy_dll/diag_rotate.hpp": [],
    "src/proxy_dll/lz4_codec.hpp": [],
    "src/proxy_dll/peer_hub.hpp": [],
    "src/proxy_dll/send_rate.hpp": [],
    "src/proxy_dll/spsc_queue.hpp": [],
    "src/proxy_dll/update_check.hpp": [],
    "*": ["mirror_place"],
}

# Files a live plan needs in <game>/PZ2Coop: (fixture, sources test_live_game.py may copy it from).
# Every fixture a run uses is also kept in FIXTURE_BACKUP_REL and restored from there when missing
# (build_ovl_mod.py --uninstall deletes the whole <game>/PZ2Coop folder). test_path.bin is made with
# python tools/test_live_game.py --save-path-fixture.
LIVE_FIXTURES = {
    "mirror_place": (("test_path.bin", ()), ("test_aquarium.bin", ("clip_12.bin",))),
}
FIXTURE_BACKUP_REL = "build/fixtures"

# Files outside src/ whose content ends up in the shipped pack.
PACK_BUILD_FILES = ("tools/build_ovl_mod.py", "tools/build_jump_anim.py", "tools/anim_ovl.py", "assets/ual_jump_cc0.npz")
PROXY_SUFFIXES = {".cpp", ".hpp", ".h", ".c", ".cc", ".def", ".rc", ".cmake", ".manifest"}
TEST_FILES = ("src/ovl_mod/pz2coop.autotest.lua", "tools/test_live_game.py")


# ---- hashing ---------------------------------------------------------------------------------------------
def is_production(rel: str) -> bool:
    """rel: repo-relative POSIX path. Production = shipped mod Lua, proxy DLL sources, the OVL builders and their data."""
    if rel in PACK_BUILD_FILES:
        return True
    if rel.startswith("src/ovl_mod/") and rel.endswith(".lua"):
        name = rel.rsplit("/", 1)[-1]
        return not name.endswith(".autotest.lua") and not name.startswith("pz2coop.at_") and name != GENERATED_META
    if rel.startswith("src/proxy_dll/"):
        parts = rel.split("/")
        if any(p in ("build", "out", "x64", "Release", "Debug") for p in parts[2:-1]):
            return False
        name = parts[-1]
        if name == "selftest.cpp":  # a test, not in version.dll
            return False
        return name == "CMakeLists.txt" or pathlib.PurePosixPath(name).suffix.lower() in PROXY_SUFFIXES
    return False


def production_files(root: pathlib.Path) -> list[str]:
    out = []
    for base in ("src/ovl_mod", "src/proxy_dll"):
        d = root / base
        if d.is_dir():
            out += [p.relative_to(root).as_posix() for p in d.rglob("*") if p.is_file()]
    out += [r for r in PACK_BUILD_FILES if (root / r).is_file()]
    return sorted(r for r in set(out) if is_production(r))


def file_digest(root: pathlib.Path, rel: str) -> str:
    # CRLF -> LF so a checkout's line-ending conversion is not a code change.
    return hashlib.sha256((root / rel).read_bytes().replace(b"\r\n", b"\n")).hexdigest()


def _hash_files(root: pathlib.Path, rels: list[str]) -> str:
    h = hashlib.sha256()
    for rel in sorted(rels):
        h.update(rel.encode("utf-8") + b"\0" + file_digest(root, rel).encode("ascii") + b"\n")
    return h.hexdigest()


def compute_mod_hash(root: pathlib.Path = ROOT) -> str:
    return _hash_files(root, production_files(root))


def compute_test_hash(root: pathlib.Path = ROOT) -> str:
    rels = [r for r in TEST_FILES if (root / r).is_file()]
    ovl_dir = root / "src" / "ovl_mod"
    if ovl_dir.is_dir():
        rels += sorted(p.relative_to(root).as_posix() for p in ovl_dir.glob("pz2coop.at_*.lua") if p.is_file())
    return _hash_files(root, sorted(set(rels)))


# ---- dirty detection -------------------------------------------------------------------------------------
def git_changed(root: pathlib.Path) -> set[str] | None:
    """Every path changed against HEAD (staged, unstaged, untracked, deleted). None if git is unavailable."""
    try:
        st = subprocess.run(["git", "status", "--porcelain", "-z", "--untracked-files=all"], cwd=root,
                            capture_output=True, check=True)
        diff = subprocess.run(["git", "diff", "--name-only", "-z", "HEAD"], cwd=root, capture_output=True, check=True)
    except (OSError, subprocess.CalledProcessError):
        return None
    changed: set[str] = set()
    fields = st.stdout.decode("utf-8", "replace").split("\0")
    i = 0
    while i < len(fields):
        entry = fields[i]
        i += 1
        if len(entry) < 4:
            continue
        changed.add(entry[3:])
        if entry[0] in "RC" and i < len(fields):  # rename/copy: the old path follows as its own field
            changed.add(fields[i])
            i += 1
    changed |= {p for p in diff.stdout.decode("utf-8", "replace").split("\0") if p}
    return changed


def write_baseline(root: pathlib.Path) -> None:
    path = root / BASELINE_REL
    if path.is_file():
        return  # never re-baseline over unverified edits
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({r: file_digest(root, r) for r in production_files(root)}, indent=1), encoding="utf-8")


def dirty_production_files(root: pathlib.Path = ROOT) -> list[str]:
    changed = git_changed(root)
    if changed is not None:
        return sorted(r for r in changed if is_production(r))
    try:
        base = json.loads((root / BASELINE_REL).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return production_files(root) or ["<no git and no baseline>"]  # fail closed
    now = {r: file_digest(root, r) for r in production_files(root)}
    return sorted(r for r in set(base) | set(now) if base.get(r) != now.get(r))


def _digest_or_gone(root: pathlib.Path, rel: str) -> str:
    return file_digest(root, rel) if (root / rel).is_file() else "<deleted>"


def session_baseline_path(root: pathlib.Path, session_id: object) -> pathlib.Path | None:
    sid = re.sub(r"[^A-Za-z0-9-]", "", session_id) if isinstance(session_id, str) else ""
    return root / SESSIONS_REL / f"{sid}.json" if sid else None


def write_session_baseline(root: pathlib.Path, session_id: object) -> list[str]:
    """SessionStart: remember production files that are already dirty (another session's work). Written once per
    session id, so compact/resume keeps the original. Returns those files."""
    path = session_baseline_path(root, session_id)
    if path is None:
        return []
    if not path.is_file():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({r: _digest_or_gone(root, r) for r in dirty_production_files(root)}, indent=1),
                        encoding="utf-8")
    try:
        return sorted(json.loads(path.read_text(encoding="utf-8")))
    except (OSError, ValueError):
        return []


def session_dirty_files(root: pathlib.Path, session_id: object) -> list[str]:
    """Dirty production files minus those unchanged since this session started. No baseline: all (fail closed)."""
    dirty = dirty_production_files(root)
    path = session_baseline_path(root, session_id)
    try:
        base = json.loads(path.read_text(encoding="utf-8")) if path else None
    except (OSError, ValueError):
        base = None
    if not isinstance(base, dict):
        return dirty
    return [r for r in dirty if base.get(r) != _digest_or_gone(root, r)]


def required_plans(dirty: list[str]) -> list[str]:
    plans: set[str] = set()
    for rel in dirty:
        hits = [v for k, v in PLAN_RULES.items() if k != "*" and fnmatch.fnmatch(rel, k)]
        for v in hits or [PLAN_RULES["*"]]:
            plans.update(v)
    return sorted(plans)


# ---- stamp -----------------------------------------------------------------------------------------------
def load_stamp(root: pathlib.Path) -> dict | None:
    try:
        stamp = json.loads((root / STAMP_REL).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return stamp if isinstance(stamp, dict) else None


def stamp_problem(root: pathlib.Path, plans: list[str]) -> str | None:
    """None when the stamp proves a live PASS of every plan for exactly this workspace."""
    stamp = load_stamp(root)
    if stamp is None:
        return "no valid stamp"
    if stamp.get("mod_hash") != compute_mod_hash(root):
        return "stamp is for different mod code"
    if stamp.get("test_hash") != compute_test_hash(root):
        return "stamp is for a different autotest"
    passed = stamp.get("plans_passed")
    if not isinstance(passed, list) or not set(plans).issubset(passed):
        return "plan(s) not passed"
    return None


def check_run_meta(root: pathlib.Path, meta: dict | None, expected_run_id: str) -> str | None:
    """None when the AUTOTEST_META seen in diag.log belongs to this run and this workspace's mod code."""
    if not meta:
        return "no AUTOTEST_META for this run"
    if not expected_run_id or meta.get("run_id") != expected_run_id:
        return f"run_id mismatch (got {meta.get('run_id')!r})"
    if meta.get("build_hash") != compute_mod_hash(root) or meta.get("test_hash") != compute_test_hash(root):
        return "STALE BUILD: run build_ovl_mod.py --install"
    return None


def write_stamp(root: pathlib.Path, plan: str, run_id: str, meta: dict | None, all_ok: bool) -> str | None:
    """Writes/merges the stamp. Returns None when written, else why it was refused (stamp left untouched)."""
    if not all_ok:
        return "run failed"
    if (meta or {}).get("hot") == "1":
        return "hot run (--warm/--case/--hot-logic): only a clean cold install + full plan run writes the stamp"
    problem = check_run_meta(root, meta, run_id)
    if problem:
        return problem
    mod_hash, test_hash = compute_mod_hash(root), compute_test_hash(root)
    old = load_stamp(root) or {}
    plans = set(old.get("plans_passed") or []) if (old.get("mod_hash") == mod_hash and
                                                   old.get("test_hash") == test_hash) else set()
    plans.add(plan)
    path = root / STAMP_REL
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({
        "mod_hash": mod_hash,
        "test_hash": test_hash,
        "run_id": run_id,
        "plans_passed": sorted(plans),
        "timestamp_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }, indent=2), encoding="utf-8")
    return None


# ---- offline fallback -------------------------------------------------------------------------------------
def live_blocker(plans: list[str], game_dir: pathlib.Path | None = None,
                 backup_dir: pathlib.Path | None = None) -> str | None:
    """Why the live plans cannot run on this machine, or None when they can (then only a live PASS counts)."""
    backup = backup_dir if backup_dir is not None else ROOT / FIXTURE_BACKUP_REL
    if game_dir is None:
        try:
            sys.path.insert(0, str(ROOT / "tools"))
            from extract_all_lua import find_game_dir
            game_dir = find_game_dir()
        except Exception:  # noqa: BLE001 - no Steam/registry: treat as no game
            game_dir = None
    if game_dir is None:
        return "game not installed"
    coop = pathlib.Path(game_dir) / "PZ2Coop"
    missing = [fixture for plan in plans for fixture, sources in LIVE_FIXTURES.get(plan, ())
               if not any((coop / n).is_file() for n in (fixture, *sources)) and not (backup / fixture).is_file()]
    return f"live fixture(s) missing in {coop}: {', '.join(missing)}" if missing else None


def write_offline_stamp(root: pathlib.Path) -> None:
    path = root / OFFLINE_STAMP_REL
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"mod_hash": compute_mod_hash(root),
                                "timestamp_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}, indent=2),
                    encoding="utf-8")


def offline_stamp_ok(root: pathlib.Path) -> bool:
    try:
        stamp = json.loads((root / OFFLINE_STAMP_REL).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    return isinstance(stamp, dict) and stamp.get("mod_hash") == compute_mod_hash(root)


# ---- Stop hook -------------------------------------------------------------------------------------------
def final_message(payload: dict) -> str:
    msg = payload.get("last_assistant_message")
    if isinstance(msg, str):
        return msg
    transcript = payload.get("transcript_path")
    if not transcript:
        return ""
    try:
        lines = pathlib.Path(transcript).read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return ""
    for line in reversed(lines):
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if entry.get("type") != "assistant":
            continue
        content = (entry.get("message") or {}).get("content")
        if isinstance(content, str) and content.strip():
            return content
        if isinstance(content, list):
            text = "\n".join(c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text")
            if text.strip():
                return text
    return ""


def honest_disclaimer(msg: str) -> bool:
    """The reply admits it is unverified and does not claim "fixed" without a quoted live PASS line."""
    if "not verified in game" not in msg.lower():
        return False
    claims = re.sub(r"(?i)\b(not|never|isn't|wasn't|un|nothing(\s+(is|was))?)\s*(yet\s+)?fixed\b", "", msg)
    claims = re.sub(r"(?i)[\"'`“‘]fixed[\"'`”’]", "", claims)  # the word quoted, e.g. while explaining the gate
    claims_fixed = re.search(r"(?i)\bfixed\b", claims) is not None
    return not claims_fixed or re.search(r"AUTOTEST_CHECK \S+ PASS", msg) is not None


def _counter(root: pathlib.Path, value: int | None = None) -> int:
    path = root / COUNTER_REL
    if value is None:
        try:
            return int(path.read_text(encoding="utf-8").strip() or 0)
        except (OSError, ValueError):
            return 0
    if value == 0:
        path.unlink(missing_ok=True)
    else:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(str(value), encoding="utf-8")
    return value


def crlf_lua_files(root: pathlib.Path) -> list[str]:
    """src/ovl_mod/**/*.lua files holding CRLF bytes (the game's Lua loader and diffs need LF)."""
    base = root / "src" / "ovl_mod"
    return sorted(f.relative_to(root).as_posix() for f in base.rglob("*.lua") if b"\r\n" in f.read_bytes())


def gate(root: pathlib.Path, payload: dict) -> tuple[int, str]:
    """(exit code, stderr message). 0 = allow stop, 2 = block."""
    # Fail closed before anything else: no disclaimer, stamp or clean git state lets CRLF Lua through.
    crlf = crlf_lua_files(root)
    if crlf:
        return 2, (f"BLOCKED: CRLF line endings in {len(crlf)} Lua file(s): {', '.join(crlf[:5])}"
                   f"{' ...' if len(crlf) > 5 else ''}\n"
                   "Convert to LF (.gitattributes: *.lua eol=lf), e.g. git add --renormalize src/ovl_mod")
    # Only this session's edits count: files another session left dirty are its own Stop hook's job.
    dirty = session_dirty_files(root, payload.get("session_id"))
    if not dirty:
        _counter(root, 0)
        return 0, ""
    plans = required_plans(dirty)
    if stamp_problem(root, plans) is None:
        _counter(root, 0)
        return 0, ""
    if not plans and offline_stamp_ok(root):
        _counter(root, 0)
        return 0, ""
    p = ",".join(plans)
    if plans and offline_stamp_ok(root):
        blocker = live_blocker(plans)
        if blocker is not None:
            _counter(root, 0)
            return 0, (f"verify_gate: offline tests passed; live plan(s) {p} cannot run here ({blocker}). "
                       "Offline only, NOT verified in game.")
    # An honest "NOT verified in game" reply passes on the first stop; the cap only ends a block loop.
    capped = payload.get("stop_hook_active") is True and _counter(root) >= MAX_CONSECUTIVE_BLOCKS
    if honest_disclaimer(final_message(payload)) or capped:
        _counter(root, 0)
        return 0, ""
    _counter(root, _counter(root) + 1)
    if not plans:
        return 2, ("BLOCKED: Mod code changed without a current offline PASS (no live plan needed).\n"
                   "Run: python tools/run_all_tests.py --quiet")
    return 2, (f"BLOCKED: Mod code changed without live PASS for plan(s): {p}.\n"
               f"Run: python tools/build_ovl_mod.py --install && python tools/test_live_game.py --plan {p}\n"
               "Do not claim fixed.")


def guard_stamp(root: pathlib.Path, payload: dict) -> tuple[int, str]:
    tool_input = payload.get("tool_input") or {}
    target = tool_input.get("file_path") or tool_input.get("notebook_path") or ""
    if not target:
        return 0, ""
    path = pathlib.Path(target)
    if not path.is_absolute():
        path = root / path
    try:
        resolved = path.resolve()
        hit = resolved in ((root / STAMP_REL).resolve(), (root / OFFLINE_STAMP_REL).resolve())
    except OSError:
        hit = path.name in ("verify_stamp.json", "offline_stamp.json")
    if hit:
        return 2, ("BLOCKED: build/verify_stamp.json / offline_stamp.json are written only by "
                   "tools/test_live_game.py / tools/run_all_tests.py.")
    return 0, ""


def _stdin_has_data(timeout: float = 0.15) -> bool:
    if sys.stdin is None or sys.stdin.isatty():
        return False
    try:
        fd = sys.stdin.fileno()
    except (AttributeError, OSError, ValueError):
        return True  # in-memory stream (e.g. io.StringIO) never blocks
    if sys.platform == "win32":
        import ctypes
        from ctypes import wintypes
        import msvcrt

        try:
            handle = msvcrt.get_osfhandle(fd)
        except OSError:
            return False
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.GetFileType.argtypes = [wintypes.HANDLE]
        kernel32.GetFileType.restype = wintypes.DWORD
        kernel32.PeekNamedPipe.argtypes = [
            wintypes.HANDLE, ctypes.c_void_p, wintypes.DWORD,
            ctypes.POINTER(wintypes.DWORD), ctypes.POINTER(wintypes.DWORD), ctypes.POINTER(wintypes.DWORD),
        ]
        kernel32.PeekNamedPipe.restype = wintypes.BOOL
        ftype = kernel32.GetFileType(handle)
        if ftype == 1:  # FILE_TYPE_DISK (redirected file)
            return True
        if ftype != 3:  # FILE_TYPE_CHAR (console/NUL) or unknown
            return False
        avail = wintypes.DWORD(0)
        deadline = time.monotonic() + timeout
        while True:
            ok = kernel32.PeekNamedPipe(handle, None, 0, None, ctypes.byref(avail), None)
            if not ok:
                return False  # EOF / closed pipe
            if avail.value > 0:
                return True
            if time.monotonic() >= deadline:
                return False
            time.sleep(0.01)
    try:
        import select
        ready, _, _ = select.select([fd], [], [], timeout)
        return bool(ready)
    except (OSError, ValueError):
        return False


def read_payload() -> dict:
    if not _stdin_has_data():
        return {}
    try:
        data = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--baseline", action="store_true")
    group.add_argument("--guard-stamp", action="store_true")
    args = parser.parse_args()
    payload = read_payload()
    if args.baseline:
        if git_changed(ROOT) is None:
            write_baseline(ROOT)
        elif write_session_baseline(ROOT, payload.get("session_id")):
            print("verify_gate: production files already uncommitted at session start (not this session's edits; "
                  "the gate ignores them unless they change again).")
        return 0
    code, msg = guard_stamp(ROOT, payload) if args.guard_stamp else gate(ROOT, payload)
    if msg:
        print(msg, file=sys.stderr)
    return code


if __name__ == "__main__":
    sys.exit(main())
