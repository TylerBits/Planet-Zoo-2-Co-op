# v0.6.1 2-PC Playtest — Token-Optimized Fix Pack

Source: v0.6.1 2-PC playtest (**22 issues** — 21 actionable + 1 post-release backlog — and **16 verified positives**).
One doc = one focused AI session, one non-overlapping file set, one atomic commit. Follow `AGENTS.md` rules 1–4 & 9–11 (surgical edits, echo suppression, zero-ID spatial keys, SPSC queues, reproduce-first, verbatim `AUTOTEST_CHECK ... PASS` before claiming fixed).

---

## 1. Execution Table

| # | Doc | Pri | IDs | Subsystem | Live Plans (`verify_gate.py`) | Done |
| :-: | :--- | :-: | :--- | :--- | :--- | :-: |
| 1 | [01_session_lobby_and_ui_recovery.md](01_session_lobby_and_ui_recovery.md) | P0/P1 | `NET-06`, `NET-07`, `UI-03`, `NET-08` | Trade Center kick, stale host lobby, post-crash missing UI & Steam relaunch | `coop_ui`, `session_ledger`, `join_hold` | [x] |
| 2 | [02_crashes_dlc_and_concurrent_build.md](02_crashes_dlc_and_concurrent_build.md) | P0 | `CRASH-01`, `BLD-13`, `BLD-14`, `TER-02` | Crash log triage, non-DLC object crash, concurrent decor & terrain-push+build crash | `mirror_place`, `build_queue`, `build_water` | [x] |
| 3 | [03_terrain_sync_performance.md](03_terrain_sync_performance.md) | P1 | `PERF-03` | Terrain modification lag (after Doc 02) | `mirror_place` | [x] |
| 4 | [04_paths_and_null_barriers.md](04_paths_and_null_barriers.md) | P1 | `BLD-15`, `BLD-16` | Sloped path move disconnects, null barriers missing on host | `mirror_place`, `fences_water` | [x] |
| 5 | [05_vehicles_outpost_and_speed.md](05_vehicles_outpost_and_speed.md) | P1 | `VEH-09`, `VEH-10`, `VEH-11` | Host-exit outpost teleport, outpost car duplication, race speed mismatch | `vehicle_coop`, `avatar_ui` | [ ] |
| 6 | [06_nametags_and_step_height.md](06_nametags_and_step_height.md) | P2 | `AVA-03`, `AVA-08`, `FEAT-01` | Inconsistent/missing guest name tags on host, step height not working | `avatar_ui`, `players`, `guest_resync` | [~] name tags done & 2-PC verified; `FEAT-01` step height untested |
| 7 | [07_seating_chairs_and_benches.md](07_seating_chairs_and_benches.md) | P2 | `AVA-07` | Chair stand-up & bench sit+stand rubberband (after Doc 06) | `seats`, `players`, `avatar_ui` | [ ] |
| 8 | [08_aquarium_fish_sync.md](08_aquarium_fish_sync.md) | P1 | `ANI-06` | Aquarium/DLC fish sync failure | `animal_aquarium_career`, `animal_staff`, `mob_sync_career` | [ ] |
| 9 | [09_builder_time_and_weather.md](09_builder_time_and_weather.md) | P2 | `SIM-05`, `SIM-04` | Builder friend can't change time, weather sync | `session_ledger`, `guest_resync` | [ ] |

---

## 2. Complete 22-Issue Map

