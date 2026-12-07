# PZ2-Coop — Feature Status & v1.0 Release Estimate (2026-12-07)

Snapshot of every feature's verification state and estimated completion percentage, synthesized from [HANDOFF.md](HANDOFF.md), [ARCHITECTURE.md](ARCHITECTURE.md), [BUGS.md](BUGS.md), [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md), and current local work.

> **Note:** Public feature claims on Nexus/Discord must still follow [HANDOFF.md](HANDOFF.md) ("Current state"). Items marked **Offline Only** have passed offline unit/E2E tests only and are **NOT verified in game** yet.

## Legend
- **Live 2-PC** — verified between two real Steam PCs
- **Live Solo** — verified in retail `PlanetZoo2.exe` via `tools/test_live_game.py`; needs 2-PC confirmation
- **Offline Only** — coded and passing offline unit/E2E tests, **NOT verified in game** yet
- **Partial / Blocked** — engine limitation or open bug

---

## 1. Core Networking, Bridge & Safety
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Shared-memory Lua ⇄ `version.dll` bridge (`mem_bridge.*`) | Live 2-PC | **100%** | Stable, lock-free SPSC queues, clean detach on quit |
| Main-menu **Join Friends** & zero-Frontier UI patcher | Live 2-PC | **100%** | Built on player's PC from `PZ2CoopUI.template` + anchor patches |
| Main-menu **update popup** (Nexus) | Live Solo | **90%** | `version.dll` fetches `latest.json` from the public GitHub repo (Nexus page hidden, API needs a key); `coop_ui` live solo proves the round trip; popup layout + "Open Nexus Mods" need a user check once a newer manifest is pushed |
| Franchise lockout, Guest SaveGuard & Join/Leave HUD toasts | Live 2-PC | **100%** | Verified in 2-PC |
| Release hardening (strip dev IPC/WS/hooks, fixed `rx_*` paths, AppID `3219030`) | Verified | **100%** | All 9 security/code boxes checked in [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md) |
| Steam P2P (`ISteamNetworkingSockets` / SDR) & LZ4 compression | Live 2-PC | **95%** | `g_steamMutex` wraps `SteamAPI_RunCallbacks`; monitor rare Steam client crash (`steamclient64.dll` AV) during 2-PC sessions |
| Clean quit without crash reporter | Live Solo | **95%** | Unloads UI overlay & detaches bridge (`session_ledger` verified) |
| Lobby hosting, room codes (`PZ-xxxxxx`), UI join | Live 2-PC | **95%** | Room-code & Join Friends work in Beta 0.5 2-PC; **`BUG-03`** fix coded (Steam Rich Presence `"connect"` + join callbacks, offline only — needs 2-PC Steam invite check) |
| Host returns to main menu / host quits cleanly (`NET-01`) | Live 2-PC | **95%** | Verified in Beta 0.5 2-PC; **`IMP-05`** Start Screen disconnect reason banner & distinct close reasons coded (offline only — needs live & 2-PC check); **`P0-3`** disconnect/banned modal OK & close fixed (command parser dropped `_` names: softlock; `test_menujoin.py` + `coop_ui` live; 2-PC banned check pending) |
| Baseline save transfer & load on join (`0x02`) | Live 2-PC / Offline | **85%** | Career/save transfers (1.9–8.5 MB) worked previously; **`BUG-01`** hardening coded (`save_fail`, clean abort on reliable send failure, missing-save error recovery) & multi-joiner save fence (`B1`–`B3`); the save fence and join hold pass live solo (`join_hold`: `jh_fence`, `jh_no_duplicate`, `jh_load_from_menu_guard`); `save_fail` recovery offline only — needs 2-PC Sandbox join check |
| Join step progress, `0x01` mode/version mismatch, Host **Resync Zoo** & Guest **Resync zoo** | Live Solo / Offline | **85%** | **`BUG-04`** Host join progress (`send_progress`, `guest_loading`) & **`IMP-05`** join timeout pass live solo (`join_hold`: `jh_host_join_stages`, `jh_waitzoo_timeout`); Cancel / disconnect banner offline only; **`G5`** guest Resync button asks the host for the join-time snapshot (save + vehicle speed multiplier + ledger), host throttles 1 per 5 s per guest (`guest_resync` live solo verified); P2-1: the guest button is **Resync zoo** (starts at once) and a HUD popup shows live download % outside the menu (offline `test_ui_js` only, layout NOT checked in game); `gr_drift` now drifts a host-missing guest edit that only the snapshot clears (`gr_host_missing_cleared`), vehicle speed self-heals in 1 s (`gr_vspd_autoheal`), and the `base` packet carries the host's name-tag and walk-speed flags from the first frame (`gr_base_flags`, live solo); mismatch & Resync need 2-PC check |

