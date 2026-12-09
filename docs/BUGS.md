# Open Bugs

Actively unfixed bugs from 2-PC playtests (`Sandbox` / `Career`). Closed bugs live in `git log`; solo-verified fixes awaiting 2-PC confirmation live in [`PENDING_2PC.md`](PENDING_2PC.md).
Test rules: `AGENTS.md` rule 10. Active fix pack: [`docs/plans/v0.6.1_fixes/README.md`](plans/v0.6.1_fixes/README.md).

| ID | Pri | Symptom | Pointer |
|---|---|---|---|
| **CAR-01** | **P0 Watch** | Career 5s post-join stability watch (join verified 2-PC; Phase 1 guards solo-verified) | `managers.pz2coopmanager.lua`, `pz2coop.careersync.lua`, `pz2coop.physicssync.lua` |
| **NET-05** | **P0 Boot** | Abrupt ~1 s early-boot cutoffs before `Main.ovl` (3 logs; relates to `NET-08`) | `src/proxy_dll/diag.cpp`, `src/proxy_dll/steam_p2p.cpp` |
| **VEH-09** | **P1 Sync** | Host exiting vehicle teleports car to outpost on Guest; snaps back on re-enter | `pz2coop.vehicles.lua` · [`05_vehicles_outpost_and_speed.md`](plans/v0.6.1_fixes/05_vehicles_outpost_and_speed.md) |
| **VEH-10** | **P1 Sync** | Placing Research Outpost duplicates all cars from all outposts (`bMultipleOutposts`) | `pz2coop.vehicles.lua`, `src/proxy_dll/vehicle_patch.cpp` · [`05_vehicles_outpost_and_speed.md`](plans/v0.6.1_fixes/05_vehicles_outpost_and_speed.md) |
| **VEH-11** | **P1 Sync** | Vehicles racing don't match speed (Host slightly faster than Guest) | `pz2coop.vehicles.lua`, `src/proxy_dll/vehicle_patch.cpp` · [`05_vehicles_outpost_and_speed.md`](plans/v0.6.1_fixes/05_vehicles_outpost_and_speed.md) |
| **ANI-06** | **P1 Sync** | Aquarium / DLC fish fail to sync between Host and Guest (0 animal sync events logged) | `pz2coop.animalsync.lua`, `pz2coop.mobsync.lua` · [`08_aquarium_fish_sync.md`](plans/v0.6.1_fixes/08_aquarium_fish_sync.md) |
| **VEH-01** | **P1 Crit** | Passenger leaving guest-driven vehicle teleports/breaks (unreproduced solo; check 2-PC) | `pz2coop.vehicles.lua` |
| **PHY-01** | **P1 High** | Fences have no collision in 2-PC (unreproduced solo `fw_wall_walk_block`) | `pz2coop.regionsync.lua` |
| **VEH-07** | **P1 Limit** | No vehicle-to-vehicle collision (Cobra physics limitation; post-1.0 backlog) | `pz2coop.vehicles.lua`, `src/proxy_dll/vehicle_patch.cpp` |
| **VEH-12** | **Backlog** | Vehicles cannot drive through aquarium guest gates (deferred post-release) | `pz2coop.vehicles.lua` |
| **AVA-03** | **P2 UX** | Name tags inconsistently show for guests and host (`Bridge.lua:628` `Session` nil error) | `pz2coop.presence.lua`, `pz2coop.bridge.lua` · [`06_nametags_and_step_height.md`](plans/v0.6.1_fixes/06_nametags_and_step_height.md) |
| **AVA-08** | **P2 UX** | Host cannot see guests' name tags (`Bridge.GetHostHideTags` calls nil `Session()` on 2-PC Host) | `pz2coop.bridge.lua`, `pz2coop.presence.lua` · [`06_nametags_and_step_height.md`](plans/v0.6.1_fixes/06_nametags_and_step_height.md) |
| **AVA-07** | **P2 Polish** | Chair stand-up rubberbands; benches rubberband on both sitting and standing | `pz2coop.actions.lua`, `pz2coop.seats.lua`, `pz2coop.presence.lua` · [`07_seating_chairs_and_benches.md`](plans/v0.6.1_fixes/07_seating_chairs_and_benches.md) |
| **SIM-05** | **P2 Sim** | Builder friend cannot change time of day (needs `tod_req` guest->host path) | `managers.pz2coopmanager.lua`, `pz2coop.bridge.lua` · [`09_builder_time_and_weather.md`](plans/v0.6.1_fixes/09_builder_time_and_weather.md) |
| **SIM-04** | **P2 Sim** | Weather and seasons not synced; winter guest NPC outfits differ | `managers.pz2coopmanager.lua` · [`09_builder_time_and_weather.md`](plans/v0.6.1_fixes/09_builder_time_and_weather.md) |
| **VEH-04** | **P2 Med** | Engine sound does not follow guest-driven vehicle (no vanilla speed/RPM audio API) | `pz2coop.vehicles.lua` |
| **TER-01** | **P2 Med** | Per-player terrain stamp undo (`G2`) deferred (failed live; painting works 2-PC) | `pz2coop.terrainsync.lua` |
| **FEAT-01** | **P3 Feat** | Host-controlled step height slider syncs (`sth=100`) but does not affect in-game climb | `pz2coop.presence.lua`, `pz2coop.bridge.lua` · [`06_nametags_and_step_height.md`](plans/v0.6.1_fixes/06_nametags_and_step_height.md) |

## Career Animal Crash Note
- In Career (`CAREER_0_Career_Zoo_01_01`), calling `IsAnimalBoxed`/`IsBoxAnimating`/`GetCurrentLocationType`/`IsInHabitat`/`IsHabitat` or reading `HabitatInTradeCenterWithEntities` crashed `PlanetZoo2.exe+0x36da7d` (`habitat:IsAquarium` alone is safe). Keep Career-triggered paths free of those calls (`CAR-01`).
