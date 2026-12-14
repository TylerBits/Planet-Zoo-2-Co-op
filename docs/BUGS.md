# Open Bugs

Actively unfixed bugs from 2-PC playtests (`Sandbox` / `Career`). Closed bugs live in `git log`; solo-verified fixes awaiting 2-PC confirmation live in [`PENDING_2PC.md`](PENDING_2PC.md).
Test rules: `AGENTS.md` rule 10. Active fix pack: [`docs/plans/v0.6.3_fixes/README.md`](plans/v0.6.3_fixes/README.md) (v0.6.3 2-PC playtest; older: [`v0.6.1_fixes`](plans/v0.6.1_fixes/README.md)).

| ID | Pri | Symptom | Pointer |
|---|---|---|---|
| **BLD-20** | **P0 Freeze** | Host froze (0-1 % CPU) when Guest placed the `HAB_Afri_Avian_L` premade (reports #10/#11, twice). Sender cause fixed (`regionsync.lua` learns the zoo's habitats at load; the aviary's empty gate message sent every loaded habitat's walls as one 374-post pieces packet). Receiver freeze not reproduced solo (`bw_big_open_fence[_replace]`: 368 posts, longest frame 0.07 s); next freeze writes a `LuaStall` report (`LOG-03`) | `pz2coop.regionsync.lua`, `src/proxy_dll/mem_bridge.cpp` |
| **ANI-07** | **P1 Sync** | Birds "flying around in a box" from session start, before any premade (2-PC, reports #10/#11 session); which PC and what "box" means not confirmed yet | `pz2coop.mobsync.lua` |
| **CAR-01** | **P0 Watch** | Career 5s post-join stability watch (join verified 2-PC; Phase 1 guards solo-verified) | `managers.pz2coopmanager.lua`, `pz2coop.careersync.lua`, `pz2coop.physicssync.lua` |
| **NET-05** | **P0 Boot** | Abrupt ~1 s early-boot cutoffs before `Main.ovl` (3 logs; relates to `NET-08`) | `src/proxy_dll/diag.cpp`, `src/proxy_dll/steam_p2p.cpp` |
| **VEH-09** | **P1 Sync** | Host exiting vehicle teleports car to outpost on Guest; snaps back on re-enter | `pz2coop.vehicles.lua` · [`05_vehicles_outpost_and_speed.md`](plans/v0.6.1_fixes/05_vehicles_outpost_and_speed.md) |
| **VEH-10** | **P1 Sync** | Placing Research Outpost duplicates all cars from all outposts (`bMultipleOutposts`); v0.6.3 Host still logs `remote change refused ... bMultipleOutposts` | `pz2coop.vehicles.lua`, `src/proxy_dll/vehicle_patch.cpp` · [`05_vehicles_outpost_and_speed.md`](plans/v0.6.1_fixes/05_vehicles_outpost_and_speed.md) |
| **VEH-11** | **P1 Sync** | Vehicles racing don't match speed (Host slightly faster than Guest) | `pz2coop.vehicles.lua`, `src/proxy_dll/vehicle_patch.cpp` · [`05_vehicles_outpost_and_speed.md`](plans/v0.6.1_fixes/05_vehicles_outpost_and_speed.md) |
| **ANI-06** | **P1 Sync** | Aquarium / DLC fish fail to sync between Host and Guest (0 animal sync events logged). Not reproduced solo: `Trout_Brown` and shoal `Anemonefish_Clown` adds sync (`ac_shoal_add_send` PASS); DLC species and the trade-center buy route untested | `pz2coop.animalsync.lua`, `pz2coop.mobsync.lua` · [`08_aquarium_fish_sync.md`](plans/v0.6.1_fixes/08_aquarium_fish_sync.md) |
| **VEH-13** | **P1 Sync** | Friend swapping seat into Driver teleports the car back to its outpost; peers key the same car with z offset 399 (`vehicle_key_miss`) | `pz2coop.vehicles.lua` · [`02_vehicle_seat_swap_teleport.md`](plans/v0.6.3_fixes/02_vehicle_seat_swap_teleport.md) |
| **UI-04** | **P1 UI** | Steam Invite button does not return after Host kicks a friend (v0.6.3 release; fix `d671a39` landed after the release, kick path untested) | `src/ovl_ui/CoopMenu.js` · [`01_invite_after_kick.md`](plans/v0.6.3_fixes/01_invite_after_kick.md) |
| **PHY-02** | **P1 Sync** | Guest cannot knock physics toys in Host's zoo (Guest sends `phys_claim`, Host logs no grant) | `pz2coop.physicssync.lua` · [`03_guest_physics_hits.md`](plans/v0.6.3_fixes/03_guest_physics_hits.md) |
| **VEH-01** | **P1 Crit** | Passenger leaving guest-driven vehicle teleports/breaks (unreproduced solo; check 2-PC) | `pz2coop.vehicles.lua` |
| **PHY-01** | **P1 High** | Fences have no collision on foot in 2-PC (unreproduced solo `fw_wall_walk_block`); vehicles do collide with path fences (v0.6.3 2-PC) | `pz2coop.regionsync.lua` |
| **BLD-17** | **P1 Sync** | Redo of own undo sometimes leaves gaps in paths (2-PC); undo/redo also a bit laggy | `pz2coop.buildsync.lua` |
| **VEH-07** | **P1 Limit** | No vehicle-to-vehicle collision (Cobra physics limitation; post-1.0 backlog) | `pz2coop.vehicles.lua`, `src/proxy_dll/vehicle_patch.cpp` |
| **NPC-03** | **Backlog** | Fired staff vanish instantly on Guest instead of walking out | `pz2coop.staffsync.lua` |
| **VEH-12** | **Backlog** | Vehicles cannot drive through aquarium guest gates (deferred post-release) | `pz2coop.vehicles.lua` |
| **AVA-07** | **P2 Polish** | Chair stand-up rubberbands; benches rubberband on both sitting and standing; partner sitting rubberbands (re-confirmed v0.6.3) | `pz2coop.actions.lua`, `pz2coop.seats.lua`, `pz2coop.presence.lua` · [`07_seating_chairs_and_benches.md`](plans/v0.6.1_fixes/07_seating_chairs_and_benches.md) |
| **AVA-09** | **P2 Polish** | Host standing up plays the wrong animation | `pz2coop.actions.lua`, `pz2coop.seats.lua` · [`06_seating_and_standup.md`](plans/v0.6.3_fixes/06_seating_and_standup.md) |
| **SIM-04** | **P2 Sim** | Weather and season sync, Host/Builder only (Live Solo `sl_sky` PASS, needs 2-PC); winter guest NPC outfits still differ | `managers.pz2coopmanager.lua` · [`09_builder_time_and_weather.md`](plans/v0.6.1_fixes/09_builder_time_and_weather.md) |
| **VEH-04** | **P2 Med** | Engine sound does not follow guest-driven vehicle (no vanilla speed/RPM audio API) | `pz2coop.vehicles.lua` |
| **TER-01** | **P2 Med** | Terrain stamp Undo / Redo: fixed Live Solo (`mp_terrain_stamp_undo`, shape stamps); height stamps and 2-PC not verified | `pz2coop.terrainsync.lua` |
| **FEAT-01** | **P3 Feat** | Host-controlled step height slider syncs (`sth=100`) but does not affect in-game climb | `pz2coop.presence.lua`, `pz2coop.bridge.lua` · [`06_nametags_and_step_height.md`](plans/v0.6.1_fixes/06_nametags_and_step_height.md) |

## Career Animal Crash Note
- In Career (`CAREER_0_Career_Zoo_01_01`), calling `IsAnimalBoxed`/`IsBoxAnimating`/`GetCurrentLocationType`/`IsInHabitat`/`IsHabitat` or reading `HabitatInTradeCenterWithEntities` crashed `PlanetZoo2.exe+0x36da7d` (`habitat:IsAquarium` alone is safe). Keep Career-triggered paths free of those calls (`CAR-01`).
