# PZ2-Coop — Feature Status & v1.0 Release Estimate (2026-12-09)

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
| Main-menu **Join Friends** & zero-Frontier UI patcher | Live 2-PC | **97%** | Built on player's PC from `PZ2CoopUI.template` + anchor patches; v0.6.1 2-PC confirmed Steam invite opens Join UI on main menu (`NET-02`) & Report Bug UI in settings; **`UI-03`**, **`NET-07`**, and **`NET-08`** fixes coded & solo-verified (`ui_overlay.cpp` integrity check + auto-rebuild on corrupt/0-byte OVL, `RequestLobbyData`/`LobbyDataUpdate_t` stale-lobby pruning + `SteamAPI_Shutdown` hook, main-thread-only early Steam init; `pz2coop_selftest`, `test_ui_overlay`, `coop_ui`/`session_ledger`/`join_hold` PASS; awaiting 2-PC confirmation) |
| Main-menu **update popup** (Nexus) | Live Solo | **90%** | `version.dll` fetches `latest.json` from the public GitHub repo (Nexus page hidden, API needs a key); `coop_ui` live solo proves the round trip; popup layout + "Open Nexus Mods" need a user check once a newer manifest is pushed |
| Franchise lockout, Guest SaveGuard & Join/Leave HUD toasts | Live 2-PC | **100%** | Verified in 2-PC |
| Release hardening (strip dev IPC/WS/hooks, fixed `rx_*` paths, AppID `3219030`, local crash logging) | Live 2-PC | **100%** | All 9 security/code boxes checked in [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md); v0.6.1 2-PC verified `diag.log` appears on friend PC (`LOG-01`) and Report Bug UI appears in settings (`%LOCALAPPDATA%\PZ2Coop\logs` fallback, 5 MB/50 MB caps, C++ VEH + re-armed SEH `CRASH-01` + Lua error reports, privacy scrubber, zero auto-telemetry) |
| Steam P2P (`ISteamNetworkingSockets` / SDR) & LZ4 compression | Live 2-PC | **95%** | `g_steamMutex` wraps `SteamAPI_RunCallbacks`; monitor rare Steam client crash (`steamclient64.dll` AV) during 2-PC sessions |
| Clean quit without crash reporter | Live Solo | **95%** | Unloads UI overlay & detaches bridge (`session_ledger` verified) |
| Lobby hosting, room codes (`PZ-xxxxxx`), UI join | Live 2-PC | **98%** | Room-code, Join Friends, and **Steam invite opening Join UI on main menu (`NET-02`)** verified in v0.6.1 2-PC; **`NET-07`** stale-lobby pruning (`RequestLobbyData` + `LobbyDataUpdate_t`, `pz2coop_closed`, `SteamAPI_Shutdown` teardown, abandoned-lobby guard) coded & solo-verified (`pz2coop_selftest`, `test_ui_js`, `coop_ui`/`session_ledger` PASS; awaiting 2-PC quit/Alt+F4 check) |
| Host returns to main menu / host quits cleanly (`NET-01`, `NET-03`, `NET-06`) | Live 2-PC / Solo | **94%** | Verified in Beta 0.5 2-PC; **`IMP-05`** Start Screen disconnect reason banner & **`P0-3`** modal dismiss coded; Phase 1+2A (`NET-03`) clears stale park state/handler in `Deactivate()`; **`NET-06`** coded & solo-verified: in-zoo hub transitions (Trade Center / Animal Market / Research / Conservation Map) no longer emit `host_left_world`, clear `bGuestWorld`, or resend a full baseline on return, while genuine Return to Main Menu still cleans up (`test_bridge` + cold live `session_ledger` `sl_hub_no_kick` / `coop_ui` / `join_hold` PASS; awaiting 2-PC Trade Center & rejoin check) |
| Baseline save transfer & load on join (`0x02`) | Live 2-PC / Offline | **85%** | Career/save transfers (1.9–8.5 MB) worked previously; **`BUG-01`** hardening coded (`save_fail`, clean abort on reliable send failure, missing-save error recovery) & multi-joiner save fence (`B1`–`B3`); the save fence and join hold pass live solo (`join_hold`: `jh_fence`, `jh_no_duplicate`, `jh_load_from_menu_guard`); `save_fail` recovery offline only — needs 2-PC Sandbox join check |
| Join step progress, `0x01` mode/version mismatch, Host **Resync Zoo** & Guest **Resync zoo** | Live 2-PC / Solo | **94%** | v0.6.1 2-PC verified **Resync Zoo UI (`UI-02`)** works cleanly for friend; **`BUG-04`** Host join progress, **`G5`** guest Resync button, and Phase 2A (`ANI-02`) resync queue isolation pass live solo (`join_hold`/`guest_resync`/`coop_ui` PASS); mismatch & habitat animal Resync check pending |

