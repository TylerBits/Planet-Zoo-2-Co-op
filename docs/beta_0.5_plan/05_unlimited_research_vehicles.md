# Step 05 — Unlimited Research Vehicle Posts & Multi-Vehicle Sync

## 1. Scope & IDs

- **Covered IDs:**
  - `IMP-04`: Unlimited Research Vehicle Posts (remove the placement cap so players can build unlimited research vehicle posts; ensure multiple spawned vehicles operate and sync independently without conflicting seats or recall behavior).
- **In-Scope Files:**
  - `src/proxy_dll/vehicle_patch.cpp` & `src/proxy_dll/vehicle_patch.hpp` (locate & patch the native `bMultipleOutposts` placement cap in `PlanetZoo2.exe`)
  - `src/proxy_dll/dllmain.cpp` (invoke the new outpost-cap patch alongside `vehicle_patch` init if not already called from the same entry point)
  - `src/proxy_dll/selftest.cpp` (offline synthetic buffer unit tests for the new binary signature patch)
  - `src/ovl_mod/pz2coop.vehicles.lua` (refactor from single global `s.nVehicle` to multi-vehicle map keyed by deterministic spatial `vid`)
  - `src/ovl_mod/pz2coop.at_vehicle_coop.lua` & `src/ovl_mod/pz2coop.at_vehicle_bounds.lua` (multi-vehicle live autotest cases)
- **Out-of-Scope Files:**
  - `src/ovl_ui/*`
  - `src/ovl_mod/pz2coop.staffsync.lua`, `pz2coop.seats.lua`, `pz2coop.presence.lua`

---

## 2. Codebase Findings

### Where the 1-Outpost Cap Lives
- **Enforced in native C++ (`PlanetZoo2.exe`), not Lua:**
  - Placement editors (`editors.scenery.submodeplacement.lua:1272`, `editors.blueprint.blueprintplacementmode.lua:304`, `editors.shared.baseeditmode.lua:70–76, 135`) call `api.undo.CanCommitPreview(previewToken)`.
  - Previewing a second Research Outpost (`FAC_Wild_ResearchOutpost` or `RTW_*_VehicleStation`) fails commit with fail-reason key **`bMultipleOutposts`** (verified in `decompiled_lua/vanilla/Content0/Main/managers.cashspentpopupmanager.lua:83`).
- **Vanilla Lua is mostly already multi-vehicle ready:**
  - `ResearchOutpostInfoPopUp.EnterVehicle` (`components.ui.researchoutpostinfopopup.lua:176–187`) is per-entity: it finds `"VehicleSpawnPoint"` under `self.entityID` and calls `self.vehiclesAPI:GetVehicleFromSpawnPoint(nSpawnEntity)`.
  - `FirstPersonInteraction.tEntities` (`components.firstpersoninteraction.lua:36, 56, 152–155`) stores `[entityID] = {sType = "Vehicle", nParentEntityID = ...}` for every buggy.
  - `tWorld.vehicles:GetSpawnPoint(nVeh)` (`components.playerinteractionhandler.lua:233`) maps any buggy entity back to its owning `VehicleSpawnPoint` entity!
  - `tWorld.vehicles:TeleportVehicleToSpawnPoint(nVeh)` (`pz2coop.vehicles.lua:2027`) already operates per-vehicle.

### Single-Vehicle Assumptions in `src/ovl_mod/pz2coop.vehicles.lua` (3111 lines)
- **Global single-vehicle state (`L109–140`):** `s.nVehicle`, `s.tSeats` (single `[1..4]`), `s.tRemotePose` / `s.tSmoothPose`, `s.tFriendDriver`, `s.bHeadlightsOn` / `s.bHeadlightsManual` / `s.tDisabledLights`, `s.nVehPhysEnt` / `s.nVehPhysFor`.
- **Single-vehicle discovery (`DiscoverVehicleEntity`, `L572–619`):** returns on the **first** `sType == "Vehicle"` in `fpi.tEntities`, or falls back to `tWorld.research:GetResearchOutpost()`.
- **Missing vehicle ID on the wire (`L216–225, L2671–2755`):** Neither `0x13 VEHICLE_POSE_20HZ` nor `0x12 k="vehicle"` carries a vehicle identifier (`vid`).
- **Recall (`RecallVehicle`, `L1961–2045`) & Respawn (`L2456`):** Always targets the single cached `DiscoverVehicleEntity()`.

