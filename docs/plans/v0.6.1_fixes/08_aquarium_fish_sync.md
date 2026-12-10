# 08 — Aquarium & DLC Fish Sync

- **Priority:** P1 (Sync)
- **IDs:** `ANI-06`
- **Dependencies:** None (align DLC ownership guard pattern with Doc 02 `BLD-13` if both touch DLC checks)
- **Target commit:** `fix(animalsync): sync aquarium/DLC fish reliably and guard unowned DLC species`

## Issues
- **`ANI-06`:** Fish do not sync correctly (tested on DLC fish).

## In-Scope Files & Pointers
- `src/ovl_mod/pz2coop.animalsync.lua` — `IsSafeSpecies` (L78), `ListHabitatAnimals` (L342–355), `ListHabitatEntities` (L421–436: land habitats + aquariums), `FindHabitatAt` (L465–496), `PollHabitatAnimals` (L498–635), `Job_ApplyHabitatAnimal` (L637–751), `OnExhibitAnimalAdded` / `Job_ApplyExhibitAdd` (L178–287).
- `src/ovl_mod/pz2coop.mobsync.lua` — aquarium fish / shoal handling (currently `HANDOFF.md` notes fish shoals are skipped in mob mirror — verify whether spawn/existence OR movement/shoal count fails).
- `tools/test_animalsync.py`, `tools/test_mobsync.py`, `src/ovl_mod/pz2coop.at_animal_staff.lua`, `pz2coop.at_mob_sync.lua`.
- **Out of scope:** Scenery/blueprint DLC guard (Doc 02), habitat fences (Doc 04).

## Confirmed Log Evidence (2026-12-09 `<game>\PZ2Coop\`)
- **`ANI-06` (PROVEN):** Across all 8,102 lines of `diag.log`, `animal sync:` logged ONLY `animal sync: installed` (4 times, once per park load) — **ZERO** outgoing or incoming `animal sync:` events ever fired when fish were placed! `PollHabitatAnimals` / `ListHabitatAnimals` / exhibit listeners are not even detecting aquarium fish.

## Investigation & Fix Steps
1. **Check vanilla Aquarium / Fish Lua APIs first (`decompiled_lua/vanilla/`, `AGENTS.md` rule 7):**
   - Determine how PZ2 represents fish vs mammals/aquatic animals in aquariums (individual `AnimalEntity` vs shoal/schooling spawner vs exhibit-like aquarium slot!).
   - Check whether DLC fish species names contain characters rejected by `IsSafeSpecies` (L78), use a different creation/adoption API than land/aquatic habitat animals (`Job_ApplyHabitatAnimal` L637), or fail `AssignedHabitat` / `FindHabitatAt` inside an aquarium!
2. **Check DLC ownership asymmetry:**
   - Test/trace what happens when Host adopts a DLC fish and Guest either:
     - **Owns the DLC** (must spawn the exact fish species in the matching aquarium with zero duplication/drift), OR
     - **Does NOT own the DLC** (must check species availability in local DB/entitlement first and skip gracefully with a diag warning instead of crashing or retrying infinitely).
3. **Check `MobSync` interaction:**
   - Verify `MobSync` does not accidentally remove, freeze, or suppress synced fish/shoal visuals on Guest (`pz2coop.mobsync.lua`), and document whether fish movement syncs via local simulation or `MobSync`.

## Verification
- **Offline:** `python tools/run_all_tests.py --quiet` (`test_animalsync`, `test_mobsync` — add fish/aquarium species & unowned-DLC-species skip unit tests).
- **Live cold:** `python tools/test_live_game.py --plan animal_aquarium_career --quiet`, `--plan animal_staff --quiet`, `--plan mob_sync_career --quiet` (add aquarium fish adoption + sync verification case).
- **2-PC only (flag explicitly):** Host & Guest placing/adopting base-game + DLC fish in an aquarium (both DLC-owned and non-DLC peer cases).

## Done Criteria
- [ ] Offline tests pass
- [ ] Cold `animal_aquarium_career`, `animal_staff` & `mob_sync_career` pass with verbatim `AUTOTEST_CHECK ... PASS` quoted
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