---

## 2. Menus, Permissions & UI
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Overhead camera **Jump to Friend** / **Walk Beside** | Live 2-PC | **100%** | Verified in Beta 0.5 & v0.6.1 2-PC: Jump to Friend, Walk-Beside, and **Hold `R` teleport to nearest path (`AVA-06`)** all confirmed working 2-PC |
| Esc Co-op menu & Join HUD (`src/ovl_ui/CoopMenu.js`) | Live 2-PC | **96%** | Working in Beta 0.5 2-PC; **`IMP-06`** polish coded (tabbed header, native `InnerPanel` settings, mod version in subheader, trimmed copy & role badges; headless JS tested, needs in-game layout check); Phase 2A (`UI-01`) speeds up initial `mem_bridge` discovery (250 ms for first 30 s) and same-frame `LoadOverlay` -> `MapResources` so `PZ2CoopUI.ovl` maps before `StartScreenEnvironment` (`beat 5`, 2.8 s early in cold live runs; `coop_ui` 17/17 PASS; 2-PC cold reopen check pending) |
| Streamer mode (hide/show room code) & persistent `coop_prefs.txt` | Live Solo | **94%** | Passed solo (`coop_ui`); P2-3 + Phase 3A (`AVA-04`, `AVA-05`, `FEAT-01`): guests/builders see only their own client settings (host speeds, step height, and room rules hidden; crowd limit and animal/staff sync stay visible to everyone under **This PC: Performance**, `test_ui_js`); host-controlled **On-foot step height** (`0.20 m`–`1.00 m`, default `0.32 m`), walk speed, and unified `htags` hide-names sync via `HandshakeHello` + `base` (even before `nSelfSlot`) + immediate `hostflags` on join/toggle (`pz2coop_selftest`/`test_bridge`/`test_presence`/`test_ui_commands` + cold live `avatar_ui` `walk_speed_from_host`/`label_host_hide_all`, `guest_resync` `gr_base_flags`, `coop_ui` PASS; needs 2-PC check) |
| Roles (Builder / Guest), Steam-friend auto-Builder, Kick / Ban / Unban | Live 2-PC | **98%** | v0.6.1 2-PC verified: live Builder->Guest demotion, Guest no-fly lock, Ban & Unban, and demoted Steam friend staying Guest across ban/unban/rejoin (`NET-04`); `maxBuilders` handoff offline only |
| Controller / Steam Deck menu focus support | Live Solo / Offline | **92%** | Physical gamepad: all buttons & focus work (user-confirmed); Phase 3A adds automatic D-pad / left-stick focus scrolling across first/middle/last rows (`Focus.onChange` -> `scrollFocusedIntoView`) in both `CoopMenu` and `JoinFriendsModal` while preserving right-stick scrolling (offline `test_ui_js` PASS; in-game gamepad eye-check pending) |

---

