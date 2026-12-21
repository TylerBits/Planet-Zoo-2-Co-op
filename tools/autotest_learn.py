#!/usr/bin/env python3
"""Self-improving, token-efficient autotest telemetry, optimizer, and lessons engine for PZ2-Coop.

Records structured timing & failure telemetry for offline (`build/offline_history.jsonl`) and
live-game (`build/autotest_history.jsonl`) runs, auto-learns fail->pass fixes locally in
`build/autotest_learned.json` (zero extra AI turns, keeps Git clean), and matches recurring
failure signatures against both curated (`docs/AUTOTEST_LESSONS.md`) and auto-learned fixes.

CLI:
  python tools/autotest_learn.py report               Speed, flakiness, regressions, unrecorded errors
  python tools/autotest_learn.py optimize             Actionable speedup & stability recommendations
  python tools/autotest_learn.py match "<sig>"        Look up known hints (max 2, capped <=120 chars)
  python tools/autotest_learn.py record --sig "..." --cause "..." --fix "..." [--plan "..."]
                                                      Add a curated lesson to docs/AUTOTEST_LESSONS.md
  python tools/autotest_learn.py promote --sig "..." --cause "..." --fix "..."
                                                      Promote an auto-learned fix to docs/AUTOTEST_LESSONS.md
"""
from __future__ import annotations

import argparse
import collections
import datetime as dt
import json
import math
import pathlib
import re
import statistics
import subprocess
import sys
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[1]
LIVE_HISTORY_REL = "build/autotest_history.jsonl"
OFFLINE_HISTORY_REL = "build/offline_history.jsonl"
AUTO_LEARNED_REL = "build/autotest_learned.json"
LESSONS_REL = "docs/AUTOTEST_LESSONS.md"

MAX_HISTORY_RECORDS = 500
MAX_AUTO_LEARNED = 120
REGRESSION_RATIO = 1.30  # >30% slower than rolling median triggers a regression notice
MIN_SAMPLES_FOR_ADAPTIVE = 3
RECENT_FULL_RUNS = 10  # pass rate shown per plan: its last full cold runs
MAX_HINT_CHARS = 120

_LUA_FRAME_RE = re.compile(r"(pz2coop\.[A-Za-z0-9_]+\.lua|managers\.pz2coopmanager\.lua):(\d+)")
_PREFIX_TO_MODULE = (
    ("region sync:", "pz2coop.regionsync.lua"),
    ("build sync:", "pz2coop.buildsync.lua"),
    ("water sync:", "pz2coop.watersync.lua"),
    ("terrain sync:", "pz2coop.terrainsync.lua"),
    ("animal sync:", "pz2coop.animalsync.lua"),
    ("staff sync:", "pz2coop.staffsync.lua"),
    ("mob sync:", "pz2coop.mobsync.lua"),
    ("visitor sync:", "pz2coop.visitorsync.lua"),
    ("physics sync:", "pz2coop.physicssync.lua"),
    ("presence:", "pz2coop.presence.lua"),
    ("avatar:", "pz2coop.avatar.lua"),
    ("seats:", "pz2coop.seats.lua"),
    ("vehicle", "pz2coop.vehicles.lua"),
    ("actions:", "pz2coop.actions.lua"),
    ("bridge:", "pz2coop.bridge.lua"),
    ("coop ui:", "pz2coop.ui.lua"),
    ("autotest", "pz2coop.autotest.lua"),
)


def _utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _history_path(root: pathlib.Path, rel: str) -> pathlib.Path:
    return root / rel


def append_jsonl(path: pathlib.Path, record: dict[str, Any], max_records: int = MAX_HISTORY_RECORDS) -> None:
    """Append one JSON record, compacting only when well over max_records."""
    path.parent.mkdir(parents=True, exist_ok=True)
    line = json.dumps(record, separators=(",", ":"), sort_keys=True)
    with path.open("a", encoding="utf-8") as fh:
        fh.write(line + "\n")
    try:
        if path.stat().st_size > max_records * 360:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
            if len(lines) > max_records + 50:
                path.write_text("\n".join(lines[-max_records:]) + "\n", encoding="utf-8")
    except OSError:
        pass


