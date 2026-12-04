# Step 04 — Strict Guest Role Behavior & Host Dragging Walking Guests

## 1. Scope & IDs

- **Covered IDs:**
  - `IMP-02`: Strict Guest Role Behavior (spawn at park entrance, Return to Entrance / Unstuck button, disable free-cam completely, disable local building completely, keep social actions working, clean live Builder -> Guest role transitions).
  - `IMP-03`: Host Dragging Walking Guests (pick up & drag walking Guests using the same animation/visual as Explore camera avatar placement, handle seated/in-vehicle edge cases, snap to valid walkable ground, subtle visual indicator/notice for relocated Guest).
- **In-Scope Files:**
  - `src/ovl_mod/pz2coop.presence.lua` (strict Guest camera/UI mode locks, park entrance spawn helper, `ReturnToEntrance`, Host drag-guest mode reusing `WalkingCameraInitUIMode` + `$PickedUp_Loop` / `$PickedUp_Out` avatar preview & `WalkingCamera.GetStartingPos` raycast)
  - `src/ovl_mod/managers.pz2coopmanager.lua` (apply Guest mode on initial join as `"viewer"` and on live `role_changed` transitions; handle `relocate` op & subtle Guest notice)
  - `src/ovl_mod/pz2coop.bridge.lua` (add `"relocate"` to `c_tHostSessionOps`; helper `Bridge.IsStrictGuest()`)
  - `src/ovl_mod/pz2coop.actions.lua` (stand up cleanly on incoming `relocate`; ensure emotes/props/sitting/gates stay enabled for Guests)
  - `src/ovl_mod/pz2coop.vehicles.lua` (check seated/in-vehicle state for drag guard; restrict Guests to passenger seats 2–4 since `0x13 VEHICLE_POSE_20HZ` is blocked for `Viewer` in `peer_hub.hpp:29–33`)
  - `src/ovl_mod/pz2coop.ui.lua` & `src/ovl_ui/CoopMenu.js` (`"Return to Entrance / Unstuck"` button for Guests; hide `"View"` free-cam button for Guests; optional `"Move"` trigger in Host's player row alongside direct world pickup)
  - `src/ovl_mod/pz2coop.at_players.lua` & `src/ovl_mod/pz2coop.at_avatar_ui.lua` (live autotest coverage)
- **Out-of-Scope Files:**
  - `src/proxy_dll/vehicle_patch.cpp` (deferred to Step 05)
  - `src/ovl_mod/pz2coop.staffsync.lua`, `pz2coop.seats.lua` (Step 03)

---

## 2. Codebase Findings

### IMP-02 (Strict Guest Role Behavior)
1. **Current role enforcement:**
   - Internal role is `"viewer"` (displayed as `"Guest"`). `peer_hub.hpp:26–33` already restricts `Viewer` to `0x01`, `0x10`, `0x12`, and `pz2coop.bridge.lua:1111` allows `c_tViewerKinds = {action = true, vehicle = true, avatar_req = true}`.
   - Currently, `viewer` is **not** blocked from free-cam or local building; `managers.pz2coopmanager.lua:648–656` only shows a toast on `role_changed` or `viewer_edit`.
2. **Park entrance spawn APIs:**
   - `tWorldAPIs.park:GetParkEntranceFocus()` (`components.cameras.camerautils.lua:163`) returns the entrance focus `Vector3` (fallback: `tWorldAPIs.research:GetResearchOutpost()` or `Vector3.Zero` at `L171–175`).
   - `tWorldAPIs.park:GetParkEntrances()` / `GetParkEntrancesCloseToSpawn(ent)` (`modularsceneryinfo_parkentrance.lua:48,55`) and `tWorldAPIs.park:GetSpawnPoints()` provide exact entrance/spawn entities whose world positions can be read via `transform:CalculateWorldPosition(ent)` and ground-snapped via `CameraUtils.FocusRaycast`.
3. **Entering & locking Explore mode (`WalkingCamera`):**
   - Enter at point: `BaseUIMode.SetNewMode("WalkingCamera", {vStartingPos = vEyePos, vStartingYPR = vYPR})` (`pz2coop.presence.lua:3659, 3756`), where `vEyePos = groundY + WalkingCamera.GetDefaultWalkingHeight()`.
   - Vanilla lock hook: `CameraModeManager:DoesScenarioPreventModeChange(_sCurrentMode, _sRequestedMode)` (`components.cameras.cameramodemanager.lua:537, 1345–1364`) already blocks leaving `"Walking" | "Vehicle" | "ThirdPersonVehicle"` to `"Standard" | "Freelook" | "Focus" | "Orbit"`.
   - Additional entry/exit points to wrap: `WalkingCameraUIMode.ExitMode` (`editors.cameras.walkingcamerauimode.lua:183–188`), `CameraModeManager.RequestMode` (`L527`), `CameraModeManager.RequestDefaultMode` (`L575`), and `BaseUIMode.SetNewMode` (reject any build/edit/free-cam UI modes like `Select`, `Terrain`, `HabitatBoundary`, `Demolish`, `Scenery*`, `Blueprint*`, `Volume*`, `Plumbing`, `Track*`, `FlatRide*`, `StaffMovement`, `ParkZone*`).
   - `WalkingCameraUIMode.GetHideMainHUD()` (`L173–176`) + `mainHUD:SetExplorerModeEnabled(true)` (`L42`) naturally hides the entire native build HUD while in Explore mode!
   - `Presence.RequestViewFriend` (`pz2coop.presence.lua:3773–3779`) switches to `Select` + `Orbit` camera and must be blocked/hidden for Guests (keep `GoToFriend` which stays in `WalkingCamera`).
   - Vehicle seating note: `0x13 VEHICLE_POSE_20HZ` is blocked for `Viewer` in `peer_hub.hpp:29–33`, so Guests should only enter passenger seats `2..4` (matching IMP-02: *"riding as passengers"*).

### IMP-03 (Host Dragging Walking Guests)
1. **Existing Explore avatar placement visual & raycast:**
   - Vanilla `editors.cameras.walkingcamerainituimode.lua:31–109` spawns `"Char_Props_PlacementRing"`, sets `"hand_pointer"` / `"invalid"` cursor, and calls `WalkingCamera.GetStartingPos(tModeData, tWorldAPIs)` (`walkingcamera.lua:337–383`), which runs physics + voxelterrain + path raycasts and validates walkable clearance via `voxelterrain:SphereTest(voxelTerrainID, vTarget, nRadius) == 1`.
   - `src/ovl_mod/pz2coop.presence.lua:3274–3666` (`InstallExploreInitWrap`, `EnterNativeExplore`) **already wraps** `WalkingCameraInitUIMode` with a suspended avatar (`$PickedUp_Loop` while hovering, `$PickedUp_Out` on drop) above `Char_Props_PlacementRing`!
2. **Remote avatar picking, state guards & teleport:**
   - `Presence.GetFriendBody(_nSlot)` (`L4338`) and `Presence.GetFriendPose(_nSlot)` (`L4375`, `mode >= 1` = walking) give live walking peer positions. Remote avatars have no native `Select` component, so Host world-pickup uses `RaycastUtils.GetCursorRaycast` capsule-distance testing against walking peers (plus a `"Move"` button in `CoopMenu` player list as an accessible fallback).
   - Seated check: `Actions.GetActiveSeat()` (`pz2coop.actions.lua:755`), `Actions.StandUp(true)` (`L759`).
   - In-vehicle check: `Vehicles.IsLocalInVehicle()` (`pz2coop.vehicles.lua:3093`) and Host-side `Vehicles.GetState().tSeats` for target slot.
   - Local teleport on receipt: `CameraModeManager:RequestMode("Walking", {vStartingPos = vStart, vStartingYPR = vYPR})` when already in `WalkingCamera`, or `BaseUIMode.SetNewMode("WalkingCamera", ...)` (`pz2coop.presence.lua:3752–3757`).

---

## 3. Implementation Plan

### 3.1 Implement Strict Guest Role (`IMP-02`)
1. **Park entrance spawn helper (`src/ovl_mod/pz2coop.presence.lua`):**
   - Add `Presence.GetEntranceSpawnPose()`: query `tWorldAPIs.park:GetSpawnPoints()` / `GetParkEntrances()` (fallback `GetParkEntranceFocus()` -> `GetResearchOutpost()` -> `Vector3.Zero`), raycast down to walkable ground via `CameraUtils.FocusRaycast`, and add `WalkingCamera.GetDefaultWalkingHeight()` to return `{vEyePos, vYPR}`.
   - Add `Presence.TeleportToEntrance()`: stands up if seated, exits vehicle if passenger, and transitions to `WalkingCamera` at `GetEntranceSpawnPose()`.
2. **Strict Guest locks (`src/ovl_mod/pz2coop.presence.lua`):**
   - Track `Bridge.IsStrictGuest()` (`sRole == "client"` and self slot role == `"viewer"`).
   - Wrap `CameraModeManager.DoesScenarioPreventModeChange`, `CameraModeManager.RequestMode`, `CameraModeManager.RequestDefaultMode`, `WalkingCameraUIMode.ExitMode`, and `BaseUIMode.SetNewMode`:
     - When `Bridge.IsStrictGuest()` is true, allow only `"WalkingCamera"`, `"DriveVehicle"` (passenger), `"Photo"` (returning to `"WalkingCamera"` on exit), and pause/co-op modals.
     - Block and immediately redirect any free-cam (`Standard`, `Freelook`, `Orbit`, `Focus`, `QuickShot*`, `CameraRoute*`) or build/edit mode back to `"WalkingCamera"`.
   - Restrict `Presence.RequestViewFriend` when `Bridge.IsStrictGuest()` is true.
   - In `pz2coop.vehicles.lua`: when `Bridge.IsStrictGuest()` is true, only allow boarding passenger seats `2..4` (if seat 1 is requested, assign next free passenger seat or show `"Guests can ride as passengers"`).
3. **Initial join & live role switches (`src/ovl_mod/managers.pz2coopmanager.lua`):**
   - On park start (`_Start`) as a `"viewer"`, automatically call `Presence.TeleportToEntrance()` once world/camera is ready so Guests spawn at the park entrance like normal zoo guests.
   - On `role_changed`:
     - `builder -> viewer`: immediately cancel any active build tool/UI mode (`BaseUIMode.SetNewMode("WalkingCamera", ...)` at current walkable ground or park entrance if airborne/invalid), activate strict locks, and notify `"Role changed to Guest"`.
     - `viewer -> builder`: release strict locks and notify `"Role changed to Builder — free-cam & building unlocked"`.
4. **Return to Entrance / Unstuck UI (`src/ovl_mod/pz2coop.ui.lua`, `src/ovl_ui/CoopMenu.js`):**
   - Add command `"return_entrance"` in `UI` -> `Presence.TeleportToEntrance()`.
   - Render a prominent `"Return to Entrance"` button in `CoopMenu.js` whenever `isGuest` is true (and hide the `"View"` free-cam button for Guests).

### 3.2 Implement Host Dragging Walking Guests (`IMP-03`)
1. **Host pickup & placement mode (`src/ovl_mod/pz2coop.presence.lua`):**
   - Allow Host (when in `Select` / free-cam mode) to pick up a walking Guest either by clicking on their walking avatar (cursor raycast capsule hit against `GetFriendPose(slot)` where `mode >= 1`) OR via a `"Move"` action on that player's row in `CoopMenu`.
   - **Edge-case guards before pickup:**
     - Check target slot is walking (`mode >= 1`) and **not** in a vehicle (`Vehicles.GetState().tSeats`) and **not** seated (or if seated, refuse with `"Player is seated"` / cleanly stand them up on drop — recommend refusing if in vehicle, and standing up cleanly if seated).
   - **Drag visual & walkable ground snap:**
     - Reuse the existing `Char_Props_PlacementRing` + suspended avatar preview (`$PickedUp_Loop`) and `WalkingCamera.GetStartingPos` raycast (`FocusRaycast_Physics` + `FocusRaycast_VoxelTerrain` + `FocusRaycast_Paths` + `voxelterrain:SphereTest`) so the Host gets the exact same visual and valid-ground snapping as Explore camera placement, with `"hand_pointer"` when valid and `"invalid"` cursor when over unwalkable terrain/water.
     - Temporarily hide the Guest's ground avatar while dragging so they aren't duplicated on Host's screen.
     - Right-click / Esc cancels drag and restores the Guest's avatar where they are.
     - Left-click on valid walkable ground plays `$PickedUp_Out` on Host and sends `0x12` `{k = "session", op = "relocate", slot = targetSlot, x = cm, y = cm, z = cm, yaw = mrad}` (reliable Channel 0).
2. **Protocol & Guest receipt (`pz2coop.bridge.lua`, `managers.pz2coopmanager.lua`, `pz2coop.presence.lua`):**
   - Add `"relocate"` to `c_tHostSessionOps` in `pz2coop.bridge.lua:1110` (host-only; guests cannot spoof it).
   - On Guest receipt (matching `nSelfSlot`):
     - Validate finite coordinates within `[-1000, 1000]` m.
     - If currently in a vehicle, ignore safely (race guard).
     - If seated (`Actions.GetActiveSeat()`), call `Actions.StandUp(true)`.
     - Teleport smoothly to `(x, y, z, yaw)` via `RequestMode("Walking", ...)` / `SetNewMode("WalkingCamera", ...)`.
     - Show a subtle, non-intrusive notice/toast (`"Host moved you"`).

### Edge Cases & Risks
- **Photo mode (`F`) for Guests:** If allowed, exiting Photo mode MUST return to `"WalkingCamera"`, never `"Select"`. Verify `PhotoMode` exit hook.
- **Guest disconnects while Host is mid-drag:** On `peer_disconnected` / `player_list` removing `targetSlot`, immediately cancel drag mode, destroy the placement ring & suspended preview, and restore cursor.
- **Re-entrancy (`AGENTS.md` Rule 2):** Relocation teleport updates local walking pose which naturally broadcasts back over `0x10` presence; ensure no echo loop on `relocate` itself.

---

## 4. Verification & Exit Criteria

### Automated Tests (Offline + Live)
1. **Offline Tests:**
   - `node tools/test_ui_js.mjs`
   - `python tools/run_all_tests.py`
2. **Live Autotests (`tools/verify_gate.py` required plans):**
   - `python tools/build_ovl_mod.py --install`
   - `python tools/test_live_game.py --plan players`
   - `python tools/test_live_game.py --plan avatar_ui`
   - `python tools/test_live_game.py --plan coop_ui`
   - `python tools/test_live_game.py --plan vehicle_coop`
   - Add live test cases in `pz2coop.at_players.lua` / `pz2coop.at_avatar_ui.lua`:
     - Simulate `role_changed` to `"viewer"` while in a build/Select mode -> asserts immediate transition to `WalkingCamera` and rejection of `SetNewMode("Select")` / `SetNewMode("Terrain")`.
     - Trigger `TeleportToEntrance()` -> asserts eye position is near park entrance on walkable ground.
     - Simulate `role_changed` back to `"builder"` -> asserts free-cam / `Select` is unlocked again.
     - Inject host-only `relocate` op -> asserts walking local player moves to target coords (and stands up first if seated), while a spoofed non-host `relocate` is rejected by `bridge.lua`.

### 2-PC Manual Verification Required (Flag Explicitly in Reply)
- Guest joins -> spawns at park entrance, cannot exit Explore mode or open build tools, can walk/sit/emote/ride as passenger, and `"Return to Entrance"` works.
- Host switches Builder -> Guest mid-build -> tool cancels immediately into Explore mode; switching back to Builder restores free-cam & build tools.
- Host drags walking Guest in Explore mode -> sees suspended avatar + placement ring, snaps to valid ground, Guest relocates cleanly with subtle notice; dragging is safely blocked/handled if Guest is in a vehicle or seated.

### Atomic Commit Boundary
- Commit 4: `feat(guest): strict Guest role locks, entrance spawn & Host drag-to-relocate (IMP-02, IMP-03)`
