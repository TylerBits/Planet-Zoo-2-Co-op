# PZ2-Coop — Feature Status & v1.0 Release Estimate (2026-12-12)

Single source of truth for feature verification status (auto-published to `docs/status_site/`). Public claims must match **Live 2-PC** / **Live Solo** states; **Offline Only** items are **NOT verified in game** yet.

## Legend
- **Live 2-PC** — verified between two real Steam PCs
- **Live Solo** — verified in retail `PlanetZoo2.exe` via `tools/test_live_game.py`; needs 2-PC confirmation
- **Offline Only** — coded and passing offline unit/E2E tests, **NOT verified in game** yet
- **Partial / Blocked** — engine limitation or open bug

---

## 1. Connecting and Safety
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Shared-memory Lua ⇄ `version.dll` bridge (`mem_bridge.*`) | Live 2-PC | **100%** | Stable, lock-free SPSC queues, clean detach on quit |
| Main-menu **Join Friends** & zero-Frontier UI patcher | Live 2-PC | **97%** | `NET-02` verified 2-PC; `UI-03` post-crash rebuild & `NET-07`/`NET-08` pending 2-PC |
| Main-menu **update popup** (Nexus) | Live Solo | **90%** | Fetches GitHub `latest.json` live solo; popup layout needs user check |
| Franchise lockout, Guest SaveGuard & Join/Leave HUD toasts | Live 2-PC | **100%** | Verified in 2-PC |
| Release hardening (strip dev IPC/WS/hooks, fixed `rx_*` paths, AppID `3219030`, local crash logging) | Live 2-PC | **99%** | `LOG-03` freeze watchdog (`LuaStall` crash log with all thread stacks after 60 s without a Lua heartbeat) offline selftest only; `LOG-01` & Report Bug UI verified 2-PC; `CRASH-01` VEH/SEH pending 2-PC; `LOG-04` last 10 player/friend actions in crash and freeze logs, game file probes no longer logged (offline selftest only, unreleased); safety audit fixes (unreleased): spaced Windows user folders scrubbed whole from reports (`SAF-01`), freeze log keeps `last_lua_error` and writes diag lines before thread stacks (`SAF-09`/`SAF-10`) — selftest + Live Solo `mirror_place`, real freeze not seen; release zip refuses dev-diag DLLs and any `.ovl` not on the pack allowlist (`SAF-02`/`SAF-06`); report worker keeps a filed report `ok` when GitHub fails and breaks `@` pings in public issues (`SAF-03`/`SAF-04`, offline only, not deployed) |
| Report logs: mod history (`LOG-05`), self-checks (`LOG-06`), state snapshot (`LOG-07`), shared clock (`LOG-08`) | Live Solo | **90%** | Unreleased. History: last 200 created / destroyed / bound / sent / received items, in memory only, printed by crash and freeze logs and when the bug reporter opens (crash file part: offline selftest). `pz2coop.selfcheck.lua` logs `check: FAIL` for run-in-place, gliding, two cars at one outpost, missing animals, a friend's car off its pose; quiet in a healthy zoo (`selfcheck_quiet`), each fault case offline. `clock:` line (hashed room + UTC) needs a room, so 2-PC. No names or Steam IDs. Reader: `tools/triage_report.py N` **2026-12-27, two PCs:** both logs name the same room and time (`PAIR_CHECK same_clock` PASS): `LOG-08` is Live 2-PC. |
| Steam P2P (`ISteamNetworkingSockets` / SDR) & LZ4 compression | Live 2-PC | **95%** | `g_steamMutex` wraps callbacks; monitor rare `steamclient64.dll` AV in 2-PC |
| Clean quit without crash reporter | Live Solo | **95%** | Unloads UI overlay & detaches bridge (`session_ledger` verified) |
| Lobby hosting, room codes (`PZ-xxxxxx`), UI join | Live 2-PC | **98%** | Room-code, Join Friends, and `NET-02` invite verified 2-PC; `NET-07` pending 2-PC |
| Host returns to main menu / host quits cleanly (`NET-01`, `NET-03`, `NET-06`) | Live 2-PC | **96%** | `NET-03` rejoin & `NET-06` Trade Center hub guard verified 2-PC (v0.6.3) |
| Baseline save transfer & load on join (`0x02`) | Live 2-PC / Offline | **85%** | Save fence passes solo (`join_hold`); `save_fail` recovery offline only, needs 2-PC |
| Join step progress, `0x01` mode/version mismatch, Host **Resync Zoo** & Guest **Resync zoo** | Live 2-PC / Solo | **94%** | `UI-02`, Guest resync (`ANI-02`) verified 2-PC |