### Critical Unknowns to Verify First (Before Coding)
1. **Binary signature in `PlanetZoo2.exe`:** Disassemble / scan the live `PlanetZoo2.exe` around the `"bMultipleOutposts"` string reference to find the exact check and confirm a unique, safe patch signature (same safety guarantees as `patchVehicleBoundsInBuffer` in `src/proxy_dll/vehicle_patch.cpp:25–180`: unique match, zero false positives, clean no-op if signature mismatches).
2. **Engine `VehicleSpawnPoint` cap:** Verify in a live test whether patching `bMultipleOutposts` allows the second `VehicleSpawnPoint` to automatically spawn a second `VEH_Staff_Buggy`, or whether a second C++ cap exists in the vehicle spawn manager.
3. **`GetSpawnPoint(nVeh)` reliability:** Confirm `tWorld.vehicles:GetSpawnPoint(nVeh)` returns a valid entity with a stable world transform on both Host and Client in Sandbox/Challenge zoos so it can serve as the zero-ID spatial key (`AGENTS.md` Rule 3).

---

## 3. Implementation Plan

### 3.1 C++ Binary Patch for `bMultipleOutposts` (`src/proxy_dll/vehicle_patch.cpp`)
1. Locate the `bMultipleOutposts` branch in `PlanetZoo2.exe` (document exact RVA, instruction bytes, and surrounding context in comments inside `vehicle_patch.cpp`, matching the existing style).
2. Implement `patchMultipleOutpostsInBuffer(uint8_t* buf, size_t len)` + `setMultipleOutpostsAllowed(bool)` in `vehicle_patch.cpp` / `vehicle_patch.hpp` with strict unique-signature matching and clean diagnostic logging (`diag.log`: `"vehicle_patch: multiple outposts enabled"` or `"signature not found"`).
3. Add synthetic buffer tests in `src/proxy_dll/selftest.cpp` covering exact match, patched bytes, idempotency, and non-match rejection.
4. *(If live probe reveals a secondary spawn-count check in `VehicleSpawnPoint`)*: patch it with the same unique-signature pattern and selftest coverage.

### 3.2 Multi-Vehicle Spatial Keying & Refactor (`src/ovl_mod/pz2coop.vehicles.lua`)
1. **Deterministic Spatial Key (`vid`) per `AGENTS.md` Rule 3:**
   - Add `VehicleKey(tWorld, nVeh)`:
     - Primary: `nSpawn = tWorld.vehicles:GetSpawnPoint(nVeh)` -> quantized world position `string.format("%d,%d,%d", round(x*100), round(y*100), round(z*100))` (cm).
     - Fallback (if `GetSpawnPoint` is nil): quantized initial spawn position cached when the vehicle is first discovered.
   - Maintain a registry `s.tVehicles[sVid] = { nVehicle, sVid, tSeats, tRemotePose, tSmoothPose, tFriendDriver, bHeadlightsOn, bHeadlightsManual, tDisabledLights, nVehPhysEnt, nVehPhysFor, nLastUsedClock }` plus reverse map `s.tEntToVid[nVeh] = sVid`.
2. **Multi-Vehicle Discovery:**
   - Replace single-return `DiscoverVehicleEntity` with `RefreshVehicles(tWorld)` that enumerates **all** `sType == "Vehicle"` entries in `FirstPersonInteraction.tEntities` (plus `GetResearchOutpost()` fallback), registering new vehicles and pruning destroyed ones (cleaning up their driver rigs & seat state cleanly).
