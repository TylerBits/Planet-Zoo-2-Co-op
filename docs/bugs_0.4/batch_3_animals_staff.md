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

- [~] **[ANI-01] [Critical] Habitat/Aquarium Animal Placement Fails to Sync (Guest → Host)**
  - **Repro:** Guest adds an animal to a habitat or aquarium (specifically reproduced by Guest adding a shark to an aquarium).
  - **Observed:** Host sees neither the animal entity visually nor any UI update in the habitat/aquarium.
  - **Investigation targets:**
    - Check whether `pz2coop.animalsync.lua` hooks aquarium/habitat placement from trade center/storage, whether Guest → Host sends are gated/dropped, and whether aquatic/aquarium APIs differ from standard terrestrial habitat/exhibit APIs in `decompiled_lua/vanilla/`.
  - **Status (2026-11-29): send/receive route live-verified in the Career zoo (`animal_career`: `ac_habitat_add_send` PASS, a giraffe delivered into a habitat was sent, its copy landed in the same habitat through the gate route, no echo; before the seeding wait it was taken for a pre-existing animal). Aquarium: live-verified 2026-11-30 in Career_Zoo_02_02 (`animal_aquarium_career`: `ac_habitat_add_send PASS species=Trout_Brown habitat=22278 aquarium=true animals=2->4 reachedAt=0.83 t=4.8s`; aquarium picked by vanilla `habitat:IsAquarium` on the assigned habitat, which runs safely alone). Shark itself not tried (none in that park), and 2-PC is untested.** A bought animal is listed while its crate is still in transit, so the old poll sent it at once with a spot outside any habitat; the receiver then looked only in `facilities:GetAllHabitatsEntityIDs` (aquariums may be missing there). Now the add waits for `animals:GetAssignedHabitatEntityID`, carries that habitat's own position (`hx,hy,hz`), and the receiver matches it against `facilities:GetAllHabitatsEntityIDs` + `habitat:GetHabitats` (10 m), spawning at the sender's spot when it lies inside, else at the gate (`facilities:CreateAnimalInHabitat`). One remote add hides exactly one local detection (no echo). Live: the enumerators run in retail and a habitat-less add is refused cleanly (`as_habitat_apis`). Note: habitats built by a player are not synced at all (fence receive is OFF), so an animal added to a guest-built habitat still cannot land on the host.

- [~] **[ANI-02] [Critical] Placed Animals Stuck in Infinite Crate-Opening Animation Loop**
  - **Observed:** Placed animals remain stuck inside their delivery boxes with the box-opening animation looping continuously.
  - **Investigation targets:**
    - Check if `0x31` (`ANIMAL_WAYPOINT_10HZ`) position/waypoint replay or `0x30` spawn/transfer replay interrupts the crate-unpack state machine or forces an animal into an invalid/uninitialized habitat state.
    - Inspect vanilla crate delivery/unpack handling in `decompiled_lua/vanilla/` before patching.
  - **Status (2026-11-29): root cause fixed, offline only, NOT verified in game.** The guest's 0x31 handler called `animals:AttemptRequestToTransportAnimalToPosition` on every 0.5 s waypoint when an animal sat > 12 m from the host's copy. That is vanilla's player "move animal" order (`editors.animal.animalmovementeditmode.lua:765`), which boxes the animal for staff transport; its `IsBoxed` guard is not a real API (vanilla: `IsAnimalBoxed`), so it fired every time. Removed: waypoints only bind SyncUUIDs now (`tools/test_animalsync.py` check 8 fails on the old code).

- [ ] **[ANI-03] [High] Animal Locations Do Not Sync Up (Career Mode)**
  - **Observed:** Animal world positions diverge between Host and Guest when tested in Career Mode.
  - **Investigation targets:**
    - Check `SyncUUID` matching in `pz2coop.animalsync.lua` for pre-existing Career park animals (animals loaded from the Career baseline save vs. newly purchased animals) and verify `0x31` (`ANIMAL_WAYPOINT_10HZ`) is active in Career Mode.
  - **Status (2026-11-29): deferred (agreed with the user: cosmetic, high cost).** Nothing syncs animal movement: each peer's animal AI walks on its own, and the only "correction" was the transport order removed for ANI-02. A fix needs a host-authoritative position correction that does not box the animal, tested in a park with animals (see "Test park" below).