---

## 2. Menus and Player Permissions
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Overhead camera **Jump to Friend** / **Walk Beside** | Live 2-PC | **100%** | Jump to Friend, Walk-Beside, and Hold `R` (`AVA-06`) verified 2-PC |
| Esc Co-op menu & Join HUD (`src/ovl_ui/CoopMenu.js`) | Live 2-PC | **96%** | `IMP-06` layout & `UI-01` solo-verified, pending 2-PC; `UI-04` re-invite fix (after v0.6.3), kick and ban now tested offline, pending 2-PC; `UI-05` UI polish (readable join error, long-name ellipsis, Close-room/Exit host warnings, toggle switches, emote page dots, HUD pill below compass, reporter fixes (Shift+Enter newline guard, offline only; Ctrl+A/C/X/V through the version.dll clipboard: `cu_report_clip_roundtrip` live, the keys themselves NOT verified in game), Close room pinned bottom-right, Who can join under room code, player rows show Jump/Walk + Manage toggle opening labelled role/Move/Resync/Kick/Ban strip with builder-cap tooltip, room-full hint; controller pass: reporter focus ring + reading-order D-pad, focus returns to the opener after dialogs, Manage strip D-pad order, main-menu pad no longer dead after Exit to Main Menu) screenshot-checked solo, pending 2-PC; main menu without co-op UI after a slow start (report #15: the DLL searched for Lua quickly only in its first 30 s, now 5 min), offline only |
| Streamer mode (hide/show room code) & persistent `coop_prefs.txt` | Live Solo | **94%** | `AVA-04`/`AVA-05` solo-verified (needs 2-PC); `FEAT-01` step height fixed Live Solo (`step_height_climbs_ledge`), needs 2-PC; `UI-05` streamer mode also hides friend avatars and shortens names in the invite list |
| Roles (Builder / Guest), Steam-friend auto-Builder, Kick / Ban / Unban | Live 2-PC | **98%** | Roles, Ban/Unban & `NET-04` verified 2-PC; `maxBuilders` handoff offline only; `UI-06` Tab hub trip hung the loading cover for a Guest: fixed, returns to Explore on the same spot (`pl_hub_trip_guest`, `pl_hub_trip_builder` Live Solo, needs 2-PC) |
| Controller / Steam Deck menu focus support | Live Solo / Offline | **92%** | Gamepad focus works; auto-scroll (`scrollFocusedIntoView`) offline only, needs eye-check |

---

## 3. Building and Undo
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Cursor-jump guard during remote apply (`SetCursorPos` hook) | Live 2-PC | **100%** | Verified in 2-PC |
| Terrain brush strokes (`0x23`) | Live 2-PC | **94%** | Basic sync & `TER-02` build-while-sculpting verified 2-PC (v0.6.3); `PERF-03` coalescing pending 2-PC |
| Paths: draw / extend / move / demolish + ground height/action (`tg`/`ta`) | Live 2-PC / Solo | **94%** | Path sync 2-PC, no crashes; `BLD-08` & `BLD-15` sloped path move solo-verified; pending 2-PC |
| Building groups, floors, walls & blueprints (place / move / scale / delete, 0 cm drift) | Live 2-PC / Solo | **93%** | Core, duplicating, `BLD-14` & `BLD-18` verified 2-PC (v0.6.3); `BLD-05`/`BLD-09`/`BLD-13` solo-verified, pending 2-PC |
| Single scenery pieces (place / delete / rotation, incl. while walking) | Live 2-PC | **94%** | Sign text & `BLD-14` concurrent edits 2-PC; `BLD-13` DLC guard pending 2-PC |
| Water lakes: creation (`0x22`) | Live 2-PC | **96%** | Creation, Guest removal & undo verified 2-PC (v0.6.3); the look of a lake (tropical, swamp) follows, Live Solo (`lake_look`), needs 2-PC |
| Part scale, custom screens, sign text, decorations, shops, water filters | Live 2-PC / Solo | **94%** | Sign text, water filters & `BLD-14` concurrent decorations verified 2-PC (v0.6.3) |
| Water treatment plumbing (junctions, pipes, deletes) | Live Solo | **85%** | Passed `build_water` solo; needs 2-PC |
| Fences & habitat walls (`0x22 k="fence"`, open walls, Null barriers + session habitats) | Live 2-PC / Partial | **90%** | Habitat sync & `BLD-16` Null barriers verified 2-PC (v0.6.3); vehicles collide with path fences 2-PC; on foot, path fences stop the player at the drawn railing, rounded corners included (issue #24, Live Solo `curved_railing_blocks` PASS, needs 2-PC); `PHY-01` on-foot fence collision in 2-PC open; `BLD-20` aviary premade no longer re-sends the zoo's loaded habitats (offline `test_regionsync` step 17; 368-post apply Live Solo `bw_big_open_fence`), Host freeze pending 2-PC |
| Premade game-DB blueprints sent whole (`0x20 k="bp"`) — incl. rotated habitats, aviaries & uniform scaling | Live 2-PC | **97%** | `BLD-10`/`BLD-11` verified 2-PC; `BLD-09` scale & `BLD-13` DLC guard pending 2-PC |
| Recent building speed & fidelity upgrades (`k="pb"` batching, `k="gmove"` transform move, loose-part flexicolours `fc`, pre-commit OBB shift, lazy group snapshots, gated breadcrumb stalls, `tLive` fast scan) | Live 2-PC | **88%** | `PERF-02` (64/20 KB wire, 256-part commit) solo-verified; needs 2-PC **2026-12-27, two PCs:** 500 placed parts reach the friend 0.8 s after the builder (before: 17 s); parts are made side by side, and a batch delete no longer freezes the game. |
| Per-player Undo / Redo (`Ctrl+Z`/`Ctrl+Y`) — groups, loose parts, paths, scenery-set paths, water, fences, terrain, slot pinning & partner-edit conflict blocking | Live 2-PC / Partial | **72%** | Undo works 2-PC (some lag; Guest lake undo OK); `BLD-24` a changed building is swapped in one step instead of deleted and loaded again, offline only, needs 2-PC; `BLD-17` redo of a path no longer clears neighbour pieces it does not restore, Live Solo regression-free (`mp_path_undo`), needs 2-PC; `BLD-19` one Ctrl+Z of a placed habitat premade now removes its scenery, walls, water and restores its ground on both PCs, Live Solo (`mp_rotated_aviary_premade` walls 997->0 both sides, ground 440 cm cut restored to 3/8 cm), needs 2-PC; `BLD-23` its redo put the walls 1.1 m beside their place, now exactly back on both sides, Live Solo (same check, walls 997/997), needs 2-PC; `TER-03` redo terrain fixed Live Solo (redo replays the stroke's own dabs; `mp_terrain_redo` 1/3 cm, was 10 cm), needs 2-PC; `TER-01` shape-stamp Undo / Redo sent to the friend (their game's own undo), Live Solo (`mp_terrain_stamp_undo` 0 cm); height stamps not run live; needs 2-PC; `BLD-21` walls of a premade habitat wider than its guessed footprint no longer count as a separate edit that blocked Ctrl+Z (report #13), offline `test_regionsync` step 18, 2-PC pending; `BLD-22` an undo's loose-part deletes go as one batch even when spread over 25-120 m (was one packet + one editor hand-off per part, ~0.3 s each on the Host), Live Solo regression-free, speed pending 2-PC **2026-12-27, two PCs:** undo and redo by both players of parts, paths, ground (brush and stamp), lakes and one or three ready-made habitats leave both zoos equal (`PAIR_CHECK part_*`, `paths_*`, `dig_*`, `stamp_*`, `lake_*`, `habitats_*`, `three_*`, `both_*` PASS), which covers the 2-PC part of `BLD-17`, `BLD-19`, `BLD-23`, `TER-03`. Time until the friend sees it: 500 parts undo 12.8 to 2.1 s, redo 17.9 to 2.4 s; habitat undo about 14 to 4-5 s, redo over 60 to 2 s. `BLD-24` still needs 2-PC. |
| Live partner build-intent ghost ring & `[Tool]` label (`0x13 k="bintent"`) | Offline Only | **65%** | Coded & unit-tested; NOT verified in game |
| Dynamic physics / enrichment object sync (`IMP-01`) | Live Solo / Partial | **70%** | `physics_sync` solo PASS; `PHY-02` Guest toy hits reach the Host again (the avatar code swallowed the claim), offline two-peer test, needs 2-PC; Guest Career join crash during re-seat (`CAR-02`, fixed solo: no re-seat for 15 s after load or on a body under 10 s old; needs 2-PC retest); `PHY-03` Guest never swaps a toy body while the zoo has habitat animals (reports #16, #17, #19, #22, #23: a swap is the last toy event before each crash; cause removed, never reproduced solo), 2-PC pending; Host parks a toy its friend let go of instead of swapping its body in a zoo with animals, offline test, needs 2-PC |

---

## 4. Money, Time, Weather and Career
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Host cash ledger overwrite (`0x11`) | Live Solo | **95%** | Verified live (`$8` float32 steps at `$100M`); guest compares in integer cents (SYNC-04, `3c2f2c8`); needs 2-PC purchase check |
| Career mode objective & cutscene sync (`pz2coop.careersync.lua`, `CAR-01`) | Live 2-PC / Partial | **85%** | `CAR-01` join verified 2-PC; `CAR-02` Career join crash fixed solo, needs 2-PC retest; monitor `ANI-05` **2026-12-27, two PCs:** a guest joined a Career zoo and stayed (`PAIR_CHECK joined PASS | in the host's zoo after 28.8 s`, 29/29 with `--career`). |
| Pause & game speed sync (both directions, host authoritative) (`SIM-02`) | Live 2-PC | **95%** | Verified 2-PC (both Host and Builder pause/speed work) |
| Park Reputation overlay (`SIM-03`) | Live Solo / Offline | **80%** | Host overlay live; guest side offline only, needs 2-PC |
| Staff uniform colours, per job and per staff member (`NPC-05`) | Live 2-PC / Partial | **70%** | `as_uniform_colour` PASS (job and single staff member); needs 2-PC. Guest clothes cannot be set (no game API) **2026-12-27, two PCs:** colour per job by both players (`PAIR_CHECK staff_uniform_host`, `staff_uniform_guest` PASS); a single staff member is still Live Solo. |
| Apparent Time-of-Day lighting & weather sync (`SIM-01`, `SIM-04`, `SIM-05`) | Live 2-PC | **65%** | Host time change verified 2-PC (v0.6.3); Builder time (`SIM-05`) goes to the host, Live Solo `sl_friend_tod_request` PASS, needs 2-PC; weather and season sync (`SIM-04`) Live Solo `sl_sky` PASS, Host and Builders only (guests never), needs 2-PC; the Host's own season or weather change never reached the Guest (`SIM-06`: the DLL drops those fields from the ledger packet), now a packet of its own (`hostsky`), offline two-peer test, needs 2-PC; guest winter outfits not synced Host setting "Who can change time and weather" (`sky_control`: Builders and Host default / Everyone / Host only), separate from game speed: Offline Only. **2026-12-27, two PCs:** weather, season, time and game speed set by either player match and stay (`PAIR_CHECK sky_*` PASS), so `SIM-04`, `SIM-05` and `SIM-06` are Live 2-PC. |
| Research tier unlocks (`0x30`, `pz2coop.researchsync.lua`) | Offline Only | **70%** | Offline only; needs live & 2-PC verification |
| Park open/closed & guest spawner open toggles (`0x30`, `pz2coop.opensync.lua`) | Live Solo | **80%** | `coop_ui` & `mirror_place` solo PASS; needs 2-PC |
| Education board species/topic sync (`SYNC-02`, `0x30 k=edu`, `pz2coop.educationsync.lua`) | Live Solo | **60%** | `education_career` PASS (species edit sent once, builder packet applied without echo, strict guest edit undone; topic change not covered, test board had none); guest education-score lag not addressed; needs 2-PC |
| Conservation Credits overwrite (`0x11`) | Live Solo (setter) / Offline | **60%** | `money:SetConservationCredits` works in game (`ff_credits_setter` PASS); the guest following the host is offline only. Open: a builder's own credit purchase may not lower the host's total; needs 2-PC |
| Ticket prices & opening hours (`0x30 k=parkset`, `pz2coop.parksync.lua`) | Live Solo | **75%** | `fake_friend` PASS (host change sent, builder change applied without echo, viewer refused); needs 2-PC |
| Shop item prices (`0x30 k=shopprice`, `pz2coop.parksync.lua`) | Live Solo | **75%** | `fake_friend` PASS (host change sent, builder change applied without echo); needs 2-PC |

---

## 5. Animals, Staff and Visitors
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Staff & habitat animal live movement mirror (`0x30`/`0x31`, `pz2coop.mobsync.lua`) | Live 2-PC + Offline upgrades | **85%** | Movement verified 2-PC; distance-tiering & shutdown fix offline only; `ANI-07` crated animals no longer dragged along, parented animal visuals no longer thrown off: cold Career solo PASS (`ms_crated_animal`, `ms_animal_follow`); birds work for the Guest in a 2-PC session (v0.6.5, report #15) **2026-12-27, two PCs:** `CRS-05` fixed: guests crashed in `SetEnumVariable` while mirroring staff (2 of 2 runs in a Career zoo within 75 s; after the fix 25 hires and dismissals without a crash). |
| Park visitor crowd mirror (`0x30`/`0x31`, `pz2coop.visitorsync.lua`, 120 m / 200 peeps) | Live 2-PC + Offline upgrades | **85%** | Verified 2-PC; `visitor_sync_career` solo PASS (10.5 us/peep); time-slice upgrades offline only |
| Exhibit & habitat animal add / remove / contraceptives (`ANI-01`, `ANI-02`, `ANI-06`) | Live Solo / Partial | **70%** | `ANI-02` resync verified 2-PC; open bug: aquarium/DLC fish (`ANI-06`; fish and shoal adds pass Live Solo, DLC species untested) |
| Staff hire / fire sync (`NPC-01`, `NPC-02`, `pz2coop.staffsync.lua`) | Live 2-PC / Partial | **88%** | Hire by both players (`NPC-02`), positions & Host firing verified 2-PC (v0.6.3); Host rehire re-sends the staff member (`NPC-04`, Live Solo `as_staff_rehire_send` PASS, needs 2-PC); backlog: fired staff vanish instantly on Guest (`NPC-03`); relocate/patrol not synced **2026-12-27, two PCs:** hire, fire and rehire by both players (`PAIR_CHECK staff_host_rehire`, `staff_guest_rehire` PASS), so `NPC-04` is Live 2-PC. |

---

## 6. Characters, Emotes and Vehicles
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Radial Emote Wheel (`B` / `0x12 k="action"`) | Live 2-PC | **100%** | Verified on both screens (Social & Reactions active; Props hidden) |
| Third-person explore on foot, animated avatars & overhead name tags (`AVA-03`, `AVA-08`, `AVA-04`, `AVA-05`, `FEAT-01`, `FEAT-03`) | Live 2-PC / Partial | **92%** | Explore/clothing/`AVA-06`, run speed (`AVA-04`) & name tags (`AVA-03`/`AVA-08`) verified 2-PC; step height `FEAT-01` fixed Live Solo (ledges 0.45-0.85 m climb at 1.00 m, blocked at 0.32 m), not yet tested 2-PC; jump on Space `FEAT-03` Live Solo (0.78 m high, lands on a 0.65 m ledge, 0.92 m ledge and habitat wall block; crash and landing rubberband with the new jump clips fixed Live Solo on the TM body 2026-12-21; instant takeoff, faster fall), the key press itself and 2-PC not yet tested; `AVA-15` a trapped walker is put back on their own track, `AVA-16`/`AVA-17` default and stair fences block, a default jump does not clear a full fence (`AVA-18`; low borders offline only), `UI-07` own body kept through Tab: Live Solo |
| World interactions (photo boards, doors/gates) | Live 2-PC / Partial | **80%** | Staff doors & guest gates verified 2-PC (v0.6.3); `AVA-11` food-stall / shop / Restaurant Station staff doors locked (no prompt) and `FEAT-02` placeable scenery doors & shutters switched off (`c_bSceneryDoorsEnabled`): offline only, NOT verified in game; `avatar_ui` regression Live Solo |
| 4-seat Research Vehicles (`0x12`/`0x13`, `pz2coop.vehicles.lua`) | Live 2-PC / Partial | **85%** | `VEH-08`/`VEH-06`/`VEH-03` & Guest outpost place/rotate (`VEH-05`) 2-PC; `VEH-13` a path touching the station no longer changes the key both PCs know it by (seat swap sent the car home), offline only, needs 2-PC; `VEH-14` host setting "Guests can drive" (default off), offline only, needs 2-PC; `VEH-15` passengers no longer see driving keys, Live Solo (`veh_passenger_prompts`); open bugs: `VEH-10`/`VEH-11`/`VEH-01`/`VEH-04`; `CRS-03`/`CRS-04` cars are emptied before their outpost is moved or deleted, Live Solo (`outpost_move`), needs 2-PC; `VEH-11` a friend's car is drawn where it is now, offline only, needs 2-PC |
| World seating (benches, picnic/restaurant tables, animal talk bleachers, chairs + NPC/player occupancy — `pz2coop.seats.lua`) | Live 2-PC / Partial | **75%** | NPC blocking & chair sit 2-PC; `AVA-07` a friend sitting down glides from where they stand into the seat (was put there at once), offline only, needs 2-PC; own stand-up still open; open bugs: `AVA-09` Host stand-up wrong clip; `AVA-10` Restaurant Station no longer a seat (matcher narrowed to `restauranttable`): offline only, NOT verified in game; `seats` plan all 44 seats + live sit Live Solo green (stool `bOmniDir` slot flag fixed) |
| Held props, shop/vending pickups & trash-bin tossing | Deferred / Disabled | **40%** | Disabled in active build (`c_bPropsEnabled = false`); revisit post-1.0 |
| Host dragging walking Guests (`IMP-03`) | Live 2-PC | **95%** | Verified 2-PC (v0.6.3) |
| Native CPU `IKHeadLook` / `IKFootPlant` | Planned | **0%** | Post-1.0 stretch goal |

---

## 7. More Players and Keeping Zoos Matched
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Multi-slot player table (`pz2coop.presence.lua` / `pz2coop.vehicles.lua`) | Live Solo | **80%** | Tested with synthetic players solo; release cap stays 2 players |
| Conflict detection & host repair (`pz2coop.conflictsync.lua`) | Offline Only | **76%** | `BLD-05` `gmove` & `rp=1` repair fixes offline only; needs 2-PC |
| Periodic zoo drift checker (`pz2coop.driftsync.lua`) & runtime perf (`PERF-01`) | Live Solo / Offline | **85%** | `PERF-01` solo-verified (`0.4 us/frame`, `spatialVol=0`); needs 2-PC 10-min check (2-PC play laggy at times, cause unknown: mod or device) |
| Raising lobby cap to 3–4 players (post-1.0 roadmap) | Deferred / Post-1.0 | **45%** | `--players 4` flag exists; `make_installer.py` locks v1.0 to 2 players |

---

## Site Checklist
The public site is built from this list, one feature per line. Write it for someone who has never seen the code.
`[2]` works between two PCs, `[1]` tried in game on one PC, `[0]` built but not tried in game, `[-]` not built or switched off. Add `s` (like `[1s]`) when only your own PC is involved, so there is no two-PC box. Add `b` (like `[-b]`) for backlog: left out of all totals until after the open release.
Indented lines are problems or extra jobs still open. Ticks made on the site are saved in `status_site/checks.js` and win over this list.

### Connecting and Safety
- [2] Mod talks to the game
- [2] Internet connection between players through Steam
  - Watch for a rare crash inside Steam during two-player games
- [2] Hosting a game
- [2] Joining with a room code
- [2] Joining from the friend list on the main menu
- [2] Inviting a friend
- [1] Host who quits disappears from the friend list quickly
- [1s] Main menu repairs itself after a crash
- [1s] Game restarts on the first try after a crash
- [1s] Popup telling you a new version is out
  - Check that the popup looks right
- [2s] Franchise mode switches the mod off
- [2] Guests cannot overwrite saves
- [2] Join and leave messages
- [2s] Reporting a bug from inside the game
- [1s] Saving a crash report when the game crashes
- [1s] Bug reports say what the mod did just before the problem
- [1s] The mod notices and logs some faults by itself
- [0] Matching both players' logs by time
- [1s] Closing the game without a crash message
- [2] Rejoining after the host goes to the main menu
- [2] Host opening the market, research or map does not kick friends out
- [2] Sending the host's zoo to a friend who joins
- [0] Recovering when the host's save fails during a join
- [2] Join progress bar
- [0] Faster zoo download when the connection has room
- [0] Getting back into the zoo by itself after a dropped connection
- [0] Warning on screen when the connection is poor
- [1] Warning when mod versions or game modes do not match
- [2] Host re-sending the zoo
- [2] Guest asking for the zoo again

### Menus and Player Permissions
- [2] Jumping to your friend's camera
- [2] Walking beside your friend
  - Fix: your friend sometimes cannot see you for up to 40 seconds (cause not known yet)
- [2] Co-op menu on the Esc key
  - Check that the co-op menu also appears when the game starts slowly (fix is in)
- [1s] New co-op menu layout
- [0] Invite button coming back after a friend leaves
  - Fix: the invite button does not come back after you kick a friend
- [1s] Hiding the room code
- [1s] Remembering your settings
- [2] Builder and guest permissions
- [1s] Coming back from the Tab screen to where you were exploring
  - Fix: your own character is invisible for a moment after you come back
- [2] Steam friends become builders automatically
- [2] Kicking a player
- [2] Banning and unbanning a player
- [0] Limiting the number of builders
- [1s] Using the menus with a controller or Steam Deck
- [1s] Long menus scrolling to the selected button

### Building and Undo
- [2] Mouse cursor stays put while your friend's changes appear
- [2] Shaping the ground
- [2] Sculpting while your friend builds does not crash
- [1] Both players sculpting at once without heavy lag
- [2] Drawing and extending paths
- [2] Removing paths
- [1] Moving sloped and raised paths
- [2] Placing buildings, floors and walls
- [1] Moving buildings
- [1] Resizing buildings and blueprints
- [2] Moving a copied selection does not crash
- [2] Placing and deleting single decorations
- [2] Both players decorating at once
- [1] Friend without a DLC does not crash
- [2] Sign text
- [1] Resizing pieces
- [1] Custom screens
- [1] Shops
- [2] Water filters
- [1] Water treatment pipes
- [2] Creating lakes
- [2] Removing lakes
- [1] Changing a lake to tropical or swamp water shows for your friend
- [2] Fences and habitat walls
- [1s] Path fences and stair fences stop you on foot
- [1s] Getting out again when you walk into a hole or between rocks
- [2] Invisible barriers
- [2] Ready-made game blueprints, habitats and aviaries
  - Check on two PCs that the host no longer freezes when the friend places a large aviary (fix is in)
- [2] Faster building with large pieces of work
- [2] Undo
- [2] Redo of a ready-made habitat
- [2] Redo for paths
- [2] Redo for ground shaping
- [2] Undo for ground stamps
- [0] Seeing where your friend is about to build
- [1] Toys and other moving objects in habitats
  - Check on two PCs that your friend can knock toys around in your zoo (fix is in)
  - Check on two PCs that your friend's game no longer crashes while animals use their toys (fix is in, cause not certain)

### Money, Time, Weather and Career
- [2] Money matches the host's money
- [2] Conservation Credits match
  - Check on two PCs that animals a friend buys with credits also lower the host's credits
- [2] Ticket prices and opening hours match
- [1] Shop item prices match
  - The game gives mods no way to set this number yet
- [2] Joining a Career mode zoo
- [1] Career mode goals and cutscenes
- [2] Pause
- [2] Game speed
- [0] Park reputation display for friends
- [2] Time of day lighting
- [2] Staff uniform colours
  - The colour of one single staff member still needs a check on two PCs. Visitor clothes cannot be matched
- [2] Weather and seasons
  - The host and builders can change them; guests can't unless the host allows it in Settings (that part not yet tried between two PCs)
- [0] Research unlocks
- [2] Opening and closing the park
- [1] Education boards: species changes show on both PCs
  - Topic changes and the guest education score (can lag until teleport) are not tested yet
- [1] Opening and closing entrances

### Animals, Staff and Visitors
- [2] Staff walking around
- [2] Habitat animals walking around
- [2] Park visitor crowds
- [1] Adding and removing animals
  - Fix: aquarium and DLC fish do not show up for your friend
- [1] Animal birth control
- [2] Hiring staff
- [2] Firing staff
- [2] A newly hired person appears only once
- [-b] Fired staff fade out for your friend instead of vanishing
- [-] Moving staff
- [-] Staff patrol routes

### Characters, Emotes and Vehicles
- [2] Emote wheel on the B key
- [2] Walking around your zoo as a character
  - Check on two PCs that a joining friend no longer appears on top of the entrance bus (fix is in)
- [2] Character clothing
- [2] Name tags above players
- [2] Run speed shared with your friend
- [1s] Step height setting
  - Check on two PCs that both players step onto knee-high ledges when the Host raises Step Height
- [1] Jump with Space while walking, with a Jump Gravity setting for the Host
  - Fix: a jump does not get you over small ledges and low borders
  - Check on two PCs that your friend sees you jump and that both use the Host's gravity
- [1] Using photo boards
- [2] Using doors and gates
  - Check on two PCs that food stall staff no longer show an Open Door button (fix is in)
- [-b] Opening placeable doors (switched off)
- [2] Riding the four-seat safari vehicles
  - Check on two PCs that the car stays when the host gets out (likely the same fix)
  - Fix: a passenger getting out of a friend's car can glitch
  - Check on two PCs that switching to the driver seat keeps the car where it is (fix is in)
- [1] Host setting that lets guests drive
  - Check on two PCs that a guest can drive only while the setting is on
- [2] Placing a new vehicle station
  - Fix: placing a new vehicle station duplicates cars
- [1] Vehicle speed matches for both players
  - Fix: cars drive at slightly different speeds
- [1] Vehicle engine sound
  - Fix: engine sound does not follow a friend's car
- [2] Sitting on chairs
  - Fix: you snap back and forth when standing up
  - Fix: the host plays the wrong animation when standing up
  - Check that the Restaurant Station no longer counts as a seat (fix is in)
- [1] Sitting on benches
  - Fix: you snap back and forth on benches
  - Check on two PCs that a friend sitting down moves smoothly on your screen (fix is in)
- [-b] Holding food and drinks
- [-b] Throwing trash in bins
- [2] Host picking up and moving a friend who is on foot
- [-b] Characters turning their heads and placing feet naturally

### More Players and Keeping Zoos Matched
- [1] Keeping track of more than two players
- [0] Noticing and fixing clashes when both players edit
- [1] Regular check that both zoos still match
  - Run a 10 minute check on two PCs
  - Find out why two-player games sometimes lag
- [-b] Games with 3 or 4 players

---

## Estimate Until Public Release (v1.0.0, 2-Player)

- **Code completeness (v1.0 scope):** ~90–95%
- **Release verification completeness:** ~70–75%

### Remaining Milestones
1. **Fix the known problems:** vehicles, sitting on benches, aquarium fish, time of day and weather.
2. **Test everything on two PCs:** confirm what has only been tried on one PC, then build the final download.
3. **Publish on Nexus Mods:** screenshots, virus scan and upload.
4. **After version 1.0:** 3 to 4 players, holding food and drinks and more natural character movement.

**Bottom line:** The main features work. What is left is fixing the problems listed above, one round of testing on two PCs, and the Nexus page pictures.
