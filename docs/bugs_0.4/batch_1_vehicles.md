# Batch 1 - 4-Seat Research Vehicles (`VEH-01` to `VEH-05`)

**Recommended Model / Effort:** Opus (High)  
**Primary Scope:**
- `src/ovl_mod/pz2coop.vehicles.lua`
- `src/ovl_mod/pz2coop.avatar.lua` *(only for seated/driving clip hooks)*
- `src/ovl_mod/pz2coop.autotest.lua` *(add/update vehicle regression checks)*

**Protocol Reference (`docs/NETWORK_PROTOCOL.md`):**
- `0x12` (`PRESENCE_AVATAR`, Channel 0 Reliable): `{k = "vehicle", op = "seat" | "lights" | "recall" | "respawn"}`
- `0x13` (`VEHICLE_POSE_20HZ`, Channel 1 Unreliable): `{k = "vpose", x, y, z, yaw, pitch, roll, spd, steer}`

**Known Cobra Engine Notes (`docs/LUA_API_MAP.md` §12):**
- Avatar clips live in `Guests.ovl` (`BakedAnimation` + `api.animationcontrol.SetBaseAnimation`) and start-screen vehicle driver clips (`DriveBuggySteerLeft/Right/Straight`) exist in the avatar motion graph. Verify exact clip names in `decompiled_lua/vanilla/` before referencing them.
- Never spawn bare `Peep` / `Peep_Acc` / `Peep_Avatar` or set `MotionGraphName = ""` (causes `PlanetZoo2.exe+0xb9af7b2` crash).

---

## Bugs in This Batch

- [ ] **[VEH-01] [Critical] Vehicle Teleports / Breaks When Host Exits Guest-Driven Vehicle**
  - **Repro:** Guest is driving (Seat 1), Host is riding as passenger, Host exits the vehicle.
  - **Observed:** Vehicle breaks and teleports away on one peer's screen while remaining normal for the Guest driver.
  - **Investigation targets:**
    - Inspect seat-exit handler (`op = "seat"`), local vehicle ownership/authority release on exit, and whether exiting triggers a stale transform restore, recall, or `VEHICLE_POSE_20HZ` (`0x13`) interpolation/authority conflict.
    - Ensure passenger exit never mutates the driver's vehicle control state or resets the vehicle transform while Seat 1 is occupied by the remote peer.

- [x] **[VEH-02] [Medium] Missing Driver Animation When Guest Drives**
  - **Observed:** No driving animation plays on the Guest avatar when the Guest is in Seat 1 driving the research vehicle.
  - **Investigation targets:**
    - Check how Seat 1 selects and applies the driving clip/pose on remote avatars vs. local driver in `pz2coop.vehicles.lua` and `pz2coop.avatar.lua`.

- [ ] **[VEH-03] [Medium] Standing Idle Animation Plays Inside Vehicle for Guests**
  - **Observed:** Seated Guest avatars play the standing idle animation (e.g., `$StandBaseIdle01`) while sitting inside the vehicle.
  - **Investigation targets:**
    - Check whether `pz2coop.presence.lua` / `pz2coop.avatar.lua` locomotion ticks are overwriting the seated animation state every frame while the peer is seated in a vehicle.
    - Lock locomotion animation updates while seated and apply a verified seated/driving clip.

- [ ] **[VEH-04] [Medium] Vehicle Audio Detached When Guest Drives**
  - **Observed:** Vehicle engine/driving sounds become spatially disconnected or fail to follow the vehicle when the Guest is driving.
  - **Investigation targets:**
    - Check how `0x13` (`VEHICLE_POSE_20HZ`) updates vehicle transforms on the non-driving peer (e.g., updating only a visual child vs. root/audio entity, or audio emitter not being updated/synced when the remote player drives).

- [x] **[VEH-05] [Low] Passengers Can Toggle Headlights**
  - **Observed:** Non-driver passengers can turn vehicle headlights on/off (`L`).
  - **Fix requirement:** Gate both local headlight input (`L`) and incoming `0x12` `op = "lights"` handling so only the occupant of Seat 1 (Driver) can toggle headlights.

---

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification where feasible; quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"` for 2-PC-only symptoms).
3. Commit atomically (`fix(vehicles): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.

---

## Batch 1 Results (2026-11-29, solo live plan `vehicle_coop`, `src/ovl_mod/pz2coop.at_vehicle_coop.lua`)
Solo emulation: loopback mirror = friend, friend seat written into the seat registry, friend driving fed as `0x13` poses.
- **VEH-02 fixed:** friend in Seat 1 now gets the vanilla motion-graph driver rig (`StartScreenAvatar` "driver" under a
  `PZ2CoopFriendDriver` holder on `SeatDriver`), steering from `vpose.steer`; presence friend body hidden once the rig is
  ready. Live: `veh_remote_driver_rig PASS`. Visual look on a 2nd PC not yet confirmed.
- **VEH-05 fixed:** `ToggleHeadlights` refuses unless local Seat 1; incoming `op = "lights"` applied only when the friend
  holds Seat 1; reconnect resync sends lights only from the driver. Live: `veh_lights_driver_only PASS`.
  (The "Headlights" prompt is still listed for passengers.)
- **VEH-03 not reproduced solo:** friend (seat 3) and own (seat 2) bodies both play `TM$OnRideSitIdle`
  (`veh_seated_clips PASS`). Needs 2-PC diag.log from both peers (look for `friend avatar built ... animated false`).
- **VEH-01 not reproduced solo:** vehicle keeps tracking fed driver poses after a local passenger exit
  (`veh_passenger_exit_tracks PASS`, max error 0.42 m, no flip). Needs 2-PC repro with both diag logs.
- **VEH-04 open:** a pose-driven vehicle reports native `GetVehicleSpeed = 0` on the non-driving peer (logged by
  `veh_passenger_exit_tracks`), so engine audio likely sees a parked vehicle. No verified API to feed speed to audio yet.
