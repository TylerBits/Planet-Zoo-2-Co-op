# 03 — Terrain Modification Performance & Lag

- **Priority:** P1 (Performance)
- **IDs:** `PERF-03`
- **Dependencies:** Doc 02 (`TER-02` terrain/build crash guard should land first)
- **Target commit:** `perf(terrain): coalesce terrain dabs and cap remote apply cost per frame`

## Issues
- **`PERF-03`:** Friend lags badly when players are modifying terrain.

## In-Scope Files & Pointers
- `src/ovl_mod/pz2coop.terrainsync.lua` — constants `c_nFlushInterval` (L41), `c_nMaxDabsPerPacket` (L42), `c_nMaxReceiveDabs` (L43), `c_nMaxRemoteQueueDabs` (L44), `SampleBrushPre` (L216–256), `RecordDab` (L345–360), `FlushPending` (L184–200), `ApplyOneDab` (L761–856), `CommitChangeListSync` (L872–899), `Yielding_ApplyDabs` (L903–938), `Job_ApplyTerrainBatch` (L961–1012), `PumpRemoteQueue` (L1194–1226).
- `tools/` terrain unit tests (`test_terrainsync.py` or `test_regionsync.py` / `test_two_peer_e2e.py`).
- **Out of scope:** `pz2coop.buildsync.lua` (Doc 02), `pz2coop.regionsync.lua` (Doc 04), `TER-01` stamp undo (deferred).

## Confirmed Log Evidence (2026-12-09 `<game>\PZ2Coop\`)
- **`PERF-03` (PROVEN):** `diag.log:L4364–4386` — incoming `terrain sync: remote terrain stroke (4 dabs) applied` commits fire every **110–220 ms** (**6–9 separate `CommitChangeListSync` calls/second**, 19 commits in 4.8 s, each carrying only 1–4 dabs!). Each `CommitChangeListSync` triggers a full Cobra voxel/navmesh rebuild, directly explaining the heavy lag during terrain editing.

## Investigation & Fix Steps
1. **Profile both sender & receiver costs:** Check `RecordDab`, `SampleBrushPre`, `FlushPending`, and `Job_ApplyTerrainBatch` -> `CommitChangeListSync`.
   - On sender: `SampleBrushPre` samples a height grid on every stroke; check if it runs redundantly or over huge radii during continuous brush drags, and check how many packets/sec `FlushPending` emits (`c_nFlushInterval`).
   - On receiver: each `CommitChangeListSync` triggers a full Cobra voxel/navmesh/collision rebuild! If every tiny incoming dab packet runs its own `CommitChangeListSync` every tick, the guest's frame rate collapses.
2. **Coalesce dabs before commit (mirrors `PERF-02` nature-stamp fix):**
   - Deduplicate/thin near-identical consecutive dabs on sender within a short spatial/time epsilon (preserving brush intensity & final sculpt fidelity).
   - Batch queued incoming dab packets on receiver into a single `Yielding_ApplyDabs` / `CommitChangeListSync` commit on a bounded cadence (e.g. min interval or max dabs per commit) rather than committing every frame.
   - Ensure `IsLocalTerrainBusy` (L166) yields smoothly when both players sculpt simultaneously without building an unbounded backlog or freezing frames.
3. **Log summary metrics only:** Replace any per-dab log lines with 1 summary line per committed batch.

## Verification
- **Offline:** `python tools/run_all_tests.py --quiet` (add unit test proving 100 rapid incoming terrain dabs coalesce into bounded commit count without losing final sculpt coverage).
- **Live cold:** `python tools/test_live_game.py --plan mirror_place --quiet` (add/extend terrain burst benchmark asserting commit count & frame-time budget stay bounded while sculpting).
- **2-PC only (flag explicitly):** Both Host and Guest sculpting terrain simultaneously for 30 s with stable framerate on Guest PC.

## Done Criteria
- [ ] Offline tests pass
- [ ] Cold `mirror_place` passes with verbatim `AUTOTEST_CHECK ... PASS` quoted (including terrain perf check)
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