- [x] **[ANI-04] [Medium] Food Enrichment Does Not Show When Guest Adds It**
  - **Observed:** Food enrichment items placed by the Guest do not appear on the Host.
  - **Investigation targets:**
    - Trace how food enrichment placement commits (does it bypass `pz2coop.buildsync.lua`'s loose-part/group commit hook, get filtered out as habitat-owned scenery, or fail on remote replay via `editMode:RequestUndoOperation`?).
  - **Status (2026-11-29): fixed (live solo, Career zoo).** Food enrichment (`en_melon`, the habitat browser's food category) is an ordinary placement part: sent and applied like any part, also with the Career tutorial restriction on (`ac_food_enrichment_send` PASS). The drop: every friend's single part goes to the host's active editor, and on foot / driving / photo mode that is `EmptyEditMode`, whose `Run` never performs requests, so the part waited 30 s and was lost (`remote part en_melon not committed by the editor within 30 s`). BuildSync now performs that same vanilla request itself in EmptyEditMode (`BaseEditMode.PerformRequestedChange`). `ac_part_while_walking` FAILed before (`new=0 t=15.0s`), PASSes after (`new=1 t=0.2s`). 2-PC not re-tested.

- [~] **[ANI-05] [Medium] Animal Objects Do Not Sync Up (Career Mode)**
  - **Observed:** Animal-related objects (habitat items/props/shelters/feeders or animal-linked objects) fail to sync in Career Mode.
  - **Investigation targets:**
    - Audit what hooks/filters differ between Sandbox and Career Mode in `pz2coop.animalsync.lua` and `pz2coop.buildsync.lua` (e.g., mode gating, habitat ownership filtering, or pre-existing Career habitat lookup).
  - **Status (2026-11-29): likely the ANI-04 cause, offline reasoning + the same live cases.** Nothing in animal or build sync differs by game mode (Career is allowed; every remote apply route already lifts the Career tutorial placement restriction). Single habitat objects (feeders, toys, props) take the part route fixed for ANI-04. Not covered: shelters/objects that are building groups or premade blueprints (editor-independent route, not re-tested in Career) and habitat boundaries, which are not synced at all (`c_bApplyFences = false`). Re-test in 2-PC with the host walking.

- [~] **[NPC-01] [High] Staff NPCs Are Not Synced**
  - **Observed:** Staff NPCs fail to sync between players in live 2-PC testing (despite `pz2coop.staffsync.lua` passing solo live hire/fire tests).
  - **Investigation targets:**
    - Check `0x30` staff hire/fire wire serialization in C++ + Lua (remember Lesson: never trust loopback alone-verify `0x30` JSON packing/unpacking across `steam_p2p.cpp` / `file_bridge.cpp`).
    - Check whether staff position/workzone/assignment sync is missing or failing to match pre-existing staff on the remote peer.
  - **Status (2026-11-29): fire fixed (live), hire send path live-proven.** Firing only marks the staff member fired; it walks out and its destroyed message did not come within 12 s, so the friend's copy kept working. StaffSync now polls `staff:WasStaffMemberFired` (vanilla, `staffinfopopup.lua:96`) every 0.5 s. Live plan `animal_staff` (solo loopback): `as_staff_hire_send` and `as_staff_fire_send` PASS; before the fix `as_staff_fire_send` FAILed (`mirrorAlive=true`). The 0x30 staff JSON goes through the same generic C++ path as every other JSON packet (`steam_p2p.cpp` frames payloads unchanged). Still open: relocating staff (pick up / drop), patrol zones, and staff walking positions (each peer's AI) are not synced.

---

## Test park
`python tools/test_live_game.py --plan animal_career --timeout 360` loads the player's own save
`CAREER_0_Career_Zoo_01_01` from the main menu (`GetExistingSaves` + `LoadParkFromSaveToken`, plan field `career`) and
removes the animals it spawned. The flat test zoo has no habitat. Loading a career save from inside an already
loaded park works too. Probe: `tools/eval_probes/animal_inventory.lua` (warm). In the Career zoo,
`animals:IsAnimalBoxed` / `IsBoxAnimating` / `GetCurrentLocationType` / `IsInHabitat`, `habitat:IsAquarium` /
`IsHabitat` or the `HabitatInTradeCenterWithEntities` list crashed the game (`PlanetZoo2.exe+0x36da7d`, twice);
not bisected, and no mod code calls them.

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification; quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"` for 2-PC-only symptoms).
3. Commit atomically (`fix(animals,staff): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.
