# 04 — Sloped Path Move Disconnects & Null Barriers

- **Priority:** P1 (Sync)
- **IDs:** `BLD-15`, `BLD-16`
- **Dependencies:** None
- **Target commit:** `fix(regionsync): preserve sloped path continuity on move and sync null barriers`

## Issues
- **`BLD-15`:** Moving paths sometimes disconnects parts of the path, leaving vertical jumps — so far only observed on sloped paths.
- **`BLD-16`:** Null barriers do not show up for Host when Guest places them.

## In-Scope Files & Pointers
- `src/ovl_mod/pz2coop.regionsync.lua`:
  - Paths: `Job_SendPath` (L1208–1273), `MeasurePathDy` (L1555–1575), `CorrectPathHeight` (L1582–1602), `Job_ApplyPath` (L1604–1718).
  - Fences / Null barriers: `CollectConnected` (L1288–1326), `SendFencePieces` (L1370–1416), `Job_SendFence` (L1420–1538), `Job_ApplyFence` (L1723–1874), `Job_ApplyFencePieces` (L1962–2129), `OnSpatialChanged` (L2374–2426), `nWatchMask`.
- `src/ovl_mod/pz2coop.regionsync_logic.lua` — `PathMeasureHitFits` (L93–103), `ShouldCorrectPathHeight` (L106–109), `ShiftedRegionY` (L112–116), `IsSafeBoundaryType` (L232–234), `PlanPathChunks` (L251–288).
- `tools/test_regionsync.py` & `src/ovl_mod/pz2coop.at_mirror_place.lua` / `pz2coop.at_fences_water.lua`.
- **Out of scope:** `pz2coop.buildsync.lua`, `pz2coop.terrainsync.lua`.

## Confirmed Log Evidence (2026-12-09 `<game>\PZ2Coop\`)
- **`BLD-15` (PROVEN):** `diag.log:L5076–5162` — 8+ consecutive path commit refusals: `region sync: commit refused, reasons: bGeneric,bUnknown,bMalformedPathPart,bMalformedPathPart_Tunnel`; also `diag_20261209_084132.log:L357–362` showed `The host could not make your change (path)` immediately followed by a hard crash inside `apply path region (227.8,-2.2,-117.9)-(273.8,3.8,-58.2): query own chunks`.
- **`BLD-16` / fence note:** `diag.log:L4721–4733` also logged `region sync: commit refused, reasons: bDisruptsLakePlacement,bGeneric -> remote fence region: could not remove own fences, placement skipped`; verify both `"Null"` barrier detection/apply AND lake-flag relaxation on fence commits.

## Investigation & Fix Steps
1. **`BLD-15` (Sloped path move disconnects / jumps):**
   - Inspect how moving a sloped path captures chunks (`PlanPathChunks` / `Yielding_CaptureRegion`) and applies them (`Job_ApplyPath` -> `MeasurePathDy` -> `CorrectPathHeight`).
   - Prime suspects on slopes:
     - `Job_SendPath` chunk AABB / `ExpandY` cutting off upper/lower sloped junction segments, or old-position deletion region missing sloped height span.
     - `MeasurePathDy` computing a single uniform `dy` from median/centroid across a sloped segment where terrain height varies across the chunk -> `CorrectPathHeight` shifts the moved chunk vertically relative to adjacent stationary chunks, disconnecting the joint and creating a step/jump!
     - Ground target (`tg`) flattening/reshaping only under the moved chunk while leaving the seam at the old elevation.
   - Reproduce in a live sloped-path move case first, then fix height-correction/seam-preservation and deletion bounds so adjacent sloped chunks stay joined continuously.
2. **`BLD-16` (Null barriers missing on Host when placed by Guest):**
   - Trace Guest placing a `"Null"` barrier through `OnSpatialChanged` -> `Job_SendFence` -> wire packet -> Host `Job_ApplyFence` / `Job_ApplyFencePieces`.
   - Check EVERY gate along the chain:
     - Does placing a `"Null"` barrier emit the spatial flag included in `nWatchMask`?
     - Does `CollectConnected` / `api_hb` spatial query return `"Null"` posts/panels, or are they filtered out (e.g. missing `bHabitatWall`, zero height, missing flexi-colour data in `Unpack` L1919–1928, or rejected by `IsSafeBoundaryType` L232)?
     - On apply (`BuildInto` L1975–2014): does `NewFlexiColourDataForBoundary` fail for `"Null"` (which may have no colour slots!) and abort/skip creating the post/panel?
   - Fix both detection and apply so open and closed `"Null"` barriers sync cleanly in both directions (`Guest -> Host` and `Host -> Guest`).

## Verification
- **Offline:** `python tools/run_all_tests.py --quiet` (add `test_regionsync` cases for sloped-path `MeasurePathDy`/chunk bounds and `"Null"` boundary pack/unpack/apply).
- **Live cold:** `python tools/test_live_game.py --plan mirror_place --quiet`, `--plan fences_water --quiet` (add live cases: sloped path move with continuity check; `"Null"` barrier place + verify post/panel count on mirror).
- **2-PC only (flag explicitly):** Guest placing null barrier visible on Host; moving sloped paths between two PCs.

## Done Criteria
- [ ] Offline tests pass
- [ ] Cold `mirror_place` & `fences_water` pass with verbatim `AUTOTEST_CHECK ... PASS` quoted
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