3. **Wire Protocol (`0x13` and `0x12 k="vehicle"`):**
   - Include `vid = sVid` in `0x13 VEHICLE_POSE_20HZ` and in all `0x12` `{k = "vehicle", op = ...}` messages (`seat`, `swap`, `lights`, `recall`, `respawn`, `state`).
   - **Backwards-safe fallback:** if an incoming packet omits `vid` (e.g., legacy test fixture), resolve to the sole vehicle when `#s.tVehicles == 1`.
   - On receipt, route pose, seats, driver rig, headlights, recall, and respawn exclusively to `s.tVehicles[d.vid]`.
   - Ensure a single player slot can only occupy **one** seat across **all** vehicles at a time (entering vehicle B automatically vacates any stale seat entry on vehicle A).
4. **Independent Recall & Respawn:**
   - When the local player presses Recall, select the target vehicle cleanly:
     1. Most recently driven/ridden vehicle by this player (`s.sLastLocalVid`) if still valid and unoccupied by another player's driver;
     2. Otherwise nearest unoccupied vehicle to the player's current position.
   - Send `vid` with `recall` / `respawn` so peers only teleport/update that specific vehicle.
5. **Per-Vehicle Update Loop:**
   - Iterate `for sVid, tV in pairs(s.tVehicles)` for remote pose interpolation, driver rig updates, passenger attachment, and headlight sync.
   - Keep `Vehicles.IsLocalInVehicle()`, `Vehicles.GetLocalSeat()`, and `Vehicles.GetState()` returning accurate data for the local player's active vehicle (plus `tAllSeats` / helper `Vehicles.IsSlotInAnyVehicle(nSlot)` for Step 04's drag guard).

### Edge Cases & Risks
- **Deleting an outpost while a peer is inside its buggy:** Prune `s.tVehicles[sVid]` cleanly, exit local player to `WalkingCamera` if inside it, and destroy any remote driver rig without nil-entity errors.
- **Placing a second outpost via Co-op sync:** Ensure `BuildSync` syncs the second `FAC_Wild_ResearchOutpost` / `RTW_*_VehicleStation` placement normally on both Host and Client, and both peers compute the exact same quantized `vid` (tolerance: `GetSpawnPoint` match within `<= 25 cm` if exact string lookup misses due to float rounding!).
- **Game update resilience:** If a future PZ2 patch changes the `bMultipleOutposts` instructions, `vehicle_patch.cpp` must fail gracefully (log warning, never crash) while single-vehicle sync continues working.

---

## 4. Verification & Exit Criteria

### Automated Tests (Offline + Live)
1. **C++ & Offline Tests:**
   - `python tools/build_dll.py`
   - `python tools/run_all_tests.py` (includes new `selftest.cpp` coverage for `patchMultipleOutpostsInBuffer`).
2. **Live Autotests (`tools/verify_gate.py` required plans):**
   - `python tools/build_ovl_mod.py --install`
   - `python tools/test_live_game.py --plan vehicle_coop`
   - `python tools/test_live_game.py --plan avatar_ui`
   - Update/extend `pz2coop.at_vehicle_coop.lua`:
     - Place two Research Outposts in flat Sandbox zoo -> assert `CanCommitPreview` succeeds for the second outpost and two distinct `VEH_Staff_Buggy` entities with distinct `vid` keys are discovered.
     - Feed independent `0x13` poses and `0x12` seat/headlight/recall events for `vid1` and `vid2` -> assert zero cross-talk between seats, poses, and recall.

### 2-PC Manual Verification Required (Flag Explicitly in Reply)
- Host and Builder place 2+ Research Vehicle Posts -> both spawn buggies on both PCs.
- Both players drive different buggies simultaneously, swap seats, toggle headlights independently, and recall their own vehicle without affecting the other player's vehicle.

### Atomic Commit Boundary
- Commit 5: `feat(vehicles): unlock unlimited research outposts & multi-vehicle sync (IMP-04)`
