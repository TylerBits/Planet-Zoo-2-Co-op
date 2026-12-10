# 02 — Crash Triage, Non-DLC Object Guard & Concurrent Build/Terrain Crashes

- **Priority:** P0 (Crashes)
- **IDs:** `CRASH-01`, `BLD-13`, `BLD-14`, `TER-02`
- **Dependencies:** None (land before Doc 03 `PERF-03`)
- **Target commit:** `fix(crash): guard missing DLC assets and prevent concurrent build/terrain crashes`

## Issues
- **`CRASH-01`:** Game crashed during v0.6.1 2-PC testing (triage both Host & Guest logs/dumps first).
- **`BLD-13`:** Host placing DLC objects when Guest does not own that DLC appears to crash Guest's game.
- **`BLD-14`:** Both players building decorations at the same time had sync issues and then crashed the game.
- **`TER-02`:** When Host used terrain push and Friend built at the same time, Friend crashed.

## In-Scope Files & Pointers
- `src/ovl_mod/pz2coop.buildsync.lua` — remote part/blueprint/premade apply (`Job_ApplyPlace`, `Job_ApplyPremade`, `Job_ApplyPart`, `Job_ApplyPartBatch`), existing invalid-prefab guard (`mp_invalid_part`), local edit-mode / preview lock (`IsLocalMoveActive`, `IdleEditMode`, `NextRunnableJob`, `Yielding_ApplyChange`).
- `src/ovl_mod/pz2coop.conflictsync.lua` — concurrent edit conflict detection & repair dispatch.
- `src/ovl_mod/pz2coop.terrainsync.lua` — `Job_ApplyTerrainBatch` (L961–1012), `Job_ApplyTerrainStamp` (L1014–1146), `CommitChangeListSync` (L872–899), `PumpRemoteQueue` (L1194–1226).
- `tools/crashdump_info.py` — inspect any `.dmp` / `crash_*.log` from the v0.6.1 playtest.
- **Out of scope:** Terrain perf tuning (Doc 03), sloped paths/null barriers (Doc 04), DLC fish (Doc 08).

## Confirmed Log Evidence (2026-12-09 `<game>\PZ2Coop\`)
- **`CRASH-01` (`crash_handler.cpp` gap!):** **ZERO `crash_*.log`** files were written (neither in `<game>\PZ2Coop` nor `%LOCALAPPDATA%\PZ2Coop`) and zero new `.dmp` files despite **5+ hard crashes** (`084132`, `084346`, `090007`, `090336`, `091933`). Audit why `SetUnhandledExceptionFilter` in `src/proxy_dll/crash_handler.cpp` did not fire (overwritten later by Frontier/Steam, or fast-fail/heap corruption — consider Vectored Exception Handler `AddVectoredExceptionHandler` for fatal codes!).
- **`BLD-13` (SMOKING GUN):** `diag_20261209_090336.log:L308–314` — log truncated mid-line (`L314: part 9248 (PL_Staff_Buggy_Wheel_01) `) immediately while committing remote blueprint `/run/PZ2Coop/rx_0.bin` containing `PL_Staff_Buggy_Wheel_01`.
- **`BLD-14` (SMOKING GUN):** `diag_20261209_091933.log:L757–768` — hard-crashed immediately at `L768: build sync: part delete handed to the active editor` right after local `BrokenTree_Moss_HollowLog_04` place/delete interleaved with remote `we_animalsculptureland_bear` placement.
- **Additional crash points:** `diag_20261209_090007.log:L1516–1521` (crashed at `drift 38 cm before commit, corrected` on `rx_21.bin`); `diag_20261209_084132.log:L357–362` (crashed at `apply path region: query own chunks` right after `The host could not make your change (path)`).

## Investigation & Fix Steps
1. **`CRASH-01` (Log/dump triage first):** Read available `crash_*.log`, `diag*.log`, and `%LOCALAPPDATA%\Temp\Frontier Developments\Planet Zoo 2\CrashDumps\*.dmp` (host & friend if provided) via `python tools/crashdump_info.py` to confirm exact faulting module+RVA and last Lua breadcrumbs for `BLD-13`, `BLD-14`, `TER-02`.
2. **`BLD-13` (Non-DLC asset crash guard):** Inspect `decompiled_lua/vanilla/` for DLC entitlement / database availability APIs (e.g. `api.content`, `scenery`, `blueprints`, `IsPrefabAvailable` / `IsDLCInstalled` / `GetBlueprint` nil checks — never hallucinate per `AGENTS.md` rule 7). Validate EVERY incoming scenery prefab, blueprint asset, and premade ID against local entitlement + DB existence BEFORE calling `RequestUndoOperation`, `PreviewChangeList`, or `LoadBlueprint`:
   - If missing/unowned: skip cleanly, log a one-shot `[BuildSync] skipped unowned/missing DLC asset <id>` warning, and surface a non-spammy HUD notice (optional) without crashing or wedging the job queue.
   - Check group/blueprint serialized blobs as well as single parts and premades!
3. **`BLD-14` (Concurrent decoration build crash & desync):** Trace what happens when both peers place/edit decorations simultaneously (`k="p"`, `k="pb"`, `k="bp"`): check `BuildSync` preview slot contention (Cobra allows only ONE preview and ONE loaded blueprint at a time — `HANDOFF.md`), `EmptyEditMode` / `SingleFeatureUndoablePlacementModeBase` cancellation races, `ConflictSync` repair re-entrancy, and `Bridge.IsApplying()` echo guards. Defer remote commits safely when local preview/commit is mid-flight instead of colliding with the active preview slot.
4. **`TER-02` (Terrain push + concurrent friend build crash):** Trace `TerrainSync` `Job_ApplyTerrainBatch` -> `CommitChangeListSync` running on `BuildSync`'s job queue while the local player is actively holding/previewing/committing a building/decoration! Verify whether `TerrainSync` mutates terrain or commits a change list while local `EditMode` is active (or steals focus / invalidates active preview terrain snap). Gate remote terrain commits (`NextRunnableJob` / `PumpRemoteQueue`) so they pause cleanly while a local build placement/preview/commit is active, and verify clean resume with zero stale state.

## Verification
- **Offline:** `python tools/run_all_tests.py --quiet` (add regression tests in `test_buildsync`, `test_terrainsync`, `test_drift_conflict` for unowned/invalid DLC premade/part/group, concurrent decoration queue contention, and remote terrain arrival during active local build).
- **Live cold:** `python tools/test_live_game.py --plan mirror_place --quiet`, `--plan build_queue --quiet`, `--plan build_water --quiet` (add live cases: invalid/unowned premade & group skip without crash; remote terrain push while local placement preview is open).
- **2-PC only (flag explicitly):** Real non-DLC guest receiving DLC scenery/blueprint from DLC host; 2 players spamming decorations simultaneously; Host terrain push while Guest builds.

## Done Criteria
- [ ] Playtest crash logs/dumps triaged (or noted if unavailable)
- [ ] Offline tests pass
- [ ] Required cold live plans pass with verbatim `AUTOTEST_CHECK ... PASS` quoted
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
