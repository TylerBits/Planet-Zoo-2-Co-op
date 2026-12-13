# v0.6.3 2-PC Playtest — Token-Optimized Fix Pack

Source: 2-PC playtest of the GitHub v0.6.3 release (2026-12-12): **13 positives** (recorded in `docs/RELEASE_CHECKLIST.md`), **11 open items** + 1 crash from in-game report issue #9.
Logs: GitHub issues #8 (host) and #9 (guest + crash) link to the private Discord `github-reports` forum. Local copies (not committed): `build/reports/0.6.3/host/diag.log`, `build/reports/0.6.3/guest/diag.prev.log` (the 0.6.3 session) and `build/reports/0.6.3/guest/crash_20261211_111416.log`. Re-fetch with the PZ2 Bot (`DISCORD_TOKEN` env only, Message Content Intent on).
One doc = one session, one non-overlapping file set, one atomic commit. Follow `AGENTS.md` rules 1–4 & 9–11.

## Per-fix loop (applies to every doc; not repeated in each doc)
1. `python tools/agent_status.py`
2. Grep the log lines under **Evidence** in `build/reports/0.6.3/`; read only 30–60 lines around the code anchors.
3. Write the failing Tier-1 test first, fix with surgical edits, `python tools/run_all_tests.py --fast` then `--quiet`.
4. `python tools/dev_cycle.py --plan <plan> --quiet > build/live_<doc>.txt` (cold, once per batch); quote the `AUTOTEST_CHECK ... PASS` lines.
5. Same commit: move the `docs/BUGS.md` row to `docs/PENDING_2PC.md`, update `docs/FEATURE_STATUS.md` (table + Site Checklist `Fix:` line), `python tools/build_status_site.py`.

## 1. Execution Table (run top to bottom)

| # | Doc | Pri | IDs | Files | Live Plans | Done |
| :-: | :--- | :-: | :--- | :--- | :--- | :-: |
| 1 | [09_career_join_physics_crash.md](09_career_join_physics_crash.md) | P0 | `CAR-02` | `pz2coop.physicssync.lua` | `physics_sync`, `animal_career`, `join_hold` | [~] solo PASS, 2-PC retest pending |
| 2 | [05_interaction_filters_and_doors.md](05_interaction_filters_and_doors.md) | P1 | `AVA-10`, `AVA-11`, `FEAT-02` | `pz2coop.actions.lua` | `avatar_ui`, `players` | [ ] |
| 3 | [01_invite_after_kick.md](01_invite_after_kick.md) | P1 | `UI-04` | `src/ovl_ui/CoopMenu.js`, `pz2coop.bridge.lua` | offline `test_ui_js.mjs`; 2-PC only | [ ] |
| 4 | [02_vehicle_seat_swap_teleport.md](02_vehicle_seat_swap_teleport.md) | P1 | `VEH-13`, `VEH-09`, `VEH-10` | `pz2coop.vehicles.lua` | `vehicle_coop`, `avatar_ui` | [ ] |
| 5 | [08_guest_habitat_undo.md](08_guest_habitat_undo.md) | P1 | `BLD-19` | `pz2coop.buildsync.lua`, `pz2coop.terrainsync.lua` | `mirror_place`, `fences_water`, `build_water` | [x] Live Solo, 2-PC pending |
| 6 | [07_staff_rehire_visibility.md](07_staff_rehire_visibility.md) | P1 | `NPC-04` (`NPC-03` backlog) | `pz2coop.staffsync.lua` | `animal_staff` | [ ] |
| 7 | [03_guest_physics_hits.md](03_guest_physics_hits.md) | P1 | `PHY-02` | `pz2coop.physicssync.lua` (after doc 09) | `physics_sync` | [ ] |
| 8 | [06_seating_and_standup.md](06_seating_and_standup.md) | P2 | `AVA-07`, `AVA-09` | `pz2coop.seats.lua`, `pz2coop.actions.lua` (after doc 05) | `seats`, `players`, `avatar_ui` | [ ] |
| 9 | [v0.6.1 doc 09](../v0.6.1_fixes/09_builder_time_and_weather.md) | P2 | `SIM-05` | `managers.pz2coopmanager.lua`, `pz2coop.bridge.lua` | `session_ledger`, `guest_resync` | [ ] |

Doc number 04 is not used: `SIM-05` reuses the existing v0.6.1 doc.

## 2. Playtest Map

| # | Playtest report | Result | ID / Doc |
| :-: | :--- | :-: | :--- |
| 1 | Steam invite option doesn't come back after kicking friend | Fail | `UI-04` · [01](01_invite_after_kick.md) |
| 2 | Friend swapping seat into Driver teleports car back to outpost (exit is fine) | Fail | `VEH-13` · [02](02_vehicle_seat_swap_teleport.md) |
| 3 | Friend can't hit physics objects in Host session | Fail | `PHY-02` · [03](03_guest_physics_hits.md) |
| 4 | Friend removing water and undoing works | Pass | — |
| 5 | Friend can't change time of day | Fail | `SIM-05` · v0.6.1 doc 09 |
| 6 | Trade UI doesn't kick friend | Pass | `NET-06` |
| 7 | Host moves on-foot player correctly | Pass | `IMP-03` |
| 8 | Friend's car collides with path fence | Pass | `PHY-01` (vehicle part) |
| 9 | Building, duplicating, building during partner terrain: no issues | Pass | `BLD-14`, `BLD-18`, `TER-02` |
| 10 | Restaurant Station counts as a seat | Fail | `AVA-10` · [05](05_interaction_filters_and_doors.md) |
| 11 | Food staff have Open Door interaction | Fail | `AVA-11` · [05](05_interaction_filters_and_doors.md) |
| 12 | Staff firing works; Guest sees fired staff vanish instantly | Pass / Backlog | `NPC-03` |
| 13 | Host rehires staff: Guest can't see them | Fail | `NPC-04` · [07](07_staff_rehire_visibility.md) |
| 14 | Invisible barriers | Pass | `BLD-16` |
| 15 | Guest sitting: other player rubberbands | Fail | `AVA-07` · [06](06_seating_and_standup.md) |
| 16 | Host stand-up plays wrong animation | Fail | `AVA-09` · [06](06_seating_and_standup.md) |
| 17 | Remove placeable doors (keep staff gates, staff building doors, guest gates) | Backlog | `FEAT-02` · [05](05_interaction_filters_and_doors.md) |
| 18 | Host changing time works | Pass | `SIM-01` |
| 19 | Hiring shows for both; both can hire | Pass | `NPC-02` |
| 20 | Host run speed applies to everyone | Pass | `AVA-04` |
| 21 | Staff doors & guest gates work | Pass | — |
| 22 | Water filtration shows and works for both | Pass | — |
| 23 | Guest undo of full habitat: scenery gone, terrain/walls/water stay | Fail | `BLD-19` · [08](08_guest_habitat_undo.md) |
| 24 | Guest places and rotates Research Vehicle Outpost | Pass | `VEH-05` |
| 25 | (issue #9) Guest crash joining Career zoo | Fail | `CAR-02` · [09](09_career_join_physics_crash.md) |
