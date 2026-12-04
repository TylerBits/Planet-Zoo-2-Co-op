---
name: pz2-autotest
description: PZ2-Coop test loop runbook - orient with agent_status, iterate offline, iterate live with --warm/--case/--hot-logic, then mint the verify stamp with one clean cold run. Use before running, debugging or fixing anything with tools/test_live_game.py, or when a sync fix needs live proof.
---

# PZ2-Coop autotest loop

Each step is cheaper than the next. Do not move on until the current step passes.

## 1. Orient (1 call)
`python tools/agent_status.py`: git state, dirty production files, whether `build/verify_stamp.json` is valid for
the required plan(s), and the last autotest lines in diag.log. Need a function's location in a 70-170 KB module?
`python tools/agent_status.py --symbols <module_substr>` lists `file:line  signature`; then Read that line range
only. Edit large files with targeted Edit calls, never by rewriting them.

## 2. Offline (seconds)
`python tools/run_all_tests.py --quiet`: runs `lua syntax` first as a ~0.2s gate, then parallel history-ordered checks
(slowest & recently-failed first). Use `--fast` while iterating on one module (~1s, dirty-file checks only; never
stamps) and `-x` (`--fail-fast`) to stop on first failure; run the full suite once at the end to mint `offline_stamp.json`.
Pure path/box logic lives in `src/ovl_mod/pz2coop.regionsync_logic.lua` and is covered by `tools/test_regionsync.py`
(including the retail snapshot replay) and the mutation check (`tools/test_assertion_quality.py`). Reproduce a bug here
first when it can be expressed offline.

**Stop here when the change needs no game** (AGENTS.md rule 10, "Test level by change"). `agent_status.py` then shows
`plan(s) (none, offline only)`. `run_all_tests.py` rebuilds the C++ selftest by itself when a C++ source is newer.

## Zoo choice
Empty zoo needed: flat Sandbox zoo (add the plan to `FLAT_PLANS`), never a Career zoo (user rule). Content needed:
the user's test zoo `PZ2Coop_TestZoo.bin` (default; never `PZ2Coop_Baseline.bin`, the join snapshot overwrites that one). Career saves: only for `*_career` plans.

## Fixtures
`mirror_place` needs `<game>\PZ2Coop\test_path.bin` (a path blueprint) and `test_aquarium.bin`. Make the path
one once: host, draw one path, wait ~2 s, then `python tools/test_live_game.py --save-path-fixture` (newest
`path_*.bin` -> `test_path.bin`, backed up to `build/fixtures/`). Runs restore missing fixtures from that backup;
`build_ovl_mod.py --uninstall` deletes the whole `<game>\PZ2Coop` folder.

## 3. Live, hot (game stays open, never stamped)
Every run in this step prints `hot=1` in AUTOTEST_META and leaves the stamp alone. It is for finding the fix.
- First cold boot that keeps the game open: `python tools/dev_cycle.py --plan mirror_place --keep-open`.
- One failing case only: `python tools/test_live_game.py --plan mirror_place --case mp_path_undo --warm --keep-open`
  (case names: `mp_path_own`, `mp_path_editor`, `mp_aquarium_probe`, `mp_aquarium_own`, `mp_aquarium_editor`,
  `mp_path_undo`, `mp_path_undo_editor`). Hot runs reset leftover sync state (queued jobs, echo areas, co-op undo journal) first.
- Changed only `pz2coop.regionsync_logic.lua`? Swap it into the open game, no reinstall:
  `python tools/test_live_game.py --hot-logic src/ovl_mod/pz2coop.regionsync_logic.lua --plan mirror_place
  --case mp_path_own --keep-open`. Refused when the file is over 14 KB or calls `api.*`, `require`, receivers,
  undo or coroutines. Changes to any other Lua file, UI JS or the DLL need a reinstall (step 4).
- Lua probes in the loaded park: `--eval "<lua>"` or `--eval-file tools/eval_probes/<probe>.lua` (<= 16 KB).
- Delegate long runs + log triage to the `pz2-tester` subagent; it returns a <= 30-line report with the verbatim
  `AUTOTEST_CHECK` lines.

- After ONE failed run, stop rerunning the plan: probe the open game (`--eval-file`, 1-5 s each) until the cause is
  known. Run a full plan again only after a code change. Baseline A/B (is it my change?) at most once.
- `avatar_ui` cases: `door`, `fac_door`, `vine`, `hat`, `label`. `mirror_place` and `build_water` always load the flat
  zoo (`FLAT_PLANS`), other Sandbox plans the user's test zoo.
- Print line ranges, `git diff --stat` and only FAIL / PASS lines; never whole diffs or recursive greps of `build/`.

## 4. Cold proof (mints the stamp)
`python tools/dev_cycle.py --plan mirror_place` (kill, build DLL if needed, install, full plan, cold). Only an
ALL PASSED cold run of the full plan writes `build/verify_stamp.json`; the runner prints `ALL PASSED (stamp
written)`. Quote the `AUTOTEST_CHECK ... PASS` lines in the reply (AGENTS.md rule 10). In a batch
(`--plan a,b`) only plans that boot the game are cold and stamped. For several required plans loop over them: one
`--plan` per call with `taskkill` before each, log to `build/live_<plan>.log`, print only `FAIL|ALL PASSED`.
Run only the plans the Stop hook names for this session, once, at the end of the batch.
No live PASS? Say "offline only, NOT verified in game". Never loosen an assertion to get a PASS.

## Reading a FAIL
The runner prints `FAIL` problems, `SIGNATURES:` (deduplicated error lines with counts, first line, and auto-resolved
`src/ovl_mod/<file>.lua:<line>` when available), up to 2 capped `KNOWN_FIX_HINT:` lines from `docs/AUTOTEST_LESSONS.md`
and `build/autotest_learned.json`, crash frames, and `DIAG_SLICE: diag.log:L<a>-L<b>`. Read `KNOWN_FIX_HINT:` and the
resolved `file:line` first before grepping; read only the `DIAG_SLICE` of `<game>\PZ2Coop\diag.log`. Crash dumps:
`python tools/crashdump_info.py <dmp>`.

## 5. Self-improvement & optimization (zero extra turns during normal fixes)
- Every offline and live run automatically records timing & failure telemetry (`build/offline_history.jsonl`,
  `build/autotest_history.jsonl`) to optimize parallel check ordering and cold/warm adaptive timeouts.
- When a previously failing plan passes after a code edit, `test_live_game.py` auto-learns `signature -> edited files`
  locally in `build/autotest_learned.json` (no extra AI turn, no dirty git files).
- For fast multi-plan iteration, pass `--fast-batch` to group compatible zoo types (`flat`/`baseline`/`career`, quit last).
- Only when `agent_status.py` flags a `learn:` alert (or periodically), run `python tools/autotest_learn.py report` to
  spot `plan_s` regressions or flaky plans, and promote proven permanent fixes with
  `python tools/autotest_learn.py promote --sig "..." --cause "..." --fix "..."`.