def load_jsonl(path: pathlib.Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    out: list[dict[str, Any]] = []
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        raw = raw.strip()
        if not raw:
            continue
        try:
            obj = json.loads(raw)
            if isinstance(obj, dict):
                out.append(obj)
        except json.JSONDecodeError:
            continue
    return out


# ---- telemetry writers -----------------------------------------------------------------------------------

def record_live_run(
    root: pathlib.Path,
    *,
    plan: str,
    ok: bool,
    wall_s: float,
    passed: int = 0,
    total: int = 0,
    boot_s: float | None = None,
    park_s: float | None = None,
    plan_s: float | None = None,
    retries: int = 0,
    timeout_s: int | None = None,
    hot: bool = False,
    warm: bool = False,
    case: str | None = None,
    failed_checks: list[str] | None = None,
    signatures: list[tuple[str, int, int]] | None = None,
    crashes: list[str] | None = None,
    mod_hash: str | None = None,
    test_hash: str | None = None,
) -> dict[str, Any]:
    rec: dict[str, Any] = {
        "ts": _utc_now(),
        "plan": plan,
        "case": case,
        "ok": bool(ok),
        "passed": int(passed),
        "total": int(total),
        "wall_s": round(float(wall_s), 2),
        "boot_s": round(float(boot_s), 2) if boot_s is not None else None,
        "park_s": round(float(park_s), 2) if park_s is not None else None,
        "plan_s": round(float(plan_s), 2) if plan_s is not None else None,
        "retries": int(retries),
        "timeout_s": int(timeout_s) if timeout_s is not None else None,
        "hot": bool(hot),
        "warm": bool(warm),
        "failed_checks": list(failed_checks or []),
        "signatures": [{"sig": s, "count": int(n)} for s, n, _ in (signatures or [])],
        "crashes": list(crashes or []),
        "mod_hash": mod_hash,
        "test_hash": test_hash,
    }
    append_jsonl(_history_path(root, LIVE_HISTORY_REL), rec)
    return rec


def record_offline_run(
    root: pathlib.Path,
    *,
    wall_s: float,
    checks: list[dict[str, Any]],
    parallel_workers: int = 1,
    fast_mode: bool = False,
) -> dict[str, Any]:
    rec: dict[str, Any] = {
        "ts": _utc_now(),
        "wall_s": round(float(wall_s), 2),
        "ok": all(bool(c.get("ok")) for c in checks),
        "workers": int(parallel_workers),
        "fast": bool(fast_mode),
        "checks": [
            {"label": str(c["label"]), "ok": bool(c["ok"]), "sec": round(float(c["sec"]), 3)}
            for c in checks
        ],
    }
    append_jsonl(_history_path(root, OFFLINE_HISTORY_REL), rec)
    return rec


def parse_timing_kv(timing_str: str | None) -> tuple[float | None, float | None, float | None]:
    """Parse 'boot=1.1 park=3.7 plan=9.8' into (boot_s, park_s, plan_s)."""
    if not timing_str:
        return None, None, None
    vals: dict[str, float] = {}
    for tok in timing_str.split():
        if "=" not in tok:
            continue
        k, v = tok.split("=", 1)
        try:
            vals[k.strip()] = float(v.rstrip("s"))
        except ValueError:
            continue
    return vals.get("boot"), vals.get("park"), vals.get("plan")


# ---- adaptive optimization helpers -----------------------------------------------------------------------

def suggest_timeout(
    root: pathlib.Path,
    plan: str,
    default_timeout: int,
    *,
    warm: bool = False,
    min_timeout: int = 60,
) -> int:
    """Compute an adaptive timeout from recent passing runs in the SAME cold/warm bucket.

    Separating cold vs warm prevents fast warm runs from prematurely timing out cold boots.
    """
    rows = load_jsonl(_history_path(root, LIVE_HISTORY_REL))
    walls = [
        float(r["wall_s"])
        for r in rows
        if r.get("plan") == plan
        and r.get("ok")
        and not r.get("case")
        and bool(r.get("warm")) == bool(warm)
        and isinstance(r.get("wall_s"), (int, float))
    ]
    if len(walls) < MIN_SAMPLES_FOR_ADAPTIVE:
        return default_timeout
    recent = sorted(walls[-20:])
    idx = min(len(recent) - 1, math.ceil(0.95 * len(recent)) - 1)
    p95 = recent[idx]
    floor = min(min_timeout, 45) if warm else min_timeout
    adaptive = max(floor, math.ceil(p95 * 2.0 + 30.0))
    return min(default_timeout, adaptive)


def zoo_bucket(plan: str, flat_plans: tuple[str, ...] | set[str]) -> str:
    """3-way zoo classification: 'career', 'flat', or 'baseline'."""
    if plan.endswith("_career") or "_career_" in plan:
        return "career"
    if plan in flat_plans:
        return "flat"
    return "baseline"


def order_plans(
    plans: list[str],
    flat_plans: tuple[str, ...] | set[str],
    quit_plans: tuple[str, ...] | set[str],
) -> list[str]:
    """Group multi-plan batches by 3-way zoo bucket (flat, baseline, career) with QUIT_PLANS last.

    Preserves relative order within each bucket and starts with the first non-quit plan's bucket.
    Intended for explicit warm/fast-batch iteration (never silently converts cold-stamp batches).
    """
    quit_set = set(quit_plans)
    flat_set = set(flat_plans)
    non_quit = [p for p in plans if p not in quit_set]
    quits = [p for p in plans if p in quit_set]
    if len(non_quit) <= 1:
        return non_quit + quits

    buckets: dict[str, list[str]] = collections.defaultdict(list)
    bucket_order: list[str] = []
    for p in non_quit:
        b = zoo_bucket(p, flat_set)
        if b not in buckets:
            bucket_order.append(b)
        buckets[b].append(p)

    ordered: list[str] = []
    for b in bucket_order:
        ordered.extend(buckets[b])
    ordered.extend(quits)
    return ordered


def order_offline_checks(root: pathlib.Path, labels: list[str]) -> list[str]:
    """Order offline checks for parallel execution: recently failed first, then slowest median first."""
    rows = load_jsonl(_history_path(root, OFFLINE_HISTORY_REL))[-30:]
    if not rows:
        return list(labels)

    durations: dict[str, list[float]] = collections.defaultdict(list)
    recent_fail: set[str] = set()
    for idx, row in enumerate(rows):
        is_recent = idx >= len(rows) - 3
        for c in row.get("checks", []):
            lbl = c.get("label")
            if not lbl:
                continue
            if isinstance(c.get("sec"), (int, float)):
                durations[lbl].append(float(c["sec"]))
            if is_recent and not c.get("ok"):
                recent_fail.add(lbl)

    def sort_key(lbl: str) -> tuple[int, float, int]:
        failed_rank = 0 if lbl in recent_fail else 1
        med = statistics.median(durations[lbl]) if durations.get(lbl) else 0.0
        return (failed_rank, -med, labels.index(lbl))

    return sorted(labels, key=sort_key)


# ---- source location resolver (saves 2-4 AI grep turns on FAIL) ------------------------------------------

def resolve_source_location(root: pathlib.Path, line: str) -> str | None:
    """Map a Lua error line or mod log prefix to `src/ovl_mod/<file>.lua:<line>` when possible."""
    m = _LUA_FRAME_RE.search(line)
    if m:
        return f"src/ovl_mod/{m.group(1)}:{m.group(2)}"

    low = line.lower()
    mod_name: str | None = None
    phrase: str | None = None
    for prefix, mod in _PREFIX_TO_MODULE:
        idx = low.find(prefix)
        if idx >= 0:
            mod_name = mod
            after = line[idx + len(prefix):].strip()
            # Take first few alpha words as a search anchor in the module
            words = re.findall(r"[A-Za-z_]{3,}", after)[:3]
            phrase = " ".join(words) if words else None
            break

    if not mod_name:
        return None
    mod_path = root / "src" / "ovl_mod" / mod_name
    if not mod_path.is_file():
        return f"src/ovl_mod/{mod_name}"

    if phrase:
        low_phrase = phrase.lower()
        for lineno, src_line in enumerate(mod_path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if low_phrase in src_line.lower():
                return f"src/ovl_mod/{mod_name}:{lineno}"
    return f"src/ovl_mod/{mod_name}"


# ---- zero-turn auto-learning cache (build/autotest_learned.json) -----------------------------------------

def _load_auto_learned(root: pathlib.Path) -> list[dict[str, Any]]:
    path = root / AUTO_LEARNED_REL
    if not path.is_file():
        return []
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, list) else []
    except (OSError, json.JSONDecodeError):
        return []


def _save_auto_learned(root: pathlib.Path, entries: list[dict[str, Any]]) -> None:
    path = root / AUTO_LEARNED_REL
    path.parent.mkdir(parents=True, exist_ok=True)
    # Keep most recently seen / highest-hit entries
    trimmed = sorted(entries, key=lambda e: (int(e.get("hits", 1)), str(e.get("last_seen", ""))), reverse=True)[:MAX_AUTO_LEARNED]
    path.write_text(json.dumps(trimmed, indent=2) + "\n", encoding="utf-8")


def _git_changed_files(root: pathlib.Path) -> list[str]:
    try:
        out = subprocess.run(["git", "status", "--short"], cwd=root, capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return []
    files: list[str] = []
    for row in out.splitlines():
        row = row.strip()
        if len(row) > 3:
            p = row[3:].strip().strip('"')
            if p.startswith(("src/", "tools/")):
                files.append(p)
    return files[:6]


def auto_learn_on_pass(
    root: pathlib.Path,
    plan: str,
    mod_hash: str | None = None,
    changed_files: list[str] | None = None,
) -> int:
    """Zero-turn learning: when `plan` passes after a recent FAIL, record `sig -> changed files` locally."""
    rows = load_jsonl(_history_path(root, LIVE_HISTORY_REL))
    # Find the most recent prior run of this plan (excluding the pass just recorded if present)
    prior_fail: dict[str, Any] | None = None
    for r in reversed(rows[:-1] if rows and rows[-1].get("ok") and rows[-1].get("plan") == plan else rows):
        if r.get("plan") != plan:
            continue
        if r.get("ok"):
            break  # already passed since last fail
        prior_fail = r
        break

    if not prior_fail:
        return 0
    sigs = [str(s.get("sig", "")).strip() for s in prior_fail.get("signatures", []) if isinstance(s, dict) and s.get("sig")]
    if not sigs:
        return 0

    files = list(changed_files) if changed_files is not None else _git_changed_files(root)
    if not files and (not mod_hash or mod_hash == prior_fail.get("mod_hash")):
        return 0  # likely transient flake, not a code fix

    entries = _load_auto_learned(root)
    by_sig = {str(e.get("sig", "")).lower(): e for e in entries}
    added = 0
    fix_note = "fixed after editing " + ", ".join(p.rsplit("/", 1)[-1] for p in files[:4]) if files else "fixed in subsequent mod build"
    now = _utc_now()
    for sig in sigs[:3]:
        if len(sig) < 8:
            continue
        key = sig.lower()
        if key in by_sig:
            by_sig[key]["hits"] = int(by_sig[key].get("hits", 1)) + 1
            by_sig[key]["last_seen"] = now
            if files:
                by_sig[key]["fix"] = fix_note
        else:
            entry = {
                "sig": sig[:120],
                "plan": plan,
                "cause": f"previously failed in {plan}",
                "fix": fix_note,
                "hits": 1,
                "last_seen": now,
            }
            entries.append(entry)
            by_sig[key] = entry
        added += 1

    if added:
        _save_auto_learned(root, entries)
    return added


# ---- curated lessons knowledge base (docs/AUTOTEST_LESSONS.md) -------------------------------------------

_LESSON_HEADING_RE = re.compile(r"^##\s+\[(?P<date>[^\]]+)\]\s+(?P<title>.+)$")


def load_lessons(root: pathlib.Path) -> list[dict[str, str]]:
    """Parse structured lessons from docs/AUTOTEST_LESSONS.md."""
    path = root / LESSONS_REL
    if not path.is_file():
        return []
    lessons: list[dict[str, str]] = []
    cur: dict[str, str] | None = None
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        m = _LESSON_HEADING_RE.match(line.strip())
        if m:
            if cur and cur.get("sig"):
                lessons.append(cur)
            cur = {"date": m.group("date").strip(), "title": m.group("title").strip(), "sig": "", "plan": "*", "cause": "", "fix": ""}
            continue
        if cur is None:
            continue
        for field, prefix in (("sig", "- **Signature:**"), ("plan", "- **Plan:**"), ("cause", "- **Cause:**"), ("fix", "- **Fix:**")):
            if line.strip().startswith(prefix):
                val = line.strip()[len(prefix):].strip().strip("`")
                cur[field] = val
    if cur and cur.get("sig"):
        lessons.append(cur)
    return lessons


def _sig_matches(pattern: str, text: str) -> bool:
    if not pattern or not text:
        return False
    if pattern.lower() in text.lower():
        return True
    try:
        return re.search(pattern, text, re.IGNORECASE) is not None
    except re.error:
        return False


def format_hint_line(hit: dict[str, Any], max_chars: int = MAX_HINT_CHARS) -> str:
    tag = hit.get("title") or ("auto" if hit.get("source") == "auto" else "lesson")
    body = f"KNOWN_FIX_HINT [{tag}]: {hit.get('fix', '')}"
    if len(body) > max_chars:
        body = body[: max_chars - 3] + "..."
    return body


def match_signatures(
    root: pathlib.Path,
    signatures: list[str],
    plan: str | None = None,
    max_hits: int = 2,
) -> list[dict[str, Any]]:
    """Return top matching hints (curated + auto-learned), capped at max_hits to keep output token-lean."""
    candidates: list[tuple[tuple[int, int, int], dict[str, Any]]] = []
    seen: set[str] = set()

    def consider(item: dict[str, Any], is_curated: bool) -> None:
        lplan = str(item.get("plan", "*"))
        if plan and lplan not in ("*", "all", "") and plan not in [p.strip() for p in lplan.split(",")]:
            return
        pat = str(item.get("sig", ""))
        for sig in signatures:
            if _sig_matches(pat, sig):
                key = pat.lower()
                if key in seen:
                    return
                seen.add(key)
                rank = (1 if is_curated else 0, int(item.get("hits", 1)), len(pat))
                out = dict(item)
                out["source"] = "curated" if is_curated else "auto"
                candidates.append((rank, out))
                return

    for lesson in load_lessons(root):
        consider(lesson, is_curated=True)
    for auto in _load_auto_learned(root):
        consider(auto, is_curated=False)

    candidates.sort(key=lambda pair: pair[0], reverse=True)
    return [item for _, item in candidates[:max_hits]]


def record_lesson(
    root: pathlib.Path,
    *,
    sig: str,
    cause: str,
    fix: str,
    plan: str = "*",
    title: str | None = None,
) -> pathlib.Path:
    """Append a curated lesson to docs/AUTOTEST_LESSONS.md (idempotent on exact signature)."""
    path = root / LESSONS_REL
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.is_file():
        path.write_text(
            "# PZ2-Coop Autotest Lessons\n\n"
            "Persistent failure signatures, root causes, and verified fixes learned from autotest runs.\n"
            "`tools/test_live_game.py` automatically matches `SIGNATURES:` against this file on FAIL.\n",
            encoding="utf-8",
        )
    for item in load_lessons(root):
        if item["sig"].lower() == sig.strip().lower():
            return path

    today = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")
    heading = title or (sig[:64] + ("..." if len(sig) > 64 else ""))
    entry = (
        f"\n## [{today}] {heading}\n"
        f"- **Signature:** `{sig.strip()}`\n"
        f"- **Plan:** {plan.strip() or '*'}\n"
        f"- **Cause:** {cause.strip()}\n"
        f"- **Fix:** {fix.strip()}\n"
    )
    with path.open("a", encoding="utf-8") as fh:
        fh.write(entry)
    return path


# ---- analysis & reporting --------------------------------------------------------------------------------

def _renamed_plans(root: pathlib.Path) -> set[str]:
    """Old plan names the autotest refuses with a hint (tAliases in pz2coop.autotest.lua)."""
    try:
        src = (root / "src" / "ovl_mod" / "pz2coop.autotest.lua").read_text(encoding="utf-8")
    except OSError:
        return set()
    m = re.search(r"tAliases\s*=\s*\{([^}]*)\}", src)
    return set(re.findall(r"(\w+)\s*=", m.group(1))) if m else set()


def _is_removed_plan(row: dict[str, Any], renamed: set[str]) -> bool:
    """Renamed plan, or the run's autotest refused the plan name (pz2coop.autotest.lua: "unknown plan: <name>")."""
    return str(row.get("plan")) in renamed or any(
        isinstance(s, dict) and "unknown plan:" in str(s.get("sig", "")) for s in row.get("signatures", []))


def analyze(root: pathlib.Path) -> dict[str, Any]:
    live_rows = load_jsonl(_history_path(root, LIVE_HISTORY_REL))
    off_rows = load_jsonl(_history_path(root, OFFLINE_HISTORY_REL))
    lessons = load_lessons(root)
    auto_learned = _load_auto_learned(root)

    by_plan: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    sig_counts: collections.Counter[str] = collections.Counter()
    for r in live_rows:
        by_plan[str(r.get("plan", "unknown"))].append(r)
        if not r.get("ok"):
            for s in r.get("signatures", []):
                if isinstance(s, dict) and s.get("sig") and " alive: role=" not in f" {s['sig']}":  # heartbeat, not an error
                    sig_counts[str(s["sig"])] += 1

    plan_stats: list[dict[str, Any]] = []
    regressions: list[dict[str, Any]] = []
    renamed = _renamed_plans(root)
    for plan, rows in sorted(by_plan.items()):
        if _is_removed_plan(rows[-1], renamed):
            continue  # renamed or deleted plan: its old failures say nothing about the current suite
        total = len(rows)
        # Flakiness is judged on full cold runs only: --case/--hot runs reproduce a bug before its fix and fail by design,
        # and a failure on an older build says nothing about the current one.
        full = [r for r in rows if not r.get("case") and not r.get("hot")]
        recent = full[-RECENT_FULL_RUNS:]
        # A build is mod code and test modules together (an at_*.lua fix is not part of mod_hash); runs recorded before
        # test_hash existed have it as None.
        build = lambda r: (r.get("mod_hash"), r.get("test_hash"))  # noqa: E731
        newest_hash = build(full[-1]) if full and full[-1].get("mod_hash") else None
        newest = [r for r in full if newest_hash and build(r) == newest_hash]
        retries = sum(int(r.get("retries") or 0) for r in rows)

        # Prefer plan_s (boot-independent test logic time) for regression checks; fall back to cold wall_s
        plan_times = [float(r["plan_s"]) for r in rows if r.get("ok") and not r.get("case") and isinstance(r.get("plan_s"), (int, float))]
        cold_walls = [float(r["wall_s"]) for r in rows if r.get("ok") and not r.get("case") and not r.get("warm") and isinstance(r.get("wall_s"), (int, float))]
        warm_walls = [float(r["wall_s"]) for r in rows if r.get("ok") and not r.get("case") and r.get("warm") and isinstance(r.get("wall_s"), (int, float))]

        series = plan_times if len(plan_times) >= 4 else cold_walls
        metric = "plan_s" if len(plan_times) >= 4 else "cold_wall_s"
        if len(series) >= 4:
            med_s = round(statistics.median(series[:-1]), 1)
            last_s = round(series[-1], 1)
            if med_s > 0 and last_s > med_s * REGRESSION_RATIO:
                regressions.append({"plan": plan, "metric": metric, "last_s": last_s, "median_s": med_s, "ratio": round(last_s / med_s, 2)})

        cold_med = round(statistics.median(cold_walls), 1) if cold_walls else None
        warm_med = round(statistics.median(warm_walls), 1) if warm_walls else None
        plan_med = round(statistics.median(plan_times), 1) if plan_times else None
        plan_stats.append({
            "plan": plan,
            "runs": total,
            "full_runs": len(recent),
            "pass_rate": round(100.0 * sum(1 for r in recent if r.get("ok")) / len(recent), 1) if recent else 0.0,
            "flaky": any(r.get("ok") for r in newest) and any(not r.get("ok") for r in newest),
            "failing": bool(full) and not full[-1].get("ok"),
            "retries": retries,
            "plan_med_s": plan_med,
            "cold_med_s": cold_med,
            "warm_med_s": warm_med,
            "cold_timeout_s": suggest_timeout(root, plan, 420 if plan == "mirror_place" else 180, warm=False),
            "warm_timeout_s": suggest_timeout(root, plan, 420 if plan == "mirror_place" else 180, warm=True),
        })

    unrecorded: list[tuple[str, int]] = []
    for sig, cnt in sig_counts.most_common(10):
        if cnt >= 2 and not match_signatures(root, [sig]):
            unrecorded.append((sig, cnt))

    off_durs: dict[str, list[float]] = collections.defaultdict(list)
    for r in off_rows[-20:]:
        for c in r.get("checks", []):
            if c.get("label") and isinstance(c.get("sec"), (int, float)):
                off_durs[str(c["label"])].append(float(c["sec"]))
    slow_offline = sorted(
        ((lbl, round(statistics.median(vals), 2)) for lbl, vals in off_durs.items()),
        key=lambda kv: -kv[1],
    )[:5]

    return {
        "live_runs": len(live_rows),
        "offline_runs": len(off_rows),
        "lessons_count": len(lessons),
        "auto_learned_count": len(auto_learned),
        "plans": plan_stats,
        "regressions": regressions,
        "unrecorded_signatures": unrecorded,
        "slow_offline": slow_offline,
    }


def one_line_status(root: pathlib.Path) -> str | None:
    """Silent when healthy (0 tokens wasted); 1 compact line only on actionable alerts."""
    info = analyze(root)
    parts: list[str] = []
    if info["regressions"]:
        r = info["regressions"][0]
        parts.append(f"slowdown {r['plan']} ({r['last_s']}s vs {r['median_s']}s {r['metric']})")
    if info["unrecorded_signatures"]:
        parts.append(f"{len(info['unrecorded_signatures'])} recurring error(s) without hint")
    flaky = [p for p in info["plans"] if p["flaky"]]
    if flaky:
        parts.append("flaky: " + ",".join(f"{p['plan']}({p['pass_rate']:.0f}%)" for p in flaky[:2]))
    failing = [p["plan"] for p in info["plans"] if p["failing"] and not p["flaky"]]
    if failing:
        parts.append("last full run failed: " + ",".join(failing[:3]))
    if not parts:
        return None
    return "learn: " + "; ".join(parts) + " (python tools/autotest_learn.py report)"


def format_report(root: pathlib.Path, optimize_only: bool = False) -> str:
    info = analyze(root)
    lines: list[str] = []
    if not optimize_only:
        lines.append(
            f"Autotest telemetry: {info['live_runs']} live, {info['offline_runs']} offline, "
            f"{info['lessons_count']} curated + {info['auto_learned_count']} auto-learned hints"
        )
        if info["plans"]:
            lines.append("\nLive plans:")
            for p in sorted(info["plans"], key=lambda x: -(x["plan_med_s"] or x["cold_med_s"] or 0.0)):
                pm = f"{p['plan_med_s']}s" if p["plan_med_s"] is not None else "n/a"
                cm = f"{p['cold_med_s']}s" if p["cold_med_s"] is not None else "n/a"
                wm = f"{p['warm_med_s']}s" if p["warm_med_s"] is not None else "n/a"
                lines.append(
                    f"  {p['plan']:22s} runs={p['runs']:3d} pass={p['pass_rate']:5.1f}%/{p['full_runs']:2d} full "
                    f"plan={pm:6s} cold={cm:6s} warm={wm:6s} to={p['cold_timeout_s']}/{p['warm_timeout_s']}s"
                )
        if info["slow_offline"]:
            lines.append("\nSlowest offline checks (median):")
            for lbl, sec in info["slow_offline"]:
                lines.append(f"  {lbl:28s} {sec:.2f}s")

    recs: list[str] = []
    for r in info["regressions"]:
        recs.append(f"[REGRESSION] {r['plan']} {r['metric']}={r['last_s']}s vs {r['median_s']}s med ({r['ratio']}x)")
    for sig, cnt in info["unrecorded_signatures"]:
        recs.append(f"[LEARN] Signature failed {cnt}x without hint: {sig[:80]}")
    for p in info["plans"]:
        if p["flaky"]:
            recs.append(f"[FLAKY] {p['plan']} passed and failed on the same build (last {p['full_runs']} full runs: {p['pass_rate']}%)")
        elif p["failing"]:
            recs.append(f"[FAILING] {p['plan']} last full cold run failed (last {p['full_runs']} full runs: {p['pass_rate']}%)")
        if p["runs"] >= MIN_SAMPLES_FOR_ADAPTIVE and p["plan_med_s"] and p["plan_med_s"] > 35.0:
            recs.append(f"[SLOW] {p['plan']} plan_s median={p['plan_med_s']}s — inspect sleeps or add --case targets")

    lines.append("\nRecommendations:" if not optimize_only else "Optimization recommendations:")
    if recs:
        lines.extend(f"  - {r}" for r in recs)
    else:
        lines.append("  - None (no regressions, flaky plans, or unrecorded recurring failures).")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="PZ2-Coop self-improving autotest telemetry & lessons tool")
    sub = parser.add_subparsers(dest="cmd")

    sub.add_parser("report", help="Show speed, flakiness, regressions, and unrecorded errors")
    sub.add_parser("optimize", help="Show actionable speedup and stability recommendations")

    p_match = sub.add_parser("match", help="Look up known hints for an error signature")
    p_match.add_argument("signature", help="Error signature or log line to match")
    p_match.add_argument("--plan", default=None, help="Optional plan filter")

    for name in ("record", "promote"):
        p_rec = sub.add_parser(name, help="Record/promote a curated lesson in docs/AUTOTEST_LESSONS.md")
        p_rec.add_argument("--sig", required=True, help="Error substring or regex from SIGNATURES:")
        p_rec.add_argument("--cause", required=True, help="Verified root cause")
        p_rec.add_argument("--fix", required=True, help="Verified fix or workaround")
        p_rec.add_argument("--plan", default="*", help="Plan name(s) or '*' for any plan")
        p_rec.add_argument("--title", default=None, help="Short heading for the lesson")

    args = parser.parse_args()
    cmd = args.cmd or "report"

    if cmd == "report":
        print(format_report(ROOT, optimize_only=False))
        return 0
    if cmd == "optimize":
        print(format_report(ROOT, optimize_only=True))
        return 0
    if cmd == "match":
        hits = match_signatures(ROOT, [args.signature], plan=args.plan)
        if not hits:
            print("No matching lesson found.")
            return 1
        for h in hits:
            print(format_hint_line(h))
        return 0
    if cmd in ("record", "promote"):
        out = record_lesson(ROOT, sig=args.sig, cause=args.cause, fix=args.fix, plan=args.plan, title=args.title)
        print(f"Lesson recorded in {out.relative_to(ROOT).as_posix()}")
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
