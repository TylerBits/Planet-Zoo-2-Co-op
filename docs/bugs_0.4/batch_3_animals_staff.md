# Batch 3 - Animals, Habitats, Enrichment & Staff NPCs (`ANI-01`-`ANI-05`, `NPC-01`)

**Recommended Model / Effort:** Opus (Medium)  
**Primary Scope:**
- `src/ovl_mod/pz2coop.animalsync.lua`
- `src/ovl_mod/pz2coop.staffsync.lua`
- `src/ovl_mod/pz2coop.buildsync.lua` *(only for `ANI-04` food enrichment / `ANI-05` habitat animal objects if routed through buildsync)*
- `src/ovl_mod/pz2coop.autotest.lua`

**Protocol Reference (`docs/NETWORK_PROTOCOL.md`):**
- `0x30` (`ACTION_ANIMAL_EVENT`, Channel 0 Reliable): staff hire/fire, exhibit add/remove, habitat animal contraceptive/remove, animal events.
- `0x31` (`ANIMAL_WAYPOINT_10HZ`, Channel 1 Unreliable): habitat animal waypoints / deterministic `SyncUUID` (`CRC32(SpeciesName + CreationOrder + GeneticsSeed)`).
- `0x20` (`ACTION_PLACE_OBJECT`, Channel 0 Reliable): loose parts / blueprints.

**Known Cobra Engine Notes (`docs/LUA_API_MAP.md` §8-§9):**
- Verify `tWorldAPIs.animals`, `tWorldAPIs.exhibits`, `tWorldAPIs.staff`, and `api.messaging` event payloads (`MsgType_AnimalPurchasedMessage`, `MsgType_ExhibitAnimalAddedMessage`, `MsgType_AnimalAssignedHabitatChangedMessage`) in `decompiled_lua/vanilla/`.
- Never rely on raw Entity IDs across peers (Rule 3).

---

## Bugs in This Batch

- [ ] **[ANI-01] [Critical] Habitat/Aquarium Animal Placement Fails to Sync (Guest → Host)**
  - **Repro:** Guest adds an animal to a habitat or aquarium (specifically reproduced by Guest adding a shark to an aquarium).
  - **Observed:** Host sees neither the animal entity visually nor any UI update in the habitat/aquarium.
  - **Investigation targets:**
    - Check whether `pz2coop.animalsync.lua` hooks aquarium/habitat placement from trade center/storage, whether Guest → Host sends are gated/dropped, and whether aquatic/aquarium APIs differ from standard terrestrial habitat/exhibit APIs in `decompiled_lua/vanilla/`.

- [ ] **[ANI-02] [Critical] Placed Animals Stuck in Infinite Crate-Opening Animation Loop**
  - **Observed:** Placed animals remain stuck inside their delivery boxes with the box-opening animation looping continuously.
  - **Investigation targets:**
    - Check if `0x31` (`ANIMAL_WAYPOINT_10HZ`) position/waypoint replay or `0x30` spawn/transfer replay interrupts the crate-unpack state machine or forces an animal into an invalid/uninitialized habitat state.
    - Inspect vanilla crate delivery/unpack handling in `decompiled_lua/vanilla/` before patching.

- [ ] **[ANI-03] [High] Animal Locations Do Not Sync Up (Career Mode)**
  - **Observed:** Animal world positions diverge between Host and Guest when tested in Career Mode.
  - **Investigation targets:**
    - Check `SyncUUID` matching in `pz2coop.animalsync.lua` for pre-existing Career park animals (animals loaded from the Career baseline save vs. newly purchased animals) and verify `0x31` (`ANIMAL_WAYPOINT_10HZ`) is active in Career Mode.

- [ ] **[ANI-04] [Medium] Food Enrichment Does Not Show When Guest Adds It**
  - **Observed:** Food enrichment items placed by the Guest do not appear on the Host.
  - **Investigation targets:**
    - Trace how food enrichment placement commits (does it bypass `pz2coop.buildsync.lua`'s loose-part/group commit hook, get filtered out as habitat-owned scenery, or fail on remote replay via `editMode:RequestUndoOperation`?).

- [ ] **[ANI-05] [Medium] Animal Objects Do Not Sync Up (Career Mode)**
  - **Observed:** Animal-related objects (habitat items/props/shelters/feeders or animal-linked objects) fail to sync in Career Mode.
  - **Investigation targets:**
    - Audit what hooks/filters differ between Sandbox and Career Mode in `pz2coop.animalsync.lua` and `pz2coop.buildsync.lua` (e.g., mode gating, habitat ownership filtering, or pre-existing Career habitat lookup).

- [ ] **[NPC-01] [High] Staff NPCs Are Not Synced**
  - **Observed:** Staff NPCs fail to sync between players in live 2-PC testing (despite `pz2coop.staffsync.lua` passing solo live hire/fire tests).
  - **Investigation targets:**
    - Check `0x30` staff hire/fire wire serialization in C++ + Lua (remember Lesson: never trust loopback alone-verify `0x30` JSON packing/unpacking across `steam_p2p.cpp` / `file_bridge.cpp`).
    - Check whether staff position/workzone/assignment sync is missing or failing to match pre-existing staff on the remote peer.

---

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification; quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"` for 2-PC-only symptoms).
3. Commit atomically (`fix(animals,staff): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.