---

## 2. Menus, Permissions & UI
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Overhead camera **Jump to Friend** / **Walk Beside** | Live 2-PC | **100%** | Verified in Beta 0.5 2-PC (Jump to Friend, Walk-Beside & Teleport work); #5: hold **R** 0.7 s in Explore returns to the nearest path deck within 128 m (8/32/128 m path search, nav-mesh checked, off the railing, skipping spots blocked by solid bodies or deep water) or the park entrance, landing in the path middle (width probed, capped 3.5 m in from the edge, edge samples kept 1 m off path corners) and preferring an open spot (no body within 1.2 m, no `Flag_Building` roof above) over a nearer walled/roofed one when at most 16 m farther; a tap does nothing (`avatar_ui` `explore_hold_r_to_path`, `explore_tap_r_ignored`, `explore_hold_r_clear`, `explore_hold_r_centered`, `explore_hold_r_open`, live solo); the native on-foot controls bar lists **R (hold) Nearest Path** on mouse & keyboard (`explore_hold_r_prompt`, live solo; label look pending eye-check) |
| Esc Co-op menu & Join HUD (`src/ovl_ui/CoopMenu.js`) | Live 2-PC | **95%** | Working in Beta 0.5 2-PC; **`IMP-06`** polish coded (tabbed header, native `InnerPanel` settings, mod version in subheader, trimmed copy & role badges; headless JS tested, needs in-game layout check) |
| Streamer mode (hide/show room code) & persistent `coop_prefs.txt` | Live Solo | **90%** | Passed solo (`coop_ui`); P2-3: guests/builders see only their own client settings (host speeds and room rules hidden; crowd limit and animal/staff sync stay visible to everyone under **This PC: Performance**, since they only limit what that PC mirrors; `test_ui_js`), host walk speed syncs to everyone like vehicle speed (`avatar_ui` `walk_speed_from_host` PASS); needs 2-PC check |
| Roles (Builder / Guest), Steam-friend auto-Builder, Kick / Ban / Unban | Live 2-PC + Solo | **92%** | Beta 0.5 2-PC verified roles, auto-Builder, Guest→Builder switch & Kick; **`IMP-02`** strict Guest locks (entrance spawn, no free-cam/build) & Guest→Builder unlock pass live solo (`players`: `pl_guest_strict_lock`, `pl_guest_entrance_spawn`, `pl_guest_unlock_builder`); `maxBuilders` handoff offline only; **`G6`** compact banned list (name + Unban, collapsed by default) coded & UI-tested offline — layout pending visual check in-game; Ban/Unban needs 2-PC check |
| Controller / Steam Deck menu focus support | Live Solo / Offline | **85%** | Physical gamepad: all buttons & focus work (user-confirmed); right-stick menu scrolling coded (offline only, not verified in game) |

---