## 3. Building, World Editing & Undo/Redo
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Cursor-jump guard during remote apply (`SetCursorPos` hook) | Live 2-PC | **100%** | Verified in 2-PC |
| Terrain brush strokes (`0x23`) | Live 2-PC | **92%** | Basic terrain sync works 2-PC & blue outline cleared (`mp_terrain_outline`); **`TER-02`** coded & solo-verified (pauses remote terrain via `BuildSync.IsLocalBuildBusy()` while local placement/preview/commit is active — `build_queue` `bq_terrain_during_preview` PASS); **`PERF-03`** coded & solo-verified (sender/receiver dab coalescing, `SampleBrushPre` raycast optimization, `0.45 s` commit cadence cap & up to 128 dabs/`CommitChangeListSync` — `test_terrainsync` + cold live `mirror_place` `mp_terrain_burst_perf` PASS `48 dabs/12 pkts -> 4 commits, avgMs=17.4 maxMs=19.3`); awaiting 2-PC check for `TER-02` & 30 s simultaneous sculpting (`PERF-03`) |
| Paths: draw / extend / move / demolish + ground height/action (`tg`/`ta`) | Live 2-PC / Solo | **94%** | Verified in Beta 0.5 2-PC & `mirror_place` 29/29 cold solo (`BLD-08`); **`BLD-15`** sloped path move continuity (`ConsistentPathDy` `by0`/`by1` seam guard, `PathRetryActions` `bMalformedPathPart[_Tunnel]` fallback, receiver Y-band query, `IsValidRegion`/dedup crash guard) coded & cold solo-verified (`mp_sloped_path_move` PASS `own=9 mir=9 worstDyCm=0.0 worstDzCm=0.0 shiftCm=150`; awaiting 2-PC sloped move confirmation) |
| Building groups, floors, walls & blueprints (place / move / scale / delete, 0 cm drift) | Live 2-PC / Solo | **91%** | Core works in 2-PC; **`BLD-13`** non-DLC guard (`api.content.GetUnownedMask` pre-load `dlc` tag + `moveObject:GetRequiredDLC()` + 15 s ready timeout) & **`BLD-14`** concurrent build guards (live `PlacementPartExists` re-check on delete, brush/commit-token deferral, `RemoveMoved` `rp=1`) coded & cold solo-verified (`build_queue` `bq_dlc_guard` / `mirror_place` / `build_water` PASS); `BLD-05`/`BLD-09`/`BLD-13`/`BLD-14` awaiting 2-PC re-check |
| Single scenery pieces (place / delete / rotation, incl. while walking) | Live 2-PC | **92%** | Works in 2-PC (sign text sync verified 2-PC in v0.6.1); **`BLD-13`** non-DLC part/batch entitlement guard & **`BLD-14`** stale-part delete + brush-contention deferral coded & cold solo-verified (`build_queue` `bq_dlc_guard`, `build_water` PASS; awaiting 2-PC re-check) |
| Water lakes: creation (`0x22`) | Live 2-PC | **90%** | Creation verified 2-PC; removal edge cases need 2-PC |
| Part scale, custom screens, sign text, decorations, shops, water filters | Live 2-PC / Solo | **92%** | Sign text verified 2-PC (v0.6.1); remaining pieces passed `build_water` solo; **`BLD-14`** concurrent decoration build/delete guards coded & solo-verified (awaiting 2-PC spam check) |
| Water treatment plumbing (junctions, pipes, deletes) | Live Solo | **85%** | Passed `build_water` solo; needs 2-PC |
| Fences & habitat walls (`0x22 k="fence"`, open walls, Null barriers + session habitats) | Live Solo | **84%** | Passes `mirror_place` & `fences_water` solo; **`BLD-16`** Null barrier sync (`NormalizeBoundaryPiece` `bHabitatWall=true`/skip nil flexi, panel height clamping, no forced terrain mod on Null/demolish, forced `LakesInLimbo` retry on `bDisruptsLakePlacement`) coded & cold solo-verified (`mp_null_barrier` & `fw_null_barrier` PASS `local=3/2 mirror=3/2 null=3/2 habWall=2`; awaiting 2-PC Guest -> Host confirmation); `PHY-01` still open |
| Premade game-DB blueprints sent whole (`0x20 k="bp"`) — incl. rotated habitats, aviaries & uniform scaling | Live 2-PC | **97%** | **v0.6.1 2-PC verified:** placing all habitats & aquariums for host and guest works cleanly with rotation (`BLD-10`, `BLD-11`); uniform scaling (`BLD-09`) passed `mirror_place` cold solo; **`BLD-13`** non-DLC premade guard (`GetBlueprintContentPack` + `moveObject:GetRequiredDLC()`) coded & cold solo-verified (`bq_dlc_guard` PASS; awaiting 2-PC non-DLC guest check) |
| Recent building speed & fidelity upgrades (`k="pb"` batching, `k="gmove"` transform move, loose-part flexicolours `fc`, pre-commit OBB shift, lazy group snapshots, gated breadcrumb stalls, `tLive` fast scan) | Live Solo | **88%** | Passing unit + 4-peer E2E offline & cold live solo (`bw_part_batch`, `bw_flexi_edit`, `mp_group_move`, `bw_delete_batch`); Phase 3B/4 (`PERF-02`): upgraded wire `k="pb"` batches to 64 parts / 20 KB cap with brush-tool debounce (`0.22 s`) and receiver `p`/`pb` coalescing up to **256 parts per commit** (with 16-part chunk fallback before 1-by-1) + summary batch logging (`build_queue` `bq_part_burst_perf` cold PASS: 120 parts / 4 `pb` pkts -> 1 place commit in `2.64 s`, 1 delete commit in `0.20 s`, max queue 4); needs 2-PC confirmation |
| Per-player Undo / Redo (`Ctrl+Z`/`Ctrl+Y`) — groups, loose parts, paths, scenery-set paths, water, fences, terrain, slot pinning & partner-edit conflict blocking | Live Solo + Offline | **80%** | Core, paths, terrain (`mp_terrain_undo`), water (`bw_water_undo`), and fences (`mp_fence_undo`) passed solo; Phase 3B/4 (`BLD-12`): fixed fast `Ctrl+Z` flush-on-undo (`FlushPendingForUndo`), `ReplayPath` history preservation & post-commit/post-reseat send ordering (`bSendAfter`), and scenery-set / premade embedded path follow-up undo/redo via generalized `BuildSync.JournalFollowUp` (`mirror_place` cold PASS: `mp_path_undo`, `mp_path_undo_editor`, `mp_scenery_set_path_undo` `sceneryRef=1->0->1 sceneryMir=1->0->1` `undoChunks=0` `redoChunks=14` `gridMaxDeltaCm=0`); **deferred (`TER-01`):** terrain shape stamp undo; needs 2-PC confirmation |
| Live partner build-intent ghost ring & `[Tool]` label (`0x13 k="bintent"`) | Offline Only | **65%** | Coded & unit-tested; **NOT verified in game / 2-PC** |
| Dynamic physics / enrichment object sync (`IMP-01`) | Live Solo | **82%** | `physics_sync` PASS solo (spawn, roster, interp, lease); **G4**: after a host hit the guest re-seats its own body at the settled synced pose (no ghost duplicate, handle identity); players kick toys like vanilla (walker's `FirstPersonCollider` claims the lease, host re-seats its body where the lease owner left it) (`ps_hit`, `ps_hit_one_instance`, `ps_guest_kicks_toy`); **P0 fix 2026-12-05**: guests use their real bridge slot (slot 2 verified solo: claims, streams `phys_pose`, host accepts), host poses never overwrite a kicked toy while the claim is pending/held (no launch), re-seat waits until the walker's collider is off the old body, a still-creeping toy (<10 cm moves) no longer blocks the guest re-seat (the plan's old ~25% flake), `[PhysicsSync]` claim/lease/re-seat lines now reach `diag.log`; **2026-12-05 (offline only, NOT verified in game)**: a re-seat waiting on a parked walker drops the new body after 3 s (no permanent double body), a claim that lapses unanswered glides back to the host pose over 0.35 s instead of snapping; real 2-PC needs checking |

---

## 4. Economy, Simulation, Research & Career
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Host cash ledger overwrite (`0x11`) | Live Solo | **95%** | Verified live (`$8` float32 steps at `$100M`); needs 2-PC check on purchases |
| Career mode objective & cutscene sync (`pz2coop.careersync.lua`, `CAR-01`) | Live 2-PC / Solo | **90%** | v0.6.1 2-PC confirmed friend joins Career cleanly (`CAR-01` join); Phase 1 post-load guards pass solo (`animal_career`/`visitor_sync_career`/`physics_sync`); monitor extended Career session stability & `ANI-05` |
| Pause & game speed sync (both directions, host authoritative) (`SIM-02`) | Live 2-PC | **95%** | Verified 2-PC (both Host and Builder pause/speed work) |
| Park Reputation overlay (`SIM-03`) | Live Solo / Offline | **80%** | Host overlay live; guest side offline-only, needs 2-PC |
| Apparent Time-of-Day lighting & weather sync (`SIM-01`, `SIM-04`, `SIM-05`) | Live Solo / Partial | **60%** | Host lighting synced live (no sim-clock setter); **v0.6.1 2-PC open bugs:** Builder friend cannot change time (`SIM-05`), weather does not sync (`SIM-04`) |
| Research tier unlocks (`0x30`, `pz2coop.researchsync.lua`) | Offline Only | **70%** | Needs live & 2-PC verification |
| Park open/closed & guest spawner open toggles (`0x30`, `pz2coop.opensync.lua`) | Live Solo | **80%** | Host & Builders toggle, Guests read-only (own toggle undone); sent on change only, spawner found by position; the join save already keeps both states (live probe); `coop_ui` `cu_park_open_*` + `mirror_place` `mp_spawner_toggle` PASS solo; needs 2-PC |
| Conservation Credits overwrite | Blocked / Planned | **0%** | No engine setter exists (`tWorldAPIs.money` only has `ModifyCash`) |

---

## 5. Animals, Staff & Visitors
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Staff & habitat animal live movement mirror (`0x30`/`0x31`, `pz2coop.mobsync.lua`) | Live 2-PC + Offline upgrades | **85%** | Beta 0.5 2-PC verified: all NPCs & animal positions sync accurately; recent distance-tiered `0x31`, compact staff rows & wake-cap upgrades are **offline only**; `mob_sync_career` live solo 8/8 PASS (2026-12-07, Career zoo `CAREER_0_Career_Zoo_01_01`: the test zoo has no animals or staff); park-shutdown `tEnvironment` nil error on leave fixed (offline test; shutdown path itself only seen in 2-PC) |
| Park visitor crowd mirror (`0x30`/`0x31`, `pz2coop.visitorsync.lua`, 120 m / 200 peeps) | Live 2-PC + Offline upgrades | **85%** | Beta 0.5 2-PC verified: NPCs sync accurately; recent time-sliced scans, close-range priority & shop-entry hot-swap upgrades are **offline only**. P1-C: a friend's guest spawner arrives as an open spawn point (`mirror_place` `mp_guest_spawner` PASS). Known limits (Rule 7): vanilla Lua has no visitor-spawn call, so the guest shows only visitors its own sim spawned (stand-ins by age+gender); per-guest clothing/avatar is native-only (only the climate-wide `guests:SetOutfit`), so stand-ins wear their own outfits. `visitor_sync_career` loads `CAREER_0_Career_Zoo_01_01` (1,129 visitors; the test zoo gets none): 9/9 PASS 2026-12-07 (200 shown, 2.11 ms/frame = 10.5 us each; `vs_cost` budget is now 12 us per shown visitor, user-approved: the old 2.0 ms total came from a small zoo at 1.4 ms); swap pool rebuilt every 5 s instead of 0.5 s, one engine call less per shown visitor |
| Exhibit & habitat animal add / remove / contraceptives (`ANI-01`, `ANI-02`, `ANI-06`) | Live Solo / Partial | **70%** | Career habitat/aquarium add live solo; **v0.6.1 2-PC open bug (`ANI-06`)**: aquarium/DLC fish do not sync correctly; crate-loop fix (`ANI-02`) needs 2-PC habitat Resync check |
| Staff hire / fire sync (`NPC-01`, `NPC-02`, `pz2coop.staffsync.lua`) | Live Solo | **88%** | **`BUG-02`** hardened & verified live solo (`animal_staff` 6/6 PASS: `as_staff_hire_hardening`, hire & fire); Phase 1 (`NPC-02`) fixes `StaffPlacement` preview-ghost duplicate hires & filters uncommitted preview ghosts out of `MobSync.ListStaff()` (`animal_staff` 6/6, `mob_sync_career` 8/8 PASS solo; needs 2-PC confirmation); relocating staff & patrol zones not synced |

---

## 6. Social, Avatars, Interactions & Vehicles
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Radial Emote Wheel (`B` / `0x12 k="action"`) | Live 2-PC | **100%** | Verified on both screens (Social & Reactions pages active; Props page hidden while held props are disabled) |
| Third-person explore on foot, animated avatars & overhead name tags (`AVA-03`, `AVA-08`, `AVA-04`, `AVA-05`, `FEAT-01`) | Live 2-PC / Partial | **88%** | v0.6.1 2-PC verified: Explore/Guest mode, guest clothing sync, and Hold-R nearest path (`AVA-06`); **v0.6.1 2-PC open bugs:** name tags still inconsistent & Host cannot see guests' name tags (`AVA-03`, `AVA-08`), Step Height setting doesn't work in-game (`FEAT-01`); `AVA-04`/`AVA-05` awaiting 2-PC check |
| World interactions (photo boards, doors/gates) | Live Solo / Offline | **75%** | Doors, facility doors & vines passed `avatar_ui` solo (shop/vending/bin prop pickups disabled with held props); needs 2-PC verification |
| 4-seat Research Vehicles (`0x12`/`0x13`, `pz2coop.vehicles.lua`) | Live 2-PC / Partial | **85%** | **v0.6.1 2-PC verified:** vehicle drift (`VEH-08`) and single driver / no standing avatar (`VEH-06`, `VEH-03`); **v0.6.1 2-PC open bugs:** Host exit teleports vehicle to outpost on Guest (`VEH-09`), placing Research Outpost duplicates all cars from all outposts (`VEH-10`), racing speed mismatch where Host is slightly faster (`VEH-11`), `VEH-01`/`VEH-04` open; post-release backlog: aquarium guest gates (`VEH-12`), vehicle-vs-vehicle collision (`VEH-07`) |
| World seating (benches, picnic/restaurant tables, animal talk bleachers, chairs + NPC/player occupancy — `pz2coop.seats.lua`) | Live 2-PC / Partial | **80%** | **v0.6.1 2-PC verified:** NPC-occupied seat blocking and smooth single-chair sit-down; **v0.6.1 2-PC open bug (`AVA-07`)**: single-chair stand-up rubberbands, and benches rubberband on both sitting and standing |
| Held props, shop/vending pickups & trash-bin tossing | Deferred / Disabled | **40%** | Disabled in active build (`c_bPropsEnabled = false`, `PROPS_ENABLED = false`; verified live solo via `avatar_ui` `prop_disabled_clean`); hold/grab/toss code & umbrella-tree matcher fix kept in repo to revisit post-1.0 |
| Host dragging walking Guests (`IMP-03`) | Live Solo | **85%** | Host drag-to-relocate with Explore placement ring & walkable ground snap passes live solo (`players`: `pl_guest_relocate` spoof blocked, host drag lands 0.01 m off); needs 2-PC check |
| Native CPU `IKHeadLook` / `IKFootPlant` | Planned | **0%** | Post-1.0 stretch goal |

---

## 7. Multi-Player (3–4 Players) & Anti-Drift
| Feature | State | % | Notes / Gaps |
|---|---|---|---|
| Multi-slot player table (`pz2coop.presence.lua` / `pz2coop.vehicles.lua`) | Live Solo | **80%** | Tested with synthetic players solo; release cap intentionally stays **2 players** for v1.0 |
| Conflict detection & host repair (`pz2coop.conflictsync.lua`) | Offline Only | **76%** | Steps 1–3 done offline + water/`gmove` extensions; G1 fix: host repairs (`rp = 1`) no longer count as edits; Phase 2B (`BLD-05`): fixed `gmove` with `mv` short-circuit in `OnEdit` and passed group size/member count (`ex/ey/ez/m`) in `RemoveMoved`/`SendGroupMove` (`test_drift_conflict` PASS); needs 2-PC proof |
| Periodic zoo drift checker (`pz2coop.driftsync.lua`) & runtime perf (`PERF-01`) | Live Solo / Offline | **85%** | Phase 3B/4 (`PERF-01`): skips truncated `SphereQuery` (>=4,096 hits) cells to stop false-positive storms, shrinks query radius to `26 m`, caps `600` objs/cell, upgrades `CompareLists` to O(N+M) spatial-hash yielding, removes dead `BuildSync` `SpatialDatabase` probe (`0` callbacks/s), adds O(1) `nWatchMask` early-out in `RegionSync`, auto-unregisters `PZ2CoopManager` probes after 10 samples, and removes idle `PhysicsSync` per-frame work (`guest_resync` `gr_perf_budget` cold PASS: `spatialVol=0`, `driftUsPerFrame=0.4 us`, `driftTrunc=0`); needs 2-PC 10-min check |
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
