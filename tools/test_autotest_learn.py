#!/usr/bin/env python3
"""Offline unit tests for tools/autotest_learn.py and tools/run_all_tests.py fast-selection."""
from __future__ import annotations

import pathlib
import shutil
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import autotest_learn as al  # noqa: E402
import run_all_tests as rat  # noqa: E402
import test_live_game as live  # noqa: E402


def _tmp_root() -> pathlib.Path:
    return pathlib.Path(tempfile.mkdtemp(prefix="pz2coop_learn_"))


def test_cold_vs_warm_adaptive_timeout() -> None:
    tmp = _tmp_root()
    try:
        # < 3 samples -> stays at default
        assert al.suggest_timeout(tmp, "coop_ui", 180, warm=False) == 180
        for w in (8.0, 9.0, 10.0, 11.0):
            al.record_live_run(tmp, plan="coop_ui", ok=True, wall_s=w, plan_s=6.0, warm=True, hot=True)
        # Warm runs must NEVER lower cold timeout
        assert al.suggest_timeout(tmp, "coop_ui", 180, warm=False) == 180
        # Warm timeout adapts cleanly (floor 45s)
        assert al.suggest_timeout(tmp, "coop_ui", 180, warm=True) == 52  # ceil(11*2 + 30) = 52

        for w in (38.0, 40.0, 42.0):
            al.record_live_run(tmp, plan="coop_ui", ok=True, wall_s=w, plan_s=6.0, warm=False, hot=False)
        assert al.suggest_timeout(tmp, "coop_ui", 180, warm=False) == 114  # ceil(42*2 + 30) = 114
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_three_way_zoo_grouping() -> None:
    plans = ["session_ledger", "mirror_place", "animal_career", "coop_ui", "animal_staff", "build_water_career"]
    grouped = al.order_plans(plans, live.FLAT_PLANS, live.QUIT_PLANS)
    # First non-quit is mirror_place (flat), then career, then baseline, then quit last
    assert grouped == [
        "mirror_place",
        "coop_ui",
        "animal_career",
        "build_water_career",
        "animal_staff",
        "session_ledger",
    ], grouped


