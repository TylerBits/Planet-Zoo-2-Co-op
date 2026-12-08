window.STATUS={
 "date": "2026-12-08",
 "code": "90–95",
 "ver": "70–75",
 "milestones": [
  "Fix flaky / failing live plans (~1–2 sessions): Every Beta 0.5 step (BUG-01..BUG-06, IMP-01..IMP-06) is coded, and players, join_hold, session_ledger, build_queue, animal_career and host_stress pass reliably. Still unstable: vehicle_coop (23%), vehicle_bounds (21%), physics_sync (29%), guest_resync (33%), build_water (44%), mirror_place (51%), avatar_ui (55%), coop_ui (54%), mob_sync (1 of 3). visitor_sync has never passed in the current harness. Still offline only: research unlocks, build-intent ghost ring, conflict repair, controller menu focus, ANI-02 crate loop, seats pose checks, per-player stamp undo (FAIL live, deferred).",
  "Real 2-PC playtest & bug-fix pass (~1–2 playtest sessions + fixes): Complete the remaining boxes in RELEASE_CHECKLIST.md: Confirm all BUG-01..BUG-06 and IMP-01..IMP-06 changes between two real Steam PCs, and resolve/mitigate VEH-01 (Critical), PHY-01 (High), VEH-03/VEH-04 (Medium) using dual diag.logs. Verify fences, water/terrain/path delete & undo/redo, hold-R nearest path, park open/spawner toggles, Steam invites, Ban/Unban, and economy/speed/reputation between two real PCs. Update docs/HANDOFF.md & docs/nexus/description.bbcode (WORKS/BETA/SOON) to match the v1.0.0 feature set (held props are already disabled in the build).",
  "Cold release build & Nexus pre-publish review (~1–3 days wall-clock): Pass python tools/run_all_tests.py + every required live plan cold, commit cleanly, build dist/PZ2Coop.zip, run VirusTotal scan, open public GitHub repo, upload hidden Nexus page, and email support@nexusmods.com for proxy-DLL approval.",
  "Post-1.0: raise lobby cap to 3–4 players, held props, Conservation Credits (no engine setter), native IK head/foot."
 ],
 "bottom": "Code for the v1.0 (2-player) scope is essentially done; what is left is stabilising the flaky live plans, one or two real 2-PC playtests with fixes, then 1–3 days for Nexus support review before public release.",
 "sections": [
  {
   "num": "01",
   "title": "Core Networking, Bridge & Safety",
   "rows": [
    {
     "feature": "Shared-memory Lua / version.dll bridge",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 100,
     "note": "Stable, lock-free SPSC queues, clean detach on quit",
     "done": [
      "Verified between two real Steam PCs.",
      "Lock-free SPSC queues, clean detach on quit."
     ],
     "left": [],
     "full": "Shared-memory Lua ⇄ version.dll bridge (mem_bridge.*)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Main-menu Join Friends & zero-Frontier UI patcher",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 100,
     "note": "Built on player's PC from PZ2CoopUI.template + anchor patches",
     "done": [
      "Verified between two real Steam PCs.",
      "Built on player's PC from PZ2CoopUI.template + anchor patches.",
      "V0.6.1 updated BrowserItemsDatabase.js anchor + added kSlotUiOverlay readiness guard (coop_ui 17/17 PASS solo)."
     ],
     "left": [],
     "full": "Main-menu Join Friends & zero-Frontier UI patcher",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Main-menu update popup (Nexus)",
     "state": "Live Solo",
     "kind": "b",
     "pct": 90,
     "note": "version.dll fetches latest.json from the public GitHub repo (Nexus page hidden, API needs a key); coop_ui live solo proves the round trip",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "coop_ui live solo proves the round trip."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Version.dll fetches latest.json from the public GitHub repo (Nexus page hidden, API needs a key).",
      "Popup layout + \"Open Nexus Mods\" need a user check once a newer manifest is pushed."
     ],
     "full": "Main-menu update popup (Nexus)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Franchise lockout, Guest SaveGuard & Join/Leave HUD toasts",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 100,
     "note": "Verified in 2-PC",
     "done": [
      "Verified between two real Steam PCs."
     ],
     "left": [],
     "full": "Franchise lockout, Guest SaveGuard & Join/Leave HUD toasts",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Release hardening",
     "state": "Verified / Live Solo",
     "kind": "w",
     "pct": 100,
     "note": "All 9 security/code boxes checked in RELEASE_CHECKLIST.md",
     "done": [
      "Verified against the release checklist.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "All 9 security/code boxes checked in RELEASE_CHECKLIST.md.",
      "Phase 1 adds Nexus-compliant local crash & diag logging for all players (%LOCALAPPDATA%\\PZ2Coop\\logs fallback, 5 MB/50 MB caps, C++ SEH + Lua error reports, privacy scrubber, user-initiated \"Report Bug / Open Logs\" GitHub issue helper, zero auto-telemetry.",
      "coop_ui + offline selftest/test_ui_js/test_ui_commands PASS)."
     ],
     "left": [],
     "full": "Release hardening (strip dev IPC/WS/hooks, fixed rx_* paths, AppID 3219030, local crash logging)",
     "fullstate": "Verified / Live Solo"
    },
    {
     "feature": "Steam P2P & LZ4 compression",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 95,
     "note": "g_steamMutex wraps SteamAPI_RunCallbacks; monitor rare Steam client crash (steamclient64.dll AV) during 2-PC sessions",
     "done": [
      "Verified between two real Steam PCs.",
      "g_steamMutex wraps SteamAPI_RunCallbacks."
     ],
     "left": [
      "Monitor rare Steam client crash (steamclient64.dll AV) during 2-PC sessions."
     ],
     "full": "Steam P2P (ISteamNetworkingSockets / SDR) & LZ4 compression",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Clean quit without crash reporter",
     "state": "Live Solo",
     "kind": "b",
     "pct": 95,
     "note": "Unloads UI overlay & detaches bridge (session_ledger verified)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Unloads UI overlay & detaches bridge (session_ledger verified)."
     ],
     "left": [
      "Confirm between two real Steam PCs."
     ],
     "full": "Clean quit without crash reporter",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Lobby hosting, room codes (PZ-xxxxxx), UI join",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 96,
     "note": "Room-code & Join Friends work in Beta 0.5 2-PC; BUG-03 fix coded (Steam Rich Presence \"connect\" + join callbacks)",
     "done": [
      "Verified between two real Steam PCs.",
      "Room-code & Join Friends work in Beta 0.5 2-PC.",
      "Phase 3A (NET-02) flushes Publish() immediately on StartScreen sInviteLobby auto-join and auto-opens JoinFriendsModal cleanly with manual dismiss/cancel support (offline test_ui_js/test_ui_commands + cold live coop_ui PASS."
     ],
     "left": [
      "BUG-03 fix coded (Steam Rich Presence \"connect\" + join callbacks).",
      "Needs 2-PC Steam invite check)."
     ],
     "full": "Lobby hosting, room codes (PZ-xxxxxx), UI join",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Host returns to main menu / host quits cleanly (NET-01, NET-03)",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 96,
     "note": "Verified in Beta 0.5 2-PC; IMP-05 Start Screen disconnect reason banner & distinct close reasons coded; P0-3 disconnect/banned modal OK & close fixed",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Verified in Beta 0.5 2-PC.",
      "P0-3 disconnect/banned modal OK & close fixed.",
      "Phase 1+2A (NET-03) clears stale park state/handler in Deactivate(), resets bGuestWorld on StartScreenEnvironment:Activate, re-binds reused DarwinEnvironment in Activate() with guest_ready, and surfaces \"loading\" phase + 15 s stall timeout (zoo_load_failed) on menu rejoin (join_hold 12/12, coop_ui 17/17, session_ledger 8/8 PASS solo.",
      "Offline test_two_peer_e2e/test_ui_commands/test_ui_js PASS."
     ],
     "left": [
      "IMP-05 Start Screen disconnect reason banner & distinct close reasons coded.",
      "2-PC rejoin & banned checks pending)."
     ],
     "full": "Host returns to main menu / host quits cleanly (NET-01, NET-03)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Baseline save transfer & load on join",
     "state": "Live 2-PC / Offline",
     "kind": "w",
     "pct": 85,
     "note": "Career/save transfers (1.9–8.5 MB) worked previously; BUG-01 hardening coded (save_fail, clean abort on reliable send failure, missing-save error recovery) &...",
     "done": [
      "Verified between two real Steam PCs.",
      "Passes offline unit / E2E tests.",
      "Career/save transfers (1.9–8.5 MB) worked previously.",
      "The save fence and join hold pass live solo (join_hold: jh_fence, jh_no_duplicate, jh_load_from_menu_guard)."
     ],
     "left": [
      "BUG-01 hardening coded (save_fail, clean abort on reliable send failure, missing-save error recovery) & multi-joiner save fence (B1–B3).",
      "save_fail recovery offline only — needs 2-PC Sandbox join check."
     ],
     "full": "Baseline save transfer & load on join (0x02)",
     "fullstate": "Live 2-PC / Offline"
    },
    {
     "feature": "Join step progress, 0x01 mode/version mismatch, Host Resync Zoo & Guest Resync zoo",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 91,
     "note": "BUG-04 Host join progress (send_progress, guest_loading) & IMP-05 join timeout pass live solo (join_hold: jh_host_join_stages, jh_waitzoo_timeout)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "G5 guest Resync button asks the host for the join-time snapshot (save + vehicle speed multiplier + ledger), host throttles 1 per 5 s per guest (guest_resync 12/12 live solo verified).",
      "Phase 2A (ANI-02) drops queued pre-resync BuildSync/RegionSync edits, suppresses outgoing edits during guest resync, and prunes pre-base / echoed pre-resync held edits before first frame (test_bridge/test_two_peer_e2e/test_four_peer_e2e + live solo guest_resync/join_hold/mirror_place PASS).",
      "Phase 3A (UI-02) exposes hudVisible() in pausemenumodule_patch.js so the HUD resync banner renders automatically without pressing Esc across waitzoo, download (live %), and loading and clears once loaded (test_ui_js/test_ui_commands + cold live coop_ui/guest_resync PASS.",
      "gr_drift now drifts a host-missing guest edit that only the snapshot clears (gr_host_missing_cleared), vehicle speed self-heals in 1 s (gr_vspd_autoheal), and the base packet carries the host's name-tag, walk-speed, and step-height flags from the first frame (gr_base_flags, live solo)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "BUG-04 Host join progress (send_progress, guest_loading) & IMP-05 join timeout pass live solo (join_hold: jh_host_join_stages, jh_waitzoo_timeout).",
      "Cancel / disconnect banner offline only.",
      "2-PC visual check pending).",
      "Mismatch & 2-PC habitat Resync need 2-PC check."
     ],
     "full": "Join step progress, 0x01 mode/version mismatch, Host Resync Zoo & Guest Resync zoo",
     "fullstate": "Live Solo / Offline"
    }
   ]
  },
  {
   "num": "02",
   "title": "Menus, Permissions & UI",
   "rows": [
    {
     "feature": "Overhead camera Jump to Friend / Walk Beside",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 100,
     "note": "Verified in Beta 0.5 2-PC (Jump to Friend, Walk-Beside & Teleport work)",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in Beta 0.5 2-PC (Jump to Friend, Walk-Beside & Teleport work).",
      "#5 + Phase 3A (AVA-06): hold R 0.7 s in Explore searches paths up to 600 m (8/32/128/300/600 m path search, nav-mesh checked, off the railing, skipping spots blocked by solid bodies or deep water) before falling back to park entrance, last explored valid path, or active peer (never blindly warping to (0, 0, 0) origin), landing in the path middle (width probed, capped 3.5 m in from the edge, edge samples kept 1 m off path corners) and preferring an open spot (no body within 1.2 m, no Flag_Building roof above) over a nearer walled/roofed one when at most 16 m farther.",
      "A tap does nothing (avatar_ui explore_hold_r_to_path, explore_tap_r_ignored, explore_hold_r_clear, explore_hold_r_centered, explore_hold_r_open, players pl_guest_entrance_spawn, live solo + test_presence offline).",
      "The native on-foot controls bar lists R (hold) Nearest Path on mouse & keyboard (explore_hold_r_prompt, live solo."
     ],
     "left": [
      "Label look pending eye-check)."
     ],
     "full": "Overhead camera Jump to Friend / Walk Beside",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Esc Co-op menu & Join HUD",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 96,
     "note": "Working in Beta 0.5 2-PC; IMP-06 polish coded (tabbed header, native InnerPanel settings, mod version in subheader, trimmed copy & role badges",
     "done": [
      "Verified between two real Steam PCs.",
      "In Beta 0.5 2-PC.",
      "Phase 2A (UI-01) speeds up initial mem_bridge discovery (250 ms for first 30 s) and same-frame LoadOverlay -> MapResources so PZ2CoopUI.ovl maps before StartScreenEnvironment (beat 5, 2.8 s early in cold live runs.",
      "coop_ui 17/17 PASS."
     ],
     "left": [
      "IMP-06 polish coded (tabbed header, native InnerPanel settings, mod version in subheader, trimmed copy & role badges.",
      "Headless JS tested, needs in-game layout check).",
      "2-PC cold reopen check pending)."
     ],
     "full": "Esc Co-op menu & Join HUD (src/ovl_ui/CoopMenu.js)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Streamer mode (hide/show room code) & persistent coop_prefs.txt",
     "state": "Live Solo",
     "kind": "b",
     "pct": 94,
     "note": "Passed solo (coop_ui); P2-3 + Phase 3A (AVA-04, AVA-05, FEAT-01): guests/builders see only their own client settings (host speeds, step height, and room rules...",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passed solo (coop_ui).",
      "P2-3 + Phase 3A (AVA-04, AVA-05, FEAT-01): guests/builders see only their own client settings (host speeds, step height, and room rules hidden.",
      "Crowd limit and animal/staff sync stay visible to everyone under This PC: Performance, test_ui_js).",
      "Host-controlled On-foot step height (0.20 m–1.00 m, default 0.32 m), walk speed, and unified htags hide-names sync via HandshakeHello + base (even before nSelfSlot) + immediate hostflags on join/toggle (pz2coop_selftest/test_bridge/test_presence/test_ui_commands + cold live avatar_ui walk_speed_from_host/label_host_hide_all, guest_resync gr_base_flags, coop_ui PASS."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC check)."
     ],
     "full": "Streamer mode (hide/show room code) & persistent coop_prefs.txt",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Roles (Builder / Guest), Steam-friend auto-Builder, Kick / Ban / Unban",
     "state": "Live 2-PC + Solo",
     "kind": "w",
     "pct": 94,
     "note": "Beta 0.5 2-PC verified roles, auto-Builder, Guest→Builder switch & Kick",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Beta 0.5 2-PC verified roles, auto-Builder, Guest→Builder switch & Kick.",
      "Phase 2A (NET-04) persists explicit demoted viewer <steamid> overrides in coop_prefs.txt so demoted Steam friends stay Guest across kick/rejoin until re-promoted (pz2coop_selftest PASS."
     ],
     "left": [
      "IMP-02 strict Guest locks (entrance spawn, no free-cam/build) & Guest→Builder unlock pass live solo (players: pl_guest_strict_lock, pl_guest_entrance_spawn, pl_guest_unlock_builder).",
      "2-PC kick/rejoin check pending).",
      "MaxBuilders handoff offline only.",
      "G6 compact banned list (name + Unban, collapsed by default) coded & UI-tested offline — layout pending visual check in-game.",
      "Ban/Unban needs 2-PC check."
     ],
     "full": "Roles (Builder / Guest), Steam-friend auto-Builder, Kick / Ban / Unban",
     "fullstate": "Live 2-PC + Solo"
    },
    {
     "feature": "Controller / Steam Deck menu focus support",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 92,
     "note": "Physical gamepad: all buttons & focus work (user-confirmed)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Physical gamepad: all buttons & focus work (user-confirmed).",
      "Phase 3A adds automatic D-pad / left-stick focus scrolling across first/middle/last rows (Focus.onChange -> scrollFocusedIntoView) in both CoopMenu and JoinFriendsModal while preserving right-stick scrolling (offline test_ui_js PASS."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "In-game gamepad eye-check pending)."
     ],
     "full": "Controller / Steam Deck menu focus support",
     "fullstate": "Live Solo / Offline"
    }
   ]
  },
  {
   "num": "03",
   "title": "Building, World Editing & Undo/Redo",
   "rows": [
    {
     "feature": "Cursor-jump guard during remote apply (SetCursorPos hook)",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 100,
     "note": "Verified in 2-PC",
     "done": [
      "Verified between two real Steam PCs."
     ],
     "left": [],
     "full": "Cursor-jump guard during remote apply (SetCursorPos hook)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Terrain brush strokes",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 100,
     "note": "Verified in 2-PC; G2 (0.5.1): remote terrain commits turn the grid preview off and clear it, so no blue outline stays on the other peer (mp_terrain_outline, solo)",
     "done": [
      "Verified between two real Steam PCs.",
      "G2 (0.5.1): remote terrain commits turn the grid preview off and clear it, so no blue outline stays on the other peer (mp_terrain_outline, solo)."
     ],
     "left": [],
     "full": "Terrain brush strokes (0x23)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Paths: draw / extend / demolish + ground height/action (tg/ta)",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 96,
     "note": "Verified in Beta 0.5 2-PC (paths sync accurately); G1 (0.5.1): path, scenery, shop, aquarium group, terrain pit, lake and closed habitat all still stand 10 s later...",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Verified in Beta 0.5 2-PC (paths sync accurately).",
      "G1 (0.5.1): path, scenery, shop, aquarium group, terrain pit, lake and closed habitat all still stand 10 s later at 350 ms simulated lag, path re-places 0.07/s (mirror_place / build_water cold, solo).",
      "Phase 2B (BLD-08): tightened MeasurePathDy from ±25 m to ±3 m with centroid filtering, added a 250 cm sanity clamp in CorrectPathHeight, and expanded IgnoreArea (bOwn=true) over shifted reseat Y bounds (test_regionsync elevated dy=-2683 cm regression + cold mirror_place 25/25 PASS)."
     ],
     "left": [
      "Elevated 2-PC & demolish/undo edge cases need 2-PC confirmation."
     ],
     "full": "Paths: draw / extend / demolish + ground height/action (tg/ta)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Building groups, floors, walls & blueprints",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 93,
     "note": "Core works in 2-PC; P0 roof-delete fix passed solo mp_aquarium_delete_exact",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Core works in 2-PC.",
      "P0 roof-delete fix passed solo mp_aquarium_delete_exact.",
      "Rotated blueprint (mp_rotated_blueprint: 688 parts, worst miss 1.0 cm) passed live solo.",
      "Phase 2B (BLD-05 & BLD-09): remote jobs now wait while a local move preview is active (IsLocalMoveActive) and protect local tPre commits during remote grace windows (test_buildsync, test_two_peer_e2e, build_queue, mirror_place PASS).",
      "GroupKey tracks member scales (gsc/gscSum) so scaled groups re-save instead of downgrading to gmove, and Job_ApplyPlace/Job_ApplyGroupMove apply uniform sc."
     ],
     "left": [
      "Needs 2-PC re-check."
     ],
     "full": "Building groups, floors, walls & blueprints (place / move / scale / delete, 0 cm drift)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Single scenery pieces",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 90,
     "note": "Works in 2-PC; walking replay & BLD-05 (holding a part while friend builds) passed solo, need 2-PC confirmation",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Works in 2-PC.",
      "P0: a remote part the scenery database does not know (e.g.",
      "The scenario editor's Guest_Spawner) is skipped with a diag warning instead of crashing the game (mirror_place mp_invalid_part PASS)."
     ],
     "left": [
      "Walking replay & BLD-05 (holding a part while friend builds) passed solo, need 2-PC confirmation."
     ],
     "full": "Single scenery pieces (place / delete / rotation, incl. while walking)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Water lakes: creation",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 90,
     "note": "Creation verified 2-PC; removal edge cases need 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Creation verified 2-PC."
     ],
     "left": [
      "Removal edge cases need 2-PC."
     ],
     "full": "Water lakes: creation (0x22)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Part scale, custom screens, sign text, decorations, shops, water filters",
     "state": "Live Solo",
     "kind": "b",
     "pct": 85,
     "note": "Passed build_water solo; needs 2-PC check",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passed build_water solo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC check."
     ],
     "full": "Part scale, custom screens, sign text, decorations, shops, water filters",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Water treatment plumbing",
     "state": "Live Solo",
     "kind": "b",
     "pct": 85,
     "note": "Passed build_water solo; needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passed build_water solo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC."
     ],
     "full": "Water treatment plumbing (junctions, pipes, deletes)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Fences & habitat walls",
     "state": "Live Solo",
     "kind": "b",
     "pct": 75,
     "note": "Passes fences_water solo; P1-B a staff gate (aquariumentrance) on an aquarium sent as walls + gates now lands on the friend's glass face (aimed at the face from...",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes fences_water solo.",
      "P1-B a staff gate (aquariumentrance) on an aquarium sent as walls + gates now lands on the friend's glass face (aimed at the face from outside like the tool's cursor.",
      "Before: placed from above, refused bGateAboveWater) and reaches the friend on the whole-habitat route too (mp_staff_gate_aquarium_pieces, mp_staff_gate_aquarium), live solo 2026-12-05."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Open bug PHY-01 & 2-PC confirmation pending."
     ],
     "full": "Fences & habitat walls (0x22 k=\"fence\", open walls + session habitats)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Premade game-DB blueprints sent whole — incl. rotated habitats, aviaries & unifor...",
     "state": "Live Solo",
     "kind": "b",
     "pct": 92,
     "note": "Fixes aviary duplication/net bugs; P1-B rotated scenery premade (mp_rotated_premade: 711 parts, worst miss 0.0 cm) passed live solo",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Fixes aviary duplication/net bugs.",
      "P1-B rotated scenery premade (mp_rotated_premade: 711 parts, worst miss 0.0 cm) passed live solo.",
      "Phase 2B (BLD-09, BLD-10, BLD-11): matches vanilla CompositeAlignmentType_HabitatGate on habitat premades + dcx/dcy/dcz control-box check, captures/applies uniform sc & sender flatten flag fl, relaxes terrain collision flags + post-preview SetTransform + bTerrainEditFailed fallback, and expands OpenPremade to 35 m min half-extent for habitats so outer rocks/perches never leak (mirror_place cold PASS: mp_rotated_aviary_premade ID 11104 164/164 parts worstMissCm=0.4, mp_scaled_premade ID 121 22/22 parts worstMissCm=0.0 scDiff=0.000)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC check."
     ],
     "full": "Premade game-DB blueprints sent whole (0x20 k=\"bp\") — incl. rotated habitats, aviaries & uniform scaling",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Recent building speed & fidelity upgrades",
     "state": "Live Solo (partial)",
     "kind": "o",
     "pct": 80,
     "note": "Passing unit + 4-peer E2E offline; live solo 2026-12-06: five parts in one multi-part RequestUndoOperation travel as one pb packet and all land (build_water...",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passing unit + 4-peer E2E offline.",
      "Live solo 2026-12-06: five parts in one multi-part RequestUndoOperation travel as one pb packet and all land (build_water bw_part_batch), a recoloured part's flexicolours match exactly on the mirror (bw_flexi_edit), a moved 688-part group travels as one gmove and the copy is moved, not re-created, within 1 cm (mirror_place mp_group_move), the partner deleting 4 parts plus 3 close pairs in one go applies as one remote delete batch in about 1 s (bw_delete_batch.",
      "Fixed 2026-12-06: deletes carrying one place took the same part twice, and that destroy never finished its preview, stalling the editor 30 s)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Gmove drift adjust, OBB shift, lazy snapshots & tLive scan still offline only.",
      "Needs 2-PC."
     ],
     "full": "Recent building speed & fidelity upgrades (k=\"pb\" batching, k=\"gmove\" transform move, loose-part flexicolours fc, pre-commit OBB shift, lazy group snapshots, gated breadcrumb stalls, tLive fast scan)",
     "fullstate": "Live Solo (partial)"
    },
    {
     "feature": "Per-player Undo / Redo (Ctrl+Z/Ctrl+Y) — groups, loose parts, paths, water, fence...",
     "state": "Live Solo + Offline",
     "kind": "b",
     "pct": 65,
     "note": "Core & paths passed solo; G2 (0.5.1): terrain brush undo refills the edit on host and mirror to 1-3 cm (mp_terrain_undo, solo; 2-PC guest undo NOT verified)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Core & paths passed solo.",
      "G2 (0.5.1): terrain brush undo refills the edit on host and mirror to 1-3 cm (mp_terrain_undo, solo.",
      "Own lake Ctrl+Z then Ctrl+Y removes and restores it on host and mirror with no echo (build_water bw_water_undo, live solo 2026-12-06).",
      "A staff gate added to a partner-built ring (it becomes an aquarium and fills) Ctrl+Z then Ctrl+Y removes and restores gate and water on both sides with no echo (mirror_place mp_fence_undo, live solo 2026-12-06.",
      "Fixed: partner fences are the before-state, the aquarium fill is part of the gate's undo step, fence applies mute their own wall changes from the start, partner-formed habitats no longer join the player's next fence send)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "2-PC guest undo NOT verified).",
      "Open bug (live solo FAIL 2026-12-06, deferred past 2-PC): a terrain shape stamp cannot be undone once the partner applied anything (\"the partner built since\") and its undo never reaches the friend.",
      "Slot pinning & partner conflict blocking offline only."
     ],
     "full": "Per-player Undo / Redo (Ctrl+Z/Ctrl+Y) — groups, loose parts, paths, water, fences, terrain, slot pinning & partner-edit conflict blocking",
     "fullstate": "Mixed (Live Solo + Offline)"
    },
    {
     "feature": "Live partner build-intent ghost ring & [Tool] label",
     "state": "Offline Only",
     "kind": "s",
     "pct": 65,
     "note": "Coded & unit-tested; NOT verified in game / 2-PC",
     "done": [
      "Passes offline unit / E2E tests.",
      "Coded & unit-tested."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Verify in the live game (not verified in game yet).",
      "NOT verified in game / 2-PC."
     ],
     "full": "Live partner build-intent ghost ring & [Tool] label (0x13 k=\"bintent\")",
     "fullstate": "Offline Only"
    },
    {
     "feature": "Dynamic physics / enrichment object sync (IMP-01)",
     "state": "Live Solo",
     "kind": "b",
     "pct": 82,
     "note": "physics_sync PASS solo (spawn, roster, interp, lease); G4: after a host hit the guest re-seats its own body at the settled synced pose (no ghost duplicate, handle...",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "physics_sync PASS solo (spawn, roster, interp, lease).",
      "G4: after a host hit the guest re-seats its own body at the settled synced pose (no ghost duplicate, handle identity).",
      "Players kick toys like vanilla (walker's FirstPersonCollider claims the lease, host re-seats its body where the lease owner left it) (ps_hit, ps_hit_one_instance, ps_guest_kicks_toy)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "P0 fix 2026-12-05: guests use their real bridge slot (slot 2 verified solo: claims, streams phys_pose, host accepts), host poses never overwrite a kicked toy while the claim is pending/held (no launch), re-seat waits until the walker's collider is off the old body, a still-creeping toy (<10 cm moves) no longer blocks the guest re-seat (the plan's old ~25% flake), [PhysicsSync] claim/lease/re-seat lines now reach diag.log.",
      "2026-12-05 (offline only, NOT verified in game): a re-seat waiting on a parked walker drops the new body after 3 s (no permanent double body), a claim that lapses unanswered glides back to the host pose over 0.35 s instead of snapping.",
      "Real 2-PC needs checking."
     ],
     "full": "Dynamic physics / enrichment object sync (IMP-01)",
     "fullstate": "Live Solo"
    }
   ]
  },
  {
   "num": "04",
   "title": "Economy, Simulation, Research & Career",
   "rows": [
    {
     "feature": "Host cash ledger overwrite",
     "state": "Live Solo",
     "kind": "b",
     "pct": 95,
     "note": "Verified live ($8 float32 steps at $100M); needs 2-PC check on purchases",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Verified live ($8 float32 steps at $100M)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC check on purchases."
     ],
     "full": "Host cash ledger overwrite (0x11)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Career mode objective & cutscene sync",
     "state": "Live Solo / 2-PC (prior)",
     "kind": "b",
     "pct": 85,
     "note": "Worked in v0.4 2-PC; Phase 1 (CAR-01) adds 3 s post-load grace in CareerSync, nil guard in VisitorSync.ApplyCap, and 2.5 m animal proximity guard in PhysicsSync...",
     "done": [
      "Worked in an earlier 2-PC build (v0.4).",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Worked in v0.4 2-PC.",
      "Phase 1 (CAR-01) adds 3 s post-load grace in CareerSync, nil guard in VisitorSync.ApplyCap, and 2.5 m animal proximity guard in PhysicsSync (animal_career 5/5, visitor_sync_career 9/9, physics_sync 10/10 PASS solo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC Career join re-check & ANI-05 Career shelters)."
     ],
     "full": "Career mode objective & cutscene sync (pz2coop.careersync.lua, CAR-01)",
     "fullstate": "Live Solo / 2-PC (prior)"
    },
    {
     "feature": "Pause & game speed sync (SIM-02)",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 80,
     "note": "Host side live; guest side offline-only, needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Host side live."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Guest side offline-only, needs 2-PC."
     ],
     "full": "Pause & game speed sync (both directions, host authoritative) (SIM-02)",
     "fullstate": "Live Solo / Offline"
    },
    {
     "feature": "Park Reputation overlay (SIM-03)",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 80,
     "note": "Host overlay live; guest side offline-only, needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Host overlay live."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Guest side offline-only, needs 2-PC."
     ],
     "full": "Park Reputation overlay (SIM-03)",
     "fullstate": "Live Solo / Offline"
    },
    {
     "feature": "Apparent Time-of-Day lighting sync (SIM-01)",
     "state": "Live Solo",
     "kind": "b",
     "pct": 75,
     "note": "Lighting synced live; no sim-clock setter, so guest HUD clock can still differ",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Lighting synced live."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "No sim-clock setter, so guest HUD clock can still differ."
     ],
     "full": "Apparent Time-of-Day lighting sync (SIM-01)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Research tier unlocks",
     "state": "Offline Only",
     "kind": "s",
     "pct": 70,
     "note": "Needs live & 2-PC verification",
     "done": [
      "Passes offline unit / E2E tests."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Verify in the live game (not verified in game yet).",
      "Needs live & 2-PC verification."
     ],
     "full": "Research tier unlocks (0x30, pz2coop.researchsync.lua)",
     "fullstate": "Offline Only"
    },
    {
     "feature": "Park open/closed & guest spawner open toggles",
     "state": "Live Solo",
     "kind": "b",
     "pct": 80,
     "note": "Host & Builders toggle, Guests read-only (own toggle undone); sent on change only, spawner found by position; the join save already keeps both states (live probe)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Host & Builders toggle, Guests read-only (own toggle undone).",
      "Sent on change only, spawner found by position.",
      "The join save already keeps both states (live probe).",
      "coop_ui cu_park_open_* + mirror_place mp_spawner_toggle PASS solo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC."
     ],
     "full": "Park open/closed & guest spawner open toggles (0x30, pz2coop.opensync.lua)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Conservation Credits overwrite",
     "state": "Blocked / Planned",
     "kind": "o",
     "pct": 0,
     "note": "No engine setter exists (tWorldAPIs.money only has ModifyCash)",
     "done": [],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "No engine setter exists (tWorldAPIs.money only has ModifyCash)."
     ],
     "full": "Conservation Credits overwrite",
     "fullstate": "Blocked / Planned"
    }
   ]
  },
  {
   "num": "05",
   "title": "Animals, Staff & Visitors",
   "rows": [
    {
     "feature": "Staff & habitat animal live movement mirror",
     "state": "Live 2-PC + Offline",
     "kind": "w",
     "pct": 85,
     "note": "Beta 0.5 2-PC verified: all NPCs & animal positions sync accurately; recent distance-tiered 0x31, compact staff rows & wake-cap upgrades are offline only",
     "done": [
      "Verified between two real Steam PCs.",
      "Passes offline unit / E2E tests.",
      "Beta 0.5 2-PC verified: all NPCs & animal positions sync accurately.",
      "mob_sync_career live solo 8/8 PASS (2026-12-07, Career zoo CAREER_0_Career_Zoo_01_01: the test zoo has no animals or staff).",
      "Park-shutdown tEnvironment nil error on leave fixed (offline test.",
      "Shutdown path itself only seen in 2-PC)."
     ],
     "left": [
      "Recent distance-tiered 0x31, compact staff rows & wake-cap upgrades are offline only."
     ],
     "full": "Staff & habitat animal live movement mirror (0x30/0x31, pz2coop.mobsync.lua)",
     "fullstate": "Live 2-PC + Offline upgrades"
    },
    {
     "feature": "Park visitor crowd mirror",
     "state": "Live 2-PC + Offline",
     "kind": "w",
     "pct": 85,
     "note": "Beta 0.5 2-PC verified: NPCs sync accurately; recent time-sliced scans, close-range priority & shop-entry hot-swap upgrades are offline only",
     "done": [
      "Verified between two real Steam PCs.",
      "Passes offline unit / E2E tests.",
      "Beta 0.5 2-PC verified: NPCs sync accurately.",
      "P1-C: a friend's guest spawner arrives as an open spawn point (mirror_place mp_guest_spawner PASS).",
      "Known limits (Rule 7): vanilla Lua has no visitor-spawn call, so the guest shows only visitors its own sim spawned (stand-ins by age+gender).",
      "Per-guest clothing/avatar is native-only (only the climate-wide guests:SetOutfit), so stand-ins wear their own outfits.",
      "visitor_sync_career loads CAREER_0_Career_Zoo_01_01 (1,129 visitors.",
      "The test zoo gets none): 9/9 PASS 2026-12-07 (200 shown, 2.11 ms/frame = 10.5 us each.",
      "vs_cost budget is now 12 us per shown visitor, user-approved: the old 2.0 ms total came from a small zoo at 1.4 ms).",
      "Swap pool rebuilt every 5 s instead of 0.5 s, one engine call less per shown visitor."
     ],
     "left": [
      "Recent time-sliced scans, close-range priority & shop-entry hot-swap upgrades are offline only."
     ],
     "full": "Park visitor crowd mirror (0x30/0x31, pz2coop.visitorsync.lua, 120 m / 200 peeps)",
     "fullstate": "Live 2-PC + Offline upgrades"
    },
    {
     "feature": "Exhibit & habitat animal add / remove / contraceptives (ANI-01/ANI-02)",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 75,
     "note": "Career habitat/aquarium add live solo; crate-loop fix (ANI-02) offline-only; needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Career habitat/aquarium add live solo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Crate-loop fix (ANI-02) offline-only.",
      "Needs 2-PC."
     ],
     "full": "Exhibit & habitat animal add / remove / contraceptives (ANI-01/ANI-02)",
     "fullstate": "Live Solo / Offline"
    },
    {
     "feature": "Staff hire / fire sync",
     "state": "Live Solo",
     "kind": "b",
     "pct": 88,
     "note": "BUG-02 hardened & verified live solo (animal_staff 6/6 PASS: as_staff_hire_hardening, hire & fire)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Phase 1 (NPC-02) fixes StaffPlacement preview-ghost duplicate hires & filters uncommitted preview ghosts out of MobSync.ListStaff() (animal_staff 6/6, mob_sync_career 8/8 PASS solo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "BUG-02 hardened & verified live solo (animal_staff 6/6 PASS: as_staff_hire_hardening, hire & fire).",
      "Needs 2-PC confirmation).",
      "Relocating staff & patrol zones not synced."
     ],
     "full": "Staff hire / fire sync (NPC-01, NPC-02, pz2coop.staffsync.lua)",
     "fullstate": "Live Solo"
    }
   ]
  },
  {
   "num": "06",
   "title": "Social, Avatars, Interactions & Vehicles",
   "rows": [
    {
     "feature": "Radial Emote Wheel",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 100,
     "note": "Verified on both screens (Social & Reactions pages active; Props page hidden while held props are disabled)",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified on both screens (Social & Reactions pages active.",
      "Props page hidden while held props are disabled)."
     ],
     "left": [],
     "full": "Radial Emote Wheel (B / 0x12 k=\"action\")",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Third-person explore on foot, animated avatars & overhead name tags",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 96,
     "note": "Explore/Guest mode & avatars work 2-PC; BUG-06 name-tag flicker & hover-exit tooltip cleanup verified live solo (avatar_ui PASS)",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Explore/Guest mode & avatars work 2-PC.",
      "P1-C + Phase 3A (AVA-03, AVA-05): PushLabels recovers deterministically after widget rebuilds, UI mode changes, avatar rebuilds, or 1 s heartbeat (guest_resync gr_nametag_after_resync/gr_nametag_context_rebuild, avatar_ui label_atlas_keeps_player_tag/widget_label_mux_no_flicker, players pl_label_per_player/pl_crowd_12p PASS).",
      "Unified htags host Hide name tags for everyone, initial walk speed (AVA-04), and host-authoritative On-foot step height (FEAT-01, 0.20 m–1.00 m, default 0.32 m) sync via HandshakeHello + base + hostflags (label_host_hide_all, walk_speed_from_host, gr_base_flags PASS solo."
     ],
     "left": [
      "BUG-06 name-tag flicker & hover-exit tooltip cleanup verified live solo (avatar_ui PASS).",
      "2-PC check pending)."
     ],
     "full": "Third-person explore on foot, animated avatars & overhead name tags (AVA-03, AVA-04, AVA-05, FEAT-01)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "World interactions",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 75,
     "note": "Doors, facility doors & vines passed avatar_ui solo (shop/vending/bin prop pickups disabled with held props); needs 2-PC verification",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Doors, facility doors & vines passed avatar_ui solo (shop/vending/bin prop pickups disabled with held props)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC verification."
     ],
     "full": "World interactions (photo boards, doors/gates)",
     "fullstate": "Live Solo / Offline"
    },
    {
     "feature": "4-seat Research Vehicles",
     "state": "Live Solo / 2-PC",
     "kind": "b",
     "pct": 93,
     "note": "IMP-04 unlimited outposts & multi-vehicle sync verified live solo (vehicle_coop PASS: veh_unlimited_outposts, veh_multi_no_crosstalk, veh_passenger_exit_tracks)",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Guest-gate auto-open, wall bounds & native CarPhysics 2x speed multiplier verified live solo (vehicle_bounds PASS).",
      "G3 the driven car stops at the park border (invisible border capsules, vb_world_border) and drives through staff and guests (chassis ghosts while a Character body is near and the path holds nothing solid.",
      "vb_npc_staff, and veh_npc_guest in vehicle_coop with a real walking visitor) and animals (vb_npc_animal.",
      "The car already passed animals before G3), live solo 2026-12-04.",
      "A guest beside a railing or other solid still stops the car.",
      "C5 passenger cabin camera re-placed after pose smoothing in the same tick (veh_camera_follows_fast_turn drift 0.000 m at 12 m/s, r = 15 m) and the host's vehicle speed multiplier re-sent every 1 s and on change (veh_live_speed_multiplier), rotated outpost placed by the other player routes poses by vid (veh_place_rotated_outpost.",
      "No placement bug reproduced), live solo 2026-12-04.",
      "P1-A a friend's Research Outpost on the undo-free remote route commits on the first try (the commit check asks api.undo, where the unlimited-outposts override lives, since the engine table is read-only.",
      "Before: refused for bMultipleOutposts, previewed/cancelled 3 times, then a resync request) and a placement preview's buggy is no longer registered as a vehicle (veh_outpost_raw_commit, veh_no_preview_vid), live solo 2026-12-05, 2-PC recheck open.",
      "Vehicle-vs-vehicle collision (VEH-07) remains a known engine limitation / post-1.0 item: Cobra's api.physics & tWorld.vehicles expose no force/impulse/dynamic-body APIs, and stepping a kinematic \"Building\" proxy via 20 Hz SetTransform into a dynamic vehicle creates infinite-mass Havok penetration impulses that launch/flip cars (risking VEH-01/vehicle_bounds instability).",
      "#4: outside Career (and Career wild areas) the vehicle compass / outpost radar stays off while driving and Explore's compass is back on after exit (vehicle_coop veh_compass_hidden_sandbox, veh_compass_restored_on_exit, live solo).",
      "Open 2-PC checks: VEH-01, VEH-03, VEH-04, VEH-05, VEH-06, VEH-08."
     ],
     "left": [
      "IMP-04 unlimited outposts & multi-vehicle sync verified live solo (vehicle_coop PASS: veh_unlimited_outposts, veh_multi_no_crosstalk, veh_passenger_exit_tracks).",
      "Phase 2C (VEH-05, VEH-06, VEH-08, VEH-07 gate, cold live solo 2026-12-08): moved-outpost VehicleSpawnPoint re-keying, bounded zero-ID nearest-unclaimed spatial fallback (<=15 m) & pending 0x12 seat replay (VEH-05), per-vehicle SeatDriver rig ownership + immediate tFriendBody hide eliminating duplicate solo drivers across multi-outpost parks (VEH-06, veh_solo_driver_no_dup: visCount=1, bodyHidden=true, offsetMoved=2.50m, restoredOnExit=true PASS), and ThirdPersonVehicleCamera.Advance drift-velocity clamping + speed-scaled yaw/vertical stiffness (VEH-08, veh_drift_cam_bounds: maxCamDist=6.47m, yawLag=0.36rad, 1P=true, 3P=true PASS).",
      "Guest pass-through (veh_npc_guest) moved to the opt-in plan vehicle_guest_npc, deferred pending a populated test zoo or 2-PC check (the Taiga test zoo has no visitors).",
      "Engine sound for the friend's car (VEH-04) stays open: vanilla Lua has no engine speed/RPM audio input."
     ],
     "full": "4-seat Research Vehicles (0x12/0x13, pz2coop.vehicles.lua)",
     "fullstate": "Live Solo / 2-PC"
    },
    {
     "feature": "World seating",
     "state": "Live Solo (partial)",
     "kind": "o",
     "pct": 80,
     "note": "BUG-05 mirrored-NPC occupancy fix verified live solo (seat_occ_player_blocks, seat_occ_npc_blocks, seat_occ_mirrored_visuals PASS)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Phase 3A (AVA-07) fixes stand-up rubberband via atomic Presence.CompleteSeatExit camera/follow handoff, seated WASD suppression, 0.30 s Flag_Prop exit grace, 1P eye-forward fade, and smooth remote stand-up interpolation (test_actions/test_presence + cold live players pl_seat_one_player PASS)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "BUG-05 mirrored-NPC occupancy fix verified live solo (seat_occ_player_blocks, seat_occ_npc_blocks, seat_occ_mirrored_visuals PASS).",
      "2026-12-07 (offline only, NOT verified in game): a seat covered by another object's collider is skipped in Explore.",
      "Remaining seats plan pose/stage checks & 2-PC confirmation pending."
     ],
     "full": "World seating (benches, picnic/restaurant tables, animal talk bleachers, chairs + NPC/player occupancy — pz2coop.seats.lua)",
     "fullstate": "Live Solo (partial)"
    },
    {
     "feature": "Held props, shop/vending pickups & trash-bin tossing",
     "state": "Deferred / Disabled",
     "kind": "o",
     "pct": 40,
     "note": "Disabled in active build (c_bPropsEnabled = false, PROPS_ENABLED = false; verified live solo via avatar_ui prop_disabled_clean)",
     "done": [
      "Disabled in active build (c_bPropsEnabled = false, PROPS_ENABLED = false.",
      "Verified live solo via avatar_ui prop_disabled_clean).",
      "Hold/grab/toss code & umbrella-tree matcher fix kept in repo to revisit post-1.0."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut."
     ],
     "full": "Held props, shop/vending pickups & trash-bin tossing",
     "fullstate": "Deferred / Disabled"
    },
    {
     "feature": "Host dragging walking Guests (IMP-03)",
     "state": "Live Solo",
     "kind": "b",
     "pct": 85,
     "note": "Host drag-to-relocate with Explore placement ring & walkable ground snap passes live solo (players: pl_guest_relocate spoof blocked, host drag lands 0.01 m off)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Host drag-to-relocate with Explore placement ring & walkable ground snap passes live solo (players: pl_guest_relocate spoof blocked, host drag lands 0.01 m off)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC check."
     ],
     "full": "Host dragging walking Guests (IMP-03)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Native CPU IKHeadLook / IKFootPlant",
     "state": "Planned",
     "kind": "o",
     "pct": 0,
     "note": "Post-1.0 stretch goal",
     "done": [],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Post-1.0 stretch goal."
     ],
     "full": "Native CPU IKHeadLook / IKFootPlant",
     "fullstate": "Planned"
    }
   ]
  },
  {
   "num": "07",
   "title": "Multi-Player (3–4 Players) & Anti-Drift",
   "rows": [
    {
     "feature": "Multi-slot player table",
     "state": "Live Solo",
     "kind": "b",
     "pct": 80,
     "note": "Tested with synthetic players solo; release cap intentionally stays 2 players for v1.0",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Tested with synthetic players solo.",
      "Release cap intentionally stays 2 players for v1.0."
     ],
     "left": [
      "Confirm between two real Steam PCs."
     ],
     "full": "Multi-slot player table (pz2coop.presence.lua / pz2coop.vehicles.lua)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Conflict detection & host repair",
     "state": "Offline Only",
     "kind": "s",
     "pct": 76,
     "note": "Steps 1–3 done offline + water/gmove extensions; G1 fix: host repairs (rp = 1) no longer count as edits",
     "done": [
      "Passes offline unit / E2E tests.",
      "Steps 1–3 done offline + water/gmove extensions.",
      "G1 fix: host repairs (rp = 1) no longer count as edits.",
      "Phase 2B (BLD-05): fixed gmove with mv short-circuit in OnEdit and passed group size/member count (ex/ey/ez/m) in RemoveMoved/SendGroupMove (test_drift_conflict PASS)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Verify in the live game (not verified in game yet).",
      "Needs 2-PC proof."
     ],
     "full": "Conflict detection & host repair (pz2coop.conflictsync.lua)",
     "fullstate": "Offline Only"
    },
    {
     "feature": "Periodic zoo drift checker",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 70,
     "note": "Needs 2-PC + 30-min false-alarm check",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC + 30-min false-alarm check."
     ],
     "full": "Periodic zoo drift checker (pz2coop.driftsync.lua)",
     "fullstate": "Live Solo (cost) / Offline"
    },
    {
     "feature": "Raising lobby cap to 3–4 players (post-1.0 roadmap)",
     "state": "Deferred / Post-1.0",
     "kind": "o",
     "pct": 45,
     "note": "Build flag exists (--players 4); make_installer.py locks v1.0 release to 2 players",
     "done": [
      "Build flag exists (--players 4).",
      "make_installer.py locks v1.0 release to 2 players."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut."
     ],
     "full": "Raising lobby cap to 3–4 players (post-1.0 roadmap)",
     "fullstate": "Deferred / Post-1.0"
    }
   ]
  }
 ]
};