| # | Playtest Report | ID | Doc |
| :-: | :--- | :--- | :--- |
| 1 | Name tags still inconsistently showing for guests and host | `AVA-03` | [06](06_nametags_and_step_height.md) |
| 2 | Moving sloped paths sometimes disconnects parts leaving jumps | `BLD-15` | [04](04_paths_and_null_barriers.md) |
| 3 | Friend closed PZ2 fully, still shows them hosting | `NET-07` | [01](01_session_lobby_and_ui_recovery.md) |
| 4 | Host exits vehicle -> teleports to outpost for guest; snaps back on re-enter | `VEH-09` | [05](05_vehicles_outpost_and_speed.md) |
| 5 | Single chair stand-up rubberbands; benches rubberband on sit and stand | `AVA-07` | [07](07_seating_chairs_and_benches.md) |
| 6 | Host opening Trade Center UI kicks guests (in-zoo UI must never kick) | `NET-06` | [01](01_session_lobby_and_ui_recovery.md) |
| 7 | Fish don't sync correctly (tested on DLC fish) | `ANI-06` | [08](08_aquarium_fish_sync.md) |
| 8 | Game crashed during testing | `CRASH-01` | [02](02_crashes_dlc_and_concurrent_build.md) |
| 9 | Host placing DLC objects crashes guest who doesn't own DLC | `BLD-13` | [02](02_crashes_dlc_and_concurrent_build.md) |
| 10 | After crash, must try opening game several times on Steam to launch | `NET-08` | [01](01_session_lobby_and_ui_recovery.md) |
| 11 | Host seems unable to see guests' name tags | `AVA-08` | [06](06_nametags_and_step_height.md) |
| 12 | Builder friend can't change time | `SIM-05` | [09](09_builder_time_and_weather.md) |
| 13 | Friend lagging badly when modifying terrain | `PERF-03` | [03](03_terrain_sync_performance.md) |
| 14 | Building decorations simultaneously had issues then crashed game | `BLD-14` | [02](02_crashes_dlc_and_concurrent_build.md) |
| 15 | Host uses terrain push then friend builds -> friend crashed | `TER-02` | [02](02_crashes_dlc_and_concurrent_build.md) |
| 16 | After crash, lost multiplayer UI on main menu until reinstalling mod | `UI-03` | [01](01_session_lobby_and_ui_recovery.md) |
| 17 | Weather doesn't sync | `SIM-04` | [09](09_builder_time_and_weather.md) |
| 18 | Vehicles racing don't match speed (host slightly faster) | `VEH-11` | [05](05_vehicles_outpost_and_speed.md) |
| 19 | Step height doesn't seem to work | `FEAT-01` | [06](06_nametags_and_step_height.md) |
| 20 | Vehicles can't drive through aquarium guest gates | `VEH-12` | **Backlog (Post-Release)** |
| 21 | Null barriers don't show for host when guest places them | `BLD-16` | [04](04_paths_and_null_barriers.md) |
| 22 | Friend placed research outpost -> duplicated all cars from all outposts | `VEH-10` | [05](05_vehicles_outpost_and_speed.md) |

---

## 3. Post-Release Backlog
- **`VEH-12`**: Vehicles cannot drive through aquarium guest gates (explicitly deferred post-release).

---

## 4. v0.6.1 Confirmed Working — Do Not Regress (16 Positives)
- [ ] `diag.log` generated on friend PC (`LOG-01`)
- [ ] Steam invite opens Join UI on main menu (`NET-02`)
- [ ] Report Bug UI appears in settings
- [ ] Banning & unbanning works
- [ ] Resync Zoo UI works for friend (`UI-02`)
- [ ] Habitats & aquariums place with working rotation for both host and guest (`BLD-10`, `BLD-11`)
- [ ] Teleport to nearest path (`Hold R`) works (`AVA-06`)
- [ ] Vehicle drift camera/feel works (`VEH-08`)
- [ ] No duplicate driver or standing avatar in vehicles (`VEH-06`, `VEH-03`)
- [ ] Sign text syncs and displays for other player
- [ ] Guests cannot fly in Guest mode
- [ ] Guest avatars sync with clothing
- [ ] Cannot sit on NPC-occupied seats
- [ ] Demoting friend from Builder to Guest works live
- [ ] Demoted Steam friend stays Guest after ban/unban/rejoin (`NET-04`)
- [ ] Friend joins Career mode (`CAR-01` join)

---

## 5. Session Starter Prompt (Copy-Paste)
```text
Execute `docs/plans/v0.6.1_fixes/<DOC_FILE>`.
1. Run `python tools/agent_status.py` first.
2. Read `docs/plans/v0.6.1_fixes/<DOC_FILE>` and only the listed symbol ranges.
3. Follow `AGENTS.md` (surgical edits, echo suppression, zero-ID spatial keys, offline TDD -> batched cold live run, quote `AUTOTEST_CHECK ... PASS`, flag 2-PC-only checks).
4. Update the checkbox in `docs/plans/v0.6.1_fixes/README.md`, then commit atomically (quote verbatim `AUTOTEST_CHECK ... PASS` lines in the commit message; do not edit `docs/BUGS.md`, `docs/FEATURE_STATUS.md`, or `docs/HANDOFF.md` during bug-fix sessions).
```