def test_offline_ordering_failed_then_slowest() -> None:
    tmp = _tmp_root()
    try:
        al.record_offline_run(
            tmp,
            wall_s=5.0,
            checks=[
                {"label": "fast_ok", "ok": True, "sec": 0.1},
                {"label": "slow_ok", "ok": True, "sec": 2.5},
                {"label": "recent_fail", "ok": False, "sec": 0.2},
            ],
        )
        ordered = al.order_offline_checks(tmp, ["fast_ok", "slow_ok", "recent_fail"])
        assert ordered == ["recent_fail", "slow_ok", "fast_ok"], ordered
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_auto_learn_and_capped_hints() -> None:
    tmp = _tmp_root()
    try:
        # Record a fail then a pass with changed files -> auto-learns without touching docs/
        al.record_live_run(
            tmp,
            plan="mirror_place",
            ok=False,
            wall_s=20.0,
            signatures=[("region sync: blueprint decode failed", 3, 110)],
            mod_hash="aaa",
        )
        al.record_live_run(tmp, plan="mirror_place", ok=True, wall_s=18.0, plan_s=10.0, mod_hash="bbb")
        n = al.auto_learn_on_pass(tmp, "mirror_place", mod_hash="bbb", changed_files=["src/ovl_mod/pz2coop.regionsync.lua"])
        assert n == 1
        assert not (tmp / al.LESSONS_REL).exists()  # keeps Git-tracked docs clean

        # Add 2 curated lessons + 1 auto-learned -> match_signatures caps at max_hits=2 and ranks curated first
        al.record_lesson(tmp, sig="blueprint decode", cause="bad header", fix="check magic bytes", plan="mirror_place", title="Decode")
        al.record_lesson(tmp, sig="STALE BUILD", cause="old ovl", fix="reinstall", plan="*", title="Stale")
        # Idempotent on duplicate
        al.record_lesson(tmp, sig="STALE BUILD", cause="dup", fix="dup", plan="*", title="Stale2")
        assert len(al.load_lessons(tmp)) == 2

        hits = al.match_signatures(tmp, ["region sync: blueprint decode failed", "STALE BUILD"], plan="mirror_place", max_hits=2)
        assert len(hits) == 2
        assert all(h["source"] == "curated" for h in hits)
        for h in hits:
            line = al.format_hint_line(h)
            assert line.startswith("KNOWN_FIX_HINT ") and len(line) <= al.MAX_HINT_CHARS
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_regression_uses_plan_s_and_silent_when_healthy() -> None:
    tmp = _tmp_root()
    try:
        # Healthy runs -> one_line_status is None (0 tokens wasted)
        for p in (10.0, 10.2, 9.8, 10.1):
            al.record_live_run(tmp, plan="players", ok=True, wall_s=40.0, plan_s=p, warm=False)
        assert al.one_line_status(tmp) is None

        # Next run has huge plan_s regression -> triggers alert even if wall_s is warm/small
        al.record_live_run(tmp, plan="players", ok=True, wall_s=22.0, plan_s=18.0, warm=True)
        status = al.one_line_status(tmp)
        assert status is not None and "slowdown players" in status and "plan_s" in status, status
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_flaky_means_same_build_mixed() -> None:
    tmp = _tmp_root()
    try:
        def run(plan: str, ok: bool, h: str, **kw) -> None:
            al.record_live_run(tmp, plan=plan, ok=ok, wall_s=60.0, plan_s=20.0, mod_hash=h, **kw)

        # Old builds failed, hot case runs failed (reproduce-first), the current build passes: not flaky.
        for h in ("a1", "a2", "a3"):
            run("avatar_ui", False, h)
        run("avatar_ui", False, "b1", hot=True, case="holdr_open")
        for _ in range(3):
            run("avatar_ui", True, "b1")
        # Same build passed and failed: flaky.
        run("build_water", True, "c1")
        run("build_water", False, "c1")
        run("build_water", True, "c1")
        # A test-module fix (same mod code, new test hash) is a new build, not a flake.
        run("mob_sync", False, "e1", test_hash="t1")
        run("mob_sync", True, "e1", test_hash="t2")
        # Newest full run failed on a new build: failing, not flaky.
        run("players", True, "d1")
        run("players", False, "d2")
        # A renamed plan whose newest run the autotest refused is dropped, not reported as failing.
        run("visitor_sync", True, "f1")
        run("visitor_sync", False, "f2", signatures=[("lua: AUTOTEST_CHECK plan_load FAIL | unknown plan: visitor_sync", 1, 5)])
        # A plan renamed in the autotest's alias table is dropped too, even if it never ran after the rename.
        run("old_plan", False, "g1")
        lua = tmp / "src" / "ovl_mod" / "pz2coop.autotest.lua"
        lua.parent.mkdir(parents=True)
        lua.write_text('local tAliases = {old_plan = "new_plan", other = "x"}\n', encoding="utf-8")
        plans = {p["plan"]: p for p in al.analyze(tmp)["plans"]}
        assert "visitor_sync" not in plans and "old_plan" not in plans, sorted(plans)
        assert not plans["avatar_ui"]["flaky"] and not plans["avatar_ui"]["failing"], plans["avatar_ui"]
        assert plans["avatar_ui"]["full_runs"] == 6 and plans["avatar_ui"]["pass_rate"] == 50.0, plans["avatar_ui"]
        assert plans["build_water"]["flaky"] and not plans["build_water"]["failing"], plans["build_water"]
        assert plans["players"]["failing"] and not plans["players"]["flaky"], plans["players"]
        assert not plans["mob_sync"]["flaky"] and not plans["mob_sync"]["failing"], plans["mob_sync"]
        status = al.one_line_status(tmp) or ""
        assert "flaky: build_water" in status and "avatar_ui" not in status and "failed: players" in status, status
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_source_location_resolver_and_fast_selection() -> None:
    tmp = _tmp_root()
    try:
        mod = tmp / "src" / "ovl_mod" / "pz2coop.regionsync.lua"
        mod.parent.mkdir(parents=True, exist_ok=True)
        mod.write_text("-- header\nlocal function f()\n  log('region sync: chunk mismatch detected')\nend\n", encoding="utf-8")

        assert al.resolve_source_location(tmp, "pz2coop.bridge.lua:42: attempt to index nil") == "src/ovl_mod/pz2coop.bridge.lua:42"
        assert al.resolve_source_location(tmp, "WARN region sync: chunk mismatch detected") == "src/ovl_mod/pz2coop.regionsync.lua:3"

        fast = rat.select_fast_labels(["lua syntax", "watersync", "buildsync", "regionsync"], ["src/ovl_mod/pz2coop.watersync.lua"])
        assert fast == ["lua syntax", "watersync"], fast
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_game_handle_poll_sees_exit() -> None:
    # The held-handle check in test_live_game.is_game_running, on a child process instead of the game.
    out = '"PlanetZoo2.exe","4242","Console","1","2,700,000 K"\r\n'
    assert live._GAME_PID_RE.search(out).group(1) == "4242"
    assert live._GAME_PID_RE.search("INFO: No tasks are running which match the specified criteria.") is None
    if live._kernel32 is None:
        return
    import subprocess
    child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"])
    h = live._kernel32.OpenProcess(live._SYNCHRONIZE, 0, child.pid)
    try:
        assert h, "OpenProcess failed"
        assert live._kernel32.WaitForSingleObject(h, 0) == live._WAIT_TIMEOUT  # running
        child.kill()
        child.wait()
        assert live._kernel32.WaitForSingleObject(h, 0) == 0  # WAIT_OBJECT_0: exited
    finally:
        if h:
            live._kernel32.CloseHandle(h)
        child.kill()


def main() -> int:
    tests = [
        test_game_handle_poll_sees_exit,
        test_cold_vs_warm_adaptive_timeout,
        test_three_way_zoo_grouping,
        test_offline_ordering_failed_then_slowest,
        test_auto_learn_and_capped_hints,
        test_regression_uses_plan_s_and_silent_when_healthy,
        test_source_location_resolver_and_fast_selection,
        test_flaky_means_same_build_mixed,
    ]
    for fn in tests:
        fn()
    print(f"autotest_learn: {len(tests)}/{len(tests)} checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
