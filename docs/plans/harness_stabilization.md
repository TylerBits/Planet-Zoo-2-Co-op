# Autotest Harness Stabilization & Performance Regression Plan

Generated from `build/autotest_history.jsonl` (393 live runs), `docs/FEATURE_STATUS.md`, `docs/BUGS.md`, `tools/test_live_game.py`, and `src/ovl_mod/pz2coop.autotest.lua`.

## 1. Flake Triage Matrix

Failure root causes are classified strictly into three categories:
- **A. Real mod bug** — Must be fixed in mod code; **never** mask or weaken assertions in the harness (AGENTS.md Rule 10).
- **B. Wrong zoo / fixture mismatch** — Plan requires animals, staff, visitors, or blueprint fixtures absent from the selected zoo.
- **C. Harness timing / state-leak race** — Fixable deterministically via readiness barriers, per-plan state resets, or explicit cold-boot gating.

| Plan | Recent Pass Rate (last 10) | Primary Failing Checks / Signatures | Category | Root Cause & Cross-Reference | Action Taken / Next Step |
|---|---:|---|---|---|---|
| `mob_sync` | 25% (1/4) | `ms_bind` (`roster=0`), `ms_release` | **B** | `PZ2Coop_TestZoo.bin` has 0 animals & 0 staff. Replaced by `mob_sync_career` (`CAREER_0_Career_Zoo_01_01`). | **Fixed (B):** `verify_gate.py` maps `mobsync.lua` -> `mob_sync_career`; `pz2coop.autotest.lua` now rejects unknown/obsolete plan names instead of silently falling back to `full`. |
| `mob_sync_career` | 33% (1/3) | `ms_animal_follow`, `ms_missing_extra`, `cold=219s` | **A + C** | Earlier MobSync follow/extra bugs (8/8 PASS 2026-12-07); long Career load + 137 s plan pushed near old 180 s timeout (`CAR-01` Career stability). | Timeout already 360 s in `test_live_game.py`; keep Career assertions strict. |
| `visitor_sync` | 0% (0/4) | `vs_list` (`list=0 game=0`) | **B** | `PZ2Coop_TestZoo.bin` has 0 visitors & zero appeal. Replaced by `visitor_sync_career` (`CAREER_0_Career_Zoo_01_01`, 1,129 visitors). | **Fixed (B):** `verify_gate.py` maps `visitorsync.lua` -> `visitor_sync_career`; obsolete `visitor_sync` now errors explicitly instead of silently running `full`. |
| `visitor_sync_career` | 11% (1/9) | `vs_cost` (7x), `vs_follow` (1x) | **A (Perf)** | Old 2.0 ms flat budget failed on a 1,129-visitor Career zoo; optimized swap-pool cadence (5 s) + user-approved 12 us/shown visitor budget (9/9 PASS 2026-12-07 at 10.5 us). | Keep 12 us/shown visitor gate strict. |
| `vehicle_coop` | 50% (5/10) | `veh_unlimited_outposts`, `veh_multi_no_crosstalk`, `veh_outpost_raw_commit`, `veh_npc_guest` | **A + B** | **A:** P1-A `bMultipleOutposts` / `FAC_Wild_ResearchOutpost` commit refusal (fixed 2026-12-05); open 2-PC items `VEH-01`/`VEH-03`/`VEH-04` (`docs/BUGS.md`). **B:** `veh_npc_guest` needed walking visitors absent in Taiga test zoo (moved to opt-in `vehicle_guest_npc`). | No harness weakening; keep `vehicle_guest_npc` separate until populated test zoo is available. |
| `vehicle_bounds` | 70% (7/10) | `vb_guest_wait_and_enter` (2x), `vb_guest_passthrough` (1x), `vb_npc_animal` (1x) | **A + C** | **A:** Open `PHY-01` fence collision / boundary edge cases. **C:** Physics vehicle approach timing jitter on flat zoo + warm state leakage (`s.vb`). | **Fixed (C):** Full per-plan state reset (`s.vb`) & `warm_settle` barrier in `pz2coop.autotest.lua`. Do not loosen `maxZ`/`passed` checks. |
| `physics_sync` | 30% (3/10) | `ps_guest_kicks_toy` (5x), `ps_hit_one_instance` (3x) | **A** | Guest slot / creeping-toy re-seat race & host pose overwrite during pending claim (P0 fixes 2026-12-05; parked-walker timeout + claim-lapse glide still offline only). Also linked to `CAR-01` post-join re-seat burst. | **Fixed (C):** Added `s.ps` to `Autotest.Start` reset list (was missing!). Real sync bugs stay strictly asserted. |
| `guest_resync` | 40% (4/10) | `gr_drift` (4x), `gr_throttle` (2x), `gr_snapshot_reload` (1x) | **A + C** | **A:** Earlier `gr_drift` host-missing / resync bugs + `NET-03` stale `s.fnHandler` across `DarwinEnvironment:Deactivate`. **C:** Missing warm settle check before reload. | **Fixed (C):** `--warm` no longer auto-enabled for multi-plan runs unless explicit, plus `warm_settle` barrier. |
| `build_water` | 90% (9/10; old 44%) | `bw_delete_batch` (4x), `bw_water_undo` (1x) | **A + C** | **A:** Fixed 2026-12-06 (`bw_delete_batch` double-picked same part and stalled editor 30 s). **C:** `cold=226s` wall time exceeded 180 s (now 360 s); `s.bw` was missing from `Autotest.Start` reset. | **Fixed (C):** Added `s.bw` to `Autotest.Start` reset list. |
| `mirror_place` | 60% (6/10; old 51%) | `mp_fence_undo` (8x) | **A** | Iterated fence undo fix (now PASS 2026-12-06). Terrain shape-stamp undo remains open deferred bug (`docs/FEATURE_STATUS.md`). Note: `Guest_Spawner` warning during `mp_invalid_part` is expected behavior. | Keep strict assertions; use `--case <name>` during iteration. |
| `avatar_ui` | 80% (8/10; old 55%) | `explore_hold_r_open` (6x), `plan_s` 54.3 s vs 31.8 s | **A + C** | **A:** Open-spot roof/wall detection tuning for hold-R nearest path. **C:** `s.au` was missing from `Autotest.Start` reset list; `plan_s` grew legitimately as 6 hold-R checks were added. | **Fixed (C):** Added `s.au` to `Autotest.Start` reset list. |
| `coop_ui` | 70% (7/10; old 54%) | `cu_park_open_*` (earlier dev), `invalid_player` (expected negative check) | **A + C** | **A:** Earlier OpenSync bring-up. **C:** Boot/overlay plan MUST always run cold; previously `--plan players,coop_ui` could reuse a warm flat zoo! `s.cu` was also missing from `Autotest.Start` reset. | **Fixed (C):** Added `coop_ui` (and `full`) to `COLD_ONLY_PLANS` in `test_live_game.py`; added `s.cu` to `Autotest.Start` reset. |