## 3. Building, World Editing & Undo/Redo
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Cursor-jump guard during remote apply (`SetCursorPos` hook) | Live 2-PC | **100%** | Verified in 2-PC |
| Terrain brush strokes (`0x23`) | Live 2-PC | **100%** | Verified in 2-PC; G2 (0.5.1): remote terrain commits turn the grid preview off and clear it, so no blue outline stays on the other peer (`mp_terrain_outline`, solo) |
| Paths: draw / extend / demolish + ground height/action (`tg`/`ta`) | Live 2-PC | **95%** | Verified in Beta 0.5 2-PC (paths sync accurately); G1 (0.5.1): path, scenery, shop, aquarium group, terrain pit, lake and closed habitat all still stand 10 s later at 350 ms simulated lag, path re-places 0.07/s (`mirror_place` / `build_water` cold, solo); ground-height match (`tg`/`ta`) & demolish/undo edge cases need 2-PC confirmation |
| Building groups, floors, walls & blueprints (place / move / delete, 0 cm drift) | Live 2-PC | **90%** | Core works in 2-PC; P0 roof-delete fix (vanilla group teardown, refund vPos fixed; delete takes only a group of the sender's size + member count, no duplicate house) passed solo `mp_aquarium_delete_exact`, needs 2-PC re-check; a group placed turned 37 deg keeps its rotation on the friend's side (`mp_rotated_blueprint`: 688 parts, worst miss 1.0 cm), live solo 2026-12-05; delete/move edge cases & `BLD-05` need 2-PC re-check |
| Single scenery pieces (place / delete / rotation, incl. while walking) | Live 2-PC / Solo | **90%** | Works in 2-PC; walking replay & `BLD-05` (holding a part while friend builds) passed solo, need 2-PC confirmation. P0: a remote part the scenery database does not know (e.g. the scenario editor's `Guest_Spawner`) is skipped with a diag warning instead of crashing the game (`mirror_place` `mp_invalid_part` PASS) |
| Water lakes: creation (`0x22`) | Live 2-PC | **90%** | Creation verified 2-PC; removal edge cases need 2-PC |
| Part scale, custom screens, sign text, decorations, shops, water filters | Live Solo | **85%** | Passed `build_water` solo; needs 2-PC check |
| Water treatment plumbing (junctions, pipes, deletes) | Live Solo | **85%** | Passed `build_water` solo; needs 2-PC |
| Fences & habitat walls (`0x22 k="fence"`, open walls + session habitats) | Live Solo | **75%** | Passes `fences_water` solo; **P1-B** a staff gate (`aquariumentrance`) on an aquarium sent as walls + gates now lands on the friend's glass face (aimed at the face from outside like the tool's cursor; before: placed from above, refused `bGateAboveWater`) and reaches the friend on the whole-habitat route too (`mp_staff_gate_aquarium_pieces`, `mp_staff_gate_aquarium`), live solo 2026-12-05; open bug `PHY-01` & 2-PC confirmation pending |
| Premade game-DB blueprints sent whole (`0x20 k="bp"`) | Live Solo | **80%** | Fixes aviary duplication/net bugs; **P1-B** a premade placed turned 37 deg lands exactly on the friend's side (`mp_rotated_premade`: 711 parts, worst miss 0.0 cm), live solo 2026-12-05; the play-test misalignment (P1-B bug 2) is not reproduced on flat ground and needs the blueprint name + ground from the next 2-PC test |
| Recent building speed & fidelity upgrades (`k="pb"` batching, `k="gmove"` transform move, loose-part flexicolours `fc`, pre-commit OBB shift, lazy group snapshots, gated breadcrumb stalls, `tLive` fast scan) | Live Solo (partial) | **80%** | Passing unit + 4-peer E2E offline; live solo 2026-12-06: five parts in one multi-part `RequestUndoOperation` travel as one `pb` packet and all land (`build_water` `bw_part_batch`), a recoloured part's flexicolours match exactly on the mirror (`bw_flexi_edit`), a moved 688-part group travels as one `gmove` and the copy is moved, not re-created, within 1 cm (`mirror_place` `mp_group_move`), the partner deleting 4 parts plus 3 close pairs in one go applies as one remote delete batch in about 1 s (`bw_delete_batch`; fixed 2026-12-06: deletes carrying one place took the same part twice, and that destroy never finished its preview, stalling the editor 30 s); `gmove` drift adjust, OBB shift, lazy snapshots & `tLive` scan still offline only; needs 2-PC |
| Per-player Undo / Redo (`Ctrl+Z`/`Ctrl+Y`) — groups, loose parts, paths, water, fences, terrain, slot pinning & partner-edit conflict blocking | Mixed (Live Solo + Offline) | **65%** | Core & paths passed solo; G2 (0.5.1): terrain brush undo refills the edit on host and mirror to 1-3 cm (`mp_terrain_undo`, solo; 2-PC guest undo NOT verified); own lake Ctrl+Z then Ctrl+Y removes and restores it on host and mirror with no echo (`build_water` `bw_water_undo`, live solo 2026-12-06); a staff gate added to a partner-built ring (it becomes an aquarium and fills) Ctrl+Z then Ctrl+Y removes and restores gate and water on both sides with no echo (`mirror_place` `mp_fence_undo`, live solo 2026-12-06; fixed: partner fences are the before-state, the aquarium fill is part of the gate's undo step, fence applies mute their own wall changes from the start, partner-formed habitats no longer join the player's next fence send); **open bug (live solo FAIL 2026-12-06, deferred past 2-PC):** a terrain shape stamp cannot be undone once the partner applied anything ("the partner built since") and its undo never reaches the friend; slot pinning & partner conflict blocking offline only |
| Live partner build-intent ghost ring & `[Tool]` label (`0x13 k="bintent"`) | Offline Only | **65%** | Coded & unit-tested; **NOT verified in game / 2-PC** |
| Dynamic physics / enrichment object sync (`IMP-01`) | Live Solo | **82%** | `physics_sync` PASS solo (spawn, roster, interp, lease); **G4**: after a host hit the guest re-seats its own body at the settled synced pose (no ghost duplicate, handle identity); players kick toys like vanilla (walker's `FirstPersonCollider` claims the lease, host re-seats its body where the lease owner left it) (`ps_hit`, `ps_hit_one_instance`, `ps_guest_kicks_toy`); **P0 fix 2026-12-05**: guests use their real bridge slot (slot 2 verified solo: claims, streams `phys_pose`, host accepts), host poses never overwrite a kicked toy while the claim is pending/held (no launch), re-seat waits until the walker's collider is off the old body, a still-creeping toy (<10 cm moves) no longer blocks the guest re-seat (the plan's old ~25% flake), `[PhysicsSync]` claim/lease/re-seat lines now reach `diag.log`; **2026-12-05 (offline only, NOT verified in game)**: a re-seat waiting on a parked walker drops the new body after 3 s (no permanent double body), a claim that lapses unanswered glides back to the host pose over 0.35 s instead of snapping; real 2-PC needs checking |

---

## 4. Economy, Simulation, Research & Career
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Host cash ledger overwrite (`0x11`) | Live Solo | **95%** | Verified live (`$8` float32 steps at `$100M`); needs 2-PC check on purchases |
| Career mode objective & cutscene sync (`pz2coop.careersync.lua`) | Live 2-PC (prior) | **85%** | Worked in v0.4 2-PC; regression check needed (`ANI-05` Career shelters) |
| Pause & game speed sync (both directions, host authoritative) (`SIM-02`) | Live Solo / Offline | **80%** | Host side live; guest side offline-only, needs 2-PC |
| Park Reputation overlay (`SIM-03`) | Live Solo / Offline | **80%** | Host overlay live; guest side offline-only, needs 2-PC |
| Apparent Time-of-Day lighting sync (`SIM-01`) | Live Solo | **75%** | Lighting synced live; **no sim-clock setter**, so guest HUD clock can still differ |
| Research tier unlocks (`0x30`, `pz2coop.researchsync.lua`) | Offline Only | **70%** | Needs live & 2-PC verification |
| Park open/closed & guest spawner open toggles (`0x30`, `pz2coop.opensync.lua`) | Live Solo | **80%** | Host & Builders toggle, Guests read-only (own toggle undone); sent on change only, spawner found by position; the join save already keeps both states (live probe); `coop_ui` `cu_park_open_*` + `mirror_place` `mp_spawner_toggle` PASS solo; needs 2-PC |
| Conservation Credits overwrite | Blocked / Planned | **0%** | No engine setter exists (`tWorldAPIs.money` only has `ModifyCash`) |

---

## 5. Animals, Staff & Visitors
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Staff & habitat animal live movement mirror (`0x30`/`0x31`, `pz2coop.mobsync.lua`) | Live 2-PC + Offline upgrades | **85%** | Beta 0.5 2-PC verified: all NPCs & animal positions sync accurately; recent distance-tiered `0x31`, compact staff rows & wake-cap upgrades are **offline only**; `mob_sync` live solo 8/8 PASS (2026-12-05); park-shutdown `tEnvironment` nil error on leave fixed (offline test; shutdown path itself only seen in 2-PC) |
| Park visitor crowd mirror (`0x30`/`0x31`, `pz2coop.visitorsync.lua`, 120 m / 200 peeps) | Live 2-PC + Offline upgrades | **85%** | Beta 0.5 2-PC verified: NPCs sync accurately; recent time-sliced scans, close-range priority & shop-entry hot-swap upgrades are **offline only**. P1-C: a friend's guest spawner arrives as an open spawn point (`mirror_place` `mp_guest_spawner` PASS). Known limits (Rule 7): vanilla Lua has no visitor-spawn call, so the guest shows only visitors its own sim spawned (stand-ins by age+gender); per-guest clothing/avatar is native-only (only the climate-wide `guests:SetOutfit`), so stand-ins wear their own outfits. `visitor_sync` needs a test zoo with visitors (`PZ2Coop_TestZoo.bin` has 0) |
| Exhibit & habitat animal add / remove / contraceptives (`ANI-01`/`ANI-02`) | Live Solo / Offline | **75%** | Career habitat/aquarium add live solo; crate-loop fix (`ANI-02`) offline-only; needs 2-PC |
| Staff hire / fire sync (`NPC-01`, `pz2coop.staffsync.lua`) | Live Solo | **85%** | **`BUG-02`** hardened & verified live solo (`animal_staff` PASS: `as_staff_hire_hardening`, hire & fire); needs 2-PC confirmation; relocating staff & patrol zones not synced |

---

## 6. Social, Avatars, Interactions & Vehicles
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Radial Emote Wheel (`B` / `0x12 k="action"`) | Live 2-PC | **100%** | Verified on both screens (Social & Reactions pages active; Props page hidden while held props are disabled) |
| Third-person explore on foot, animated avatars & overhead name tags (`AVA-03`) | Live 2-PC / Solo | **94%** | Explore/Guest mode & avatars work 2-PC; **`BUG-06`** name-tag flicker & hover-exit tooltip cleanup verified live solo (`avatar_ui` PASS); P1-C: a tag dropped when the engine rebuilt the label context (resync) now redraws (`guest_resync` `gr_nametag_context_rebuild` PASS) and player tags keep their slot when vanilla fills the 64-label atlas (`avatar_ui` `label_atlas_keeps_player_tag` PASS); P2-2 host setting **Hide name tags for everyone** overrides each player's own setting, re-sent every second (`label_host_hide_all` PASS; disconnect reset offline only); `AVA-03` name re-request & 2-PC check pending |
| World interactions (photo boards, doors/gates) | Live Solo / Offline | **75%** | Doors, facility doors & vines passed `avatar_ui` solo (shop/vending/bin prop pickups disabled with held props); needs 2-PC verification |
| 4-seat Research Vehicles (`0x12`/`0x13`, `pz2coop.vehicles.lua`) | Live Solo / 2-PC | **90%** | **`IMP-04`** unlimited outposts & multi-vehicle sync verified live solo (`vehicle_coop` PASS: `veh_unlimited_outposts`, `veh_multi_no_crosstalk`, `veh_passenger_exit_tracks`); guest-gate auto-open, wall bounds & native `CarPhysics` 2x speed multiplier verified live solo (`vehicle_bounds` PASS); **`G3`** the driven car stops at the park border (invisible border capsules, `vb_world_border`) and drives through staff and guests (chassis ghosts while a `Character` body is near and the path holds nothing solid; `vb_npc_staff`, and `veh_npc_guest` in `vehicle_coop` with a real walking visitor) and animals (`vb_npc_animal`; the car already passed animals before G3), live solo 2026-12-04; a guest beside a railing or other solid still stops the car; **C5** passenger cabin camera re-placed after pose smoothing in the same tick (`veh_camera_follows_fast_turn` drift 0.000 m at 12 m/s, r = 15 m) and the host's vehicle speed multiplier re-sent every 1 s and on change (`veh_live_speed_multiplier`), rotated outpost placed by the other player routes poses by vid (`veh_place_rotated_outpost`; no placement bug reproduced), live solo 2026-12-04; **P1-A** a friend's Research Outpost on the undo-free remote route commits on the first try (the commit check asks `api.undo`, where the unlimited-outposts override lives, since the engine table is read-only; before: refused for `bMultipleOutposts`, previewed/cancelled 3 times, then a resync request) and a placement preview's buggy is no longer registered as a vehicle (`veh_outpost_raw_commit`, `veh_no_preview_vid`), live solo 2026-12-05, 2-PC recheck open; guest pass-through (`veh_npc_guest`) moved to the opt-in plan `vehicle_guest_npc`, **deferred** pending a populated test zoo or 2-PC check (the Taiga test zoo has no visitors); engine sound for the friend's car (`VEH-04`) stays open: vanilla Lua has no engine speed/RPM audio input; vehicle-vs-vehicle collision stays a **known engine limitation** (the friend's car is a pose mirror; vanilla Lua has no API to move another car's physics body, AGENTS.md rule 7); #4: outside Career (and Career wild areas) the vehicle compass / outpost radar stays off while driving and Explore's compass is back on after exit (`vehicle_coop` `veh_compass_hidden_sandbox`, `veh_compass_restored_on_exit`, live solo); open 2-PC checks: `VEH-01`, `VEH-03`, `VEH-04` |
| World seating (benches, picnic/restaurant tables, animal talk bleachers, chairs + NPC/player occupancy — `pz2coop.seats.lua`) | Live Solo (partial) | **75%** | **`BUG-05`** mirrored-NPC occupancy fix verified live solo (`seat_occ_player_blocks`, `seat_occ_npc_blocks`, `seat_occ_mirrored_visuals` PASS); **2026-12-07 (offline only, NOT verified in game)**: a seat covered by another object's collider (e.g. a table placed over a chair) is skipped in Explore (vertical ray seat +1.5 m to +0.25 m, seat's own colliders ignored); remaining `seats` plan pose/stage checks & 2-PC confirmation pending |
| Held props, shop/vending pickups & trash-bin tossing | Deferred / Disabled | **40%** | Disabled in active build (`c_bPropsEnabled = false`, `PROPS_ENABLED = false`; verified live solo via `avatar_ui` `prop_disabled_clean`); hold/grab/toss code & umbrella-tree matcher fix kept in repo to revisit post-1.0 |
| Host dragging walking Guests (`IMP-03`) | Live Solo | **85%** | Host drag-to-relocate with Explore placement ring & walkable ground snap passes live solo (`players`: `pl_guest_relocate` spoof blocked, host drag lands 0.01 m off); needs 2-PC check |
| Native CPU `IKHeadLook` / `IKFootPlant` | Planned | **0%** | Post-1.0 stretch goal |

---

## 7. Multi-Player (3–4 Players) & Anti-Drift
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Multi-slot player table (`pz2coop.presence.lua` / `pz2coop.vehicles.lua`) | Live Solo | **80%** | Tested with synthetic players solo; release cap intentionally stays **2 players** for v1.0 |
| Conflict detection & host repair (`pz2coop.conflictsync.lua`) | Offline Only | **72%** | Steps 1–3 done offline + water/`gmove` extensions; G1 fix: host repairs (`rp = 1`) no longer count as edits, so a guest drawing on at 350+ ms causes 1 repair instead of 1 per stroke (four-peer sim); needs 2-PC proof |
| Periodic zoo drift checker (`pz2coop.driftsync.lua`) | Live Solo (cost) / Offline | **70%** | Needs 2-PC + 30-min false-alarm check |
| Raising lobby cap to 3–4 players (post-1.0 roadmap) | Deferred / Post-1.0 | **45%** | Build flag exists (`--players 4`); `make_installer.py` locks v1.0 release to 2 players |

---

## Estimate Until Public Release (v1.0.0, 2-Player)

- **Code completeness (v1.0 scope):** ~90–95%
- **Release verification completeness:** ~70–75%

### Remaining Milestones
1. **Fix flaky / failing live plans (~1–2 sessions):** Every Beta 0.5 step (`BUG-01`..`BUG-06`, `IMP-01`..`IMP-06`) is coded, and `players`, `join_hold`, `session_ledger`, `build_queue`, `animal_career` and `host_stress` pass reliably. Still unstable: `vehicle_coop` (23%), `vehicle_bounds` (21%), `physics_sync` (29%), `guest_resync` (33%), `build_water` (44%), `mirror_place` (51%), `avatar_ui` (55%), `coop_ui` (54%), `mob_sync` (1 of 3). `visitor_sync` has never passed in the current harness. Still offline only: research unlocks, build-intent ghost ring, conflict repair, controller menu focus, `ANI-02` crate loop, `seats` pose checks, per-player stamp undo (FAIL live, deferred).
2. **Real 2-PC playtest & bug-fix pass (~1–2 playtest sessions + fixes):** Complete the remaining boxes in [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md):
   - Confirm all `BUG-01`..`BUG-06` and `IMP-01`..`IMP-06` changes between two real Steam PCs, and resolve/mitigate `VEH-01` (Critical), `PHY-01` (High), `VEH-03`/`VEH-04` (Medium) using dual `diag.log`s.
   - Verify fences, water/terrain/path delete & undo/redo, hold-R nearest path, park open/spawner toggles, Steam invites, Ban/Unban, and economy/speed/reputation between two real PCs.
   - Update `docs/HANDOFF.md` & `docs/nexus/description.bbcode` (`WORKS`/`BETA`/`SOON`) to match the v1.0.0 feature set (held props are already disabled in the build).
3. **Cold release build & Nexus pre-publish review (~1–3 days wall-clock):** Pass `python tools/run_all_tests.py` + every required live plan cold, commit cleanly, build `dist/PZ2Coop.zip`, run VirusTotal scan, open public GitHub repo, upload hidden Nexus page, and email `support@nexusmods.com` for proxy-DLL approval.
4. **Post-1.0:** raise lobby cap to 3–4 players, held props, Conservation Credits (no engine setter), native IK head/foot.

**Bottom line:** Code for the v1.0 (2-player) scope is essentially done; what is left is stabilising the flaky live plans, one or two real 2-PC playtests with fixes, then **1–3 days for Nexus support review** before public release.
