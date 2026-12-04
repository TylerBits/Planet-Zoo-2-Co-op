# 0.5.1 bug packages

Source: 0.5.1 playtest (host in EU, 350+ ping). One package = one atomic commit.
**CLAUDE** = interactive (API discovery, UX choices, 2-PC feedback). **GOAL** = run as `/goal <condition>` (condition is in the file).

Every package: AGENTS.md rules 2-4, 10, 11. Reproduce with a live autotest that FAILs first, quote `AUTOTEST_CHECK ... PASS`, never weaken a check. 2-PC-only items are reported as "NOT verified solo".

| Order | File | Who | Covers |
|---|---|---|---|
| 1 | [G1_build_sync_audit.md](G1_build_sync_audit.md) | GOAL | build sync, build flicker/vanish, path flicker + lag |
| 2 | [G2_terrain_undo_outline.md](G2_terrain_undo_outline.md) | GOAL | terrain undo, blue outline |
| 3 | [G5_guest_resync_button.md](G5_guest_resync_button.md) | GOAL | guest Resync button |
| 4 | [C2_disconnect_teardown.md](C2_disconnect_teardown.md) | CLAUDE | host-lost popup stuck, leave/kick not removing from world or loading screen |
| 5 | [C1_steam_invite.md](C1_steam_invite.md) | CLAUDE | invite shows no UI, invite in world does nothing |
| 6 | [C3_career_join_quit.md](C3_career_join_quit.md) | CLAUDE | Career join stuck, Career quit after hosting |
| 7 | [G3_vehicle_collisions.md](G3_vehicle_collisions.md) | GOAL | world border collision, no NPC collision |
| 8 | [G4_physics_objects.md](G4_physics_objects.md) | GOAL | physics collision on peer, duplicates |
| 9 | [C5_vehicle_camera_audio_sync.md](C5_vehicle_camera_audio_sync.md) | CLAUDE | camera, engine sound, placement sync, speed multiplier |
| 10 | [C4_guest_role_and_drag.md](C4_guest_role_and_drag.md) | CLAUDE | guest lock to Explore, relocate, host drag |
| 11 | [C6_weather_seasons.md](C6_weather_seasons.md) | CLAUDE | weather, seasons, winter guest NPCs |
| 12 | [G6_banned_list.md](G6_banned_list.md) | GOAL | compact banned list |

## Do not regress
Room-code join, Steam-friend Builder role, kick/teleport, jump-to-friend, terrain sync, "loading in" status, NPC/animal sync, Career objectives guest->host, Career cutscenes.
