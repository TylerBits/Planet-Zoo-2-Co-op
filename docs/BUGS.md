# Open bugs

Found in the 2-PC test of v0.4 (Steam, Sandbox and Career). "Guest" here is the connecting player, not a zoo visitor.
Closed bugs and the original batch notes: `git log -- docs/BUGS_0.4.md docs/bugs_0.4`.
Test rules: `AGENTS.md` rule 10. Remove an entry when its 2-PC check passes.

**Do not regress:** Career objectives sync from guest to host; Career cutscenes play on both PCs.

## Not solved
| ID | Severity | Symptom | Known so far |
|---|---|---|---|
| VEH-01 | Critical | The vehicle teleports or breaks on one screen when the host, a passenger, leaves a guest-driven vehicle | Not reproduced solo: it keeps tracking fed poses after a passenger exit (`veh_passenger_exit_tracks`, max error 0.42 m). Needs a 2-PC repro with both `diag.log` files. Check: seat exit must not change the driver's vehicle control state or transform |
| VEH-03 | Medium | Seated guests play the standing idle | Not reproduced solo: both bodies play `TM$OnRideSitIdle` (`veh_seated_clips`). In 2-PC logs look for `friend avatar built ... animated false` |
| VEH-04 | Medium | Engine sound does not follow a guest-driven vehicle | A pose-driven vehicle reports `GetVehicleSpeed = 0` on the other PC, so its audio likely sees a parked vehicle. No verified API feeds speed to audio |
| PHY-01 | High | Fences have no collision | Not reproduced: walls placed by the mod collide (`fw_wall_walk_block`). Related send bug repaired 2026-11-30: a habitat formed this session listed only its gate panel (`fw_habitat_gate_blueprint`) |

## Implemented, waiting for a 2-PC check
| ID | Symptom | Change and proof so far |
|---|---|---|
| NET-01 | Guest stays in the world when the host leaves | Host sends `host_left_world`; return to menu retries through `RequestReturnToStart`; a quitting host closes at once. Guest side offline only |
| SIM-01 | Time of day differs | Lighting follows the host (`sl_tod_override`). No sim-clock setter exists (`docs/LUA_API_MAP.md` §7.1), so the guest's HUD clock can still differ |
| SIM-02 | Pause and speed not synced | Host side live (`sl_pause_broadcast`, `sl_friend_speed_request`); guest side offline only |
| SIM-03 | Reputation differs | Host table laid over the guest's `ParkRatingManager` after each recalculation (`sl_rep_overlay`); guest side offline only |
| ANI-01 | Guest's animal does not appear on the host | Add waits for its habitat and is addressed by that habitat's position; live in Career, habitat and aquarium (`animal_career`, `animal_aquarium_career`). Shark not tried. Player-built habitats depend on fence sync |
| ANI-02 | Endless crate-opening loop | Waypoints no longer call `AttemptRequestToTransportAnimalToPosition` (the player's move order, boxes the animal). Offline only |
| ANI-03 | Animal positions differ | Staff and animal mirror, live solo (`mob_sync`) |
| ANI-05 | Animal objects missing in Career | Likely the ANI-04 cause (parts dropped while the host walks), which passes live. Re-test with the host walking; blueprint shelters in Career not re-tested |
| NPC-01 | Staff not synced | Hire and fire live (`animal_staff`), positions mirrored (`mob_sync`). Open: relocating staff, patrol zones |
| NPC-02 | Visitors not synced | Visitor mirror, live solo (`visitor_sync`) |
| BLD-05 | Water pump vanishes while the guest edits it | A remote-only settle no longer re-keys a part held in hand (`bw_no_echo`, `bw_pump_edit`). Holding a part while the friend builds needs 2 PCs |
| AVA-03 | Name label shows "friend" | `status` is asked again every 3 s while the name is missing. Offline only |

## Notes for animal work
- `python tools/test_live_game.py --plan animal_career --timeout 360` loads the save `CAREER_0_Career_Zoo_01_01` and removes
  the animals it spawned. Probe: `tools/eval_probes/animal_inventory.lua` (warm).
- In the Career zoo `animals:IsAnimalBoxed` / `IsBoxAnimating` / `GetCurrentLocationType` / `IsInHabitat`,
  `habitat:IsHabitat` or the `HabitatInTradeCenterWithEntities` list crashed the game (`PlanetZoo2.exe+0x36da7d`, twice, in
  one group with `habitat:IsAquarium`, which is safe when called alone). Not bisected; no mod code calls the others.
