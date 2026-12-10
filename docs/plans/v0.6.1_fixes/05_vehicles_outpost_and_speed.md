# 05 — Vehicles: Exit Teleport, Outpost Car Duplication & Speed Parity

- **Priority:** P1 (Sync)
- **IDs:** `VEH-09`, `VEH-10`, `VEH-11` *(Backlog ref: `VEH-12` — do NOT implement here)*
- **Dependencies:** None
- **Target commit:** `fix(vehicles): keep parked pose on host exit, stop outpost car duplication & match race speed`

## Issues
- **`VEH-09`:** When Host exits a vehicle, the vehicle teleports back to the research outpost *only on Guest's screen*; when Host re-enters, it teleports back to where Host left it.
- **`VEH-10`:** When Friend placed a research outpost, it duplicated **all** cars — including cars from other existing research outposts.
- **`VEH-11`:** Vehicles racing each other don't match speed — Host seems slightly faster than Guest.
- *(Post-release backlog, out of scope: `VEH-12` — vehicles cannot drive through aquarium guest gates.)*

## In-Scope Files & Pointers
- `src/ovl_mod/pz2coop.vehicles.lua` — `SpeedPct` (L178), `EnsureVehicleRecord` / `RekeyVehicleRecord` (L785), `ResolveVehicleByVid` (L964), `RefreshVehicles` (L1034–1078), remote seat exit / kinematic release / parked vehicle pose persistence, `nAppliedSpeedPct` (L164) & `vehicle_patch` sync.
- `src/proxy_dll/vehicle_patch.cpp` & `src/proxy_dll/vehicle_patch.hpp` — multi-outpost binary patch (`bMultipleOutposts`) and vehicle speed multiplier patching.
- `src/ovl_mod/pz2coop.bridge.lua` — `GetHostVehSpeed` / `vspd` sync.
- `tools/test_vehicles.py` & `src/ovl_mod/pz2coop.at_vehicle_coop.lua`.
- **Out of scope:** `VEH-12` aquarium guest gates (backlog), `VEH-07` car-to-car collision (post-1.0), `pz2coop.presence.lua` step height/labels (Doc 06).

## Confirmed Log Evidence (2026-12-09 `<game>\PZ2Coop\`)
- **`VEH-10` (SMOKING GUN):** `diag.log:L5324–5452`:
  - `L5324/L5350/L5365`: `build sync: remote change refused by the editor, reasons: bMultipleOutposts,bUnknown` (3 consecutive preview/commit refusals when friend placed a Research Outpost!).
  - `L5391` & `L5414`: **Two distinct vehicle entities (`121175` and `121382`) spawned at the EXACT same outpost spawn point `(-4745,130,13142)`!** Previewing/retrying a refused Research Outpost (or triggering outpost rebuild) spawns duplicate vehicles; also check why `bMultipleOutposts` still fired despite `L5: vehicle_patch: multiple outposts enabled` & `L187: api.undo wrapped`.

## Investigation & Fix Steps
1. **`VEH-09` (Host exit teleports car to outpost on Guest):**
   - Trace what happens on Guest when Host sends seat-exit (`0x12 k="vehicle"` exit / `seat=nil`).
   - Check if Guest stops kinematic drive (`StopKinematicallyDriven` or drops `0x13` mirror) and Cobra's vehicle physics/outpost manager snaps the unoccupied vehicle back to its `VehicleSpawnPoint` (or if Guest re-enables physics at an un-updated transform / misses a final parked pose packet!).
   - Fix: Host emits final authoritative parked world transform (`pos + quat`) on exit; Guest places and settles/holds the vehicle at that parked transform (without letting the outpost auto-reset it to `VehicleSpawnPoint`) until another player enters or explicitly recalls it.
2. **`VEH-10` (Placing research outpost duplicates all cars from all outposts):**
   - Inspect `src/proxy_dll/vehicle_patch.cpp` and `decompiled_lua/vanilla/` Research Outpost placement/vehicle-spawn logic, plus `BuildSync` remote outpost commit.
   - Hypothesis: placing a new outpost triggers a park-wide vehicle-spawn event (or `vehicle_patch` bypasses the singleton check without scoping spawns to the newly placed outpost, or `RefreshVehicles` / `BuildSync` replays/re-initializes existing outposts so every outpost spawns another car).
   - Reproduce live by placing Outpost 1, then placing Outpost 2 (locally and via remote mirror/blueprint) and counting total spawned vehicles (`expected = 2`, not `3` or `4`). Scope spawning strictly 1-car-per-outpost.
3. **`VEH-11` (Host slightly faster than Guest when racing):**
   - Compare how `SpeedPct()` (L178) and `vehicle_patch.cpp` apply the speed multiplier on Host vs Guest (e.g. is `nAppliedSpeedPct` applied at a different time, only to primary vehicle, clamped/rounded differently, or affected by `GetHostVehSpeed()` vs local pref, or remote 20 Hz pose interpolation lag making the remote car *appear* behind while racing?).
   - Verify BOTH actual `GetVehicleSpeed()` (m/s) on Host vs Guest AND visual lead/lag under RTT (note: 50–100 ms RTT at 20 m/s = 1–2 m apparent lag unless velocity extrapolation/interpolation is matched!). Fix any true speed-multiplier disparity first and tune pose extrapolation if visual lag accounts for the perceived gap.

## Verification
- **Offline:** `python tools/build_dll.py` (if C++ touched) + `python tools/run_all_tests.py --quiet` (`test_vehicles`).
- **Live cold:** `python tools/test_live_game.py --plan vehicle_coop --quiet`, `--plan avatar_ui --quiet` (add cases: remote driver exit keeps parked pose >5 s without snapping to outpost; placing 2nd outpost keeps exact 1 vehicle per outpost; verify speed multiplier applies equally to all vehicles).
- **2-PC only (flag explicitly):** Host exiting vehicle away from outpost stays parked on Guest; Friend placing 2nd outpost produces exactly 2 total cars; side-by-side 2-PC drag race speed parity.

## Done Criteria
- [ ] Offline tests & C++ selftest pass
- [ ] Cold `vehicle_coop` & `avatar_ui` pass with verbatim `AUTOTEST_CHECK ... PASS` quoted
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