---

## 2. Deterministic Harness Fixes Implemented (Category B & C Only)

1. **Complete per-plan state reset (`src/ovl_mod/pz2coop.autotest.lua`):**
   - `Autotest.Start` previously cleared only 9 plan state keys (`fw, sc, gp, ep, mp, hs, vb, vc, st`), leaving 14 keys (`ac, ae, ah, as, aw, au, bw, cu, ms, pl, ps, sl, slq, vs`) dirty across `--warm` runs. All 23 keys are now cleared unconditionally on every `Autotest.Start`.
2. **Deterministic park & warm-settle readiness barriers (`src/ovl_mod/pz2coop.autotest.lua`):**
   - `StepWaitPark` now requires `Bridge.IsSyncedPark() and not Bridge.IsStartScreenActive()` AND a non-nil `api.world.GetWorldAPIs()` before entering the plan (prevents racing the `StartScreenEnvironment` teardown).
   - Warm/hot runs (`s.bHot`) enter a deterministic `warm_settle` barrier before `EnterPark()` that waits for `not Bridge.IsApplying()` and `BuildSync.IsIdle()` (up to 10 s), emitting a failing `warm_reset` check if the previous run wedged the apply guard or remote queue.
3. **Explicit failure on obsolete/unknown plan names (`src/ovl_mod/pz2coop.autotest.lua`):**
   - Passing an unregistered plan name (such as obsolete `mob_sync` or `visitor_sync`) now fails immediately with a clear diagnostic pointing to `mob_sync_career` / `visitor_sync_career` instead of silently running `full`.
4. **Compact `--quiet` failure packets + full build log archiving (`tools/test_live_game.py`):**
   - Every run writes its complete `diag.log` excerpt to `build/live_<plan>_last.log`.
   - `--quiet` suppresses boot chatter while strictly preserving verbatim `AUTOTEST_CHECK ... PASS/FAIL` lines (Rule 10), capped `SIGNATURES:` (top 6), `KNOWN_FIX_HINT:` (max 2), and at most the last 5 relevant `diag.log` lines per failing check (`DIAG_TAIL[<check>]`).

---

## 3. Safe `--warm` Multi-Plan Execution Gate

### Current Policy (Enforced in `tools/test_live_game.py`)
- **`--warm` is OPT-IN ONLY (never default):** Multi-plan calls like `--plan a,b` run **cold** for every plan unless `--warm` or `--fast-batch` is explicitly passed.
- **Cold-only plans (`COLD_ONLY_PLANS`):** `coop_ui`, `full`, `session_ledger`, and `quit_probe` **always** force a cold boot (they verify overlay mapping, start-screen hooks, or clean `api.game.Quit` teardown).
- **Same-zoo bucket guard:** Even under `--warm` / `--fast-batch`, a warm handoff is permitted **only** when `zoo_bucket(prev) == zoo_bucket(next)` (`flat`, `baseline`, or `career`) AND the next plan is not in `COLD_ONLY_PLANS`.
- **Release & stamp invariant:** Any run with `hot=1` (`--warm`, `--fast-batch`, `--case`, `--hot-logic`, `--lag-ms`) **never** writes `build/verify_stamp.json`. Every required plan must pass **cold** before `tools/make_installer.py` builds a release zip.

### Prerequisites to Promote `--warm` for Non-Release Dev Batches
Before `--warm` can be used across environment transitions (or considered safe for general dev batches):
1. **`NET-03` fixed & live-verified:** `DarwinEnvironment:Deactivate` (not only `Shutdown`) must unbind `Bridge.SetHandler(nil)` and tear down `VisitorSync` / `MobSync` / `Presence` environment handles so leaving a park to `StartScreenEnvironment` never leaves stale handlers.
2. **`CAR-01` fixed & live-verified:** Career join load and the `+5.0 s` `c_nStartupIgnore` activation boundary (`StaffSync.SeedExisting`, `MobSync`, `CareerSync`, `PhysicsSync` re-seat burst) must pass cleanly without crashing.
3. **`warm_reset` check green across 3 consecutive chained runs** per zoo bucket (`flat`: `mirror_place,build_water,players,seats,physics_sync,vehicle_bounds`; `career`: `animal_career,mob_sync_career,visitor_sync_career`).

---

## 4. Performance Regression Gates (`PERF-01` & `PERF-02`)

Matching the proven `vs_cost` budget (`<= 12.0 us/shown visitor` in `pz2coop.at_visitor_sync.lua:259`), two additional quantitative perf gates track the v0.6.1 regressions logged in `docs/BUGS.md`:

| Gate | Bug Ref | Metric Source | Observed Regression (v0.6.1) | Target Budget (PASS) | Hard Fail Threshold |
|---|---|---|---|---|---|
| **`vs_cost`** (active) | Visitor mirror | `pz2coop.at_visitor_sync.lua:259` | 2.11 ms / 200 shown = 10.5 us | `<= 12.0 us / shown visitor` | `> 12.0 us / shown visitor` |
| **`perf_spatial_hz`** (staged) | **`PERF-01`** | `volume SpatialDatabase=<N>` over session duration (`diag.log`) | `527,534` in 360 s (~**1,465 /s**) | `<= 50 callbacks /s` steady-state | `> 200 callbacks /s` (warn `> 100 /s`) |
| **`perf_build_queue`** (staged) | **`PERF-02`** | `BuildSync.LogPerf` (`pz2coop.buildsync.lua:3553`): `perf: N remote jobs, delay avg X s max Y s, ..., longest queue Q` | Peak queue **483**, avg **26.77 s**, max **32.72 s** on ~1,100-part nature stamp | Normal plans (`build_water`, `mirror_place`): peak queue `<= 32`, max delay `<= 5.0 s`. Stamp burst (~1,000 parts): peak queue `<= 32`, avg `<= 2.5 s`, max `<= 5.0 s` | Queue `> 64` or max delay `> 10.0 s` (excl. intentional `bq_busy` 35 s hold) |

### Non-Intrusive Harness Instrumentation
- `tools/test_live_game.py` includes `extract_perf_summary(diag_lines, wall_s)` which parses `perf: ...` (`BuildSync.LogPerf`) and `volume SpatialDatabase=<N>` lines from every run's `diag.log` with **zero production Lua overhead**.
- When present, the runner prints one compact `PERF_SUMMARY` line (`spatial_hz=... queue_peak=... delay_max_s=...`), flagging `[PERF_WARN]` whenever `PERF-01` (`> 200/s`) or `PERF-02` (`queue_peak > 64` or `delay_max_s > 10.0` outside `build_queue`) thresholds are breached.
- Once `PERF-01` and `PERF-02` fixes land in production Lua, promote these warnings into hard `AUTOTEST_CHECK` assertions (`perf_spatial_hz` in `visitor_sync_career` / `mob_sync_career`, `perf_build_queue` in `build_water` / `mirror_place`).
