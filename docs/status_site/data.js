window.STATUS={
 "date": "2026-12-09",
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
     "pct": 97,
     "note": "Built on player's PC from PZ2CoopUI.template + anchor patches; v0.6.1 2-PC confirmed Steam invite opens Join UI on main menu (NET-02) & Report Bug UI in settings",
     "done": [
      "Verified between two real Steam PCs.",
      "Built on player's PC from PZ2CoopUI.template + anchor patches.",
      "V0.6.1 2-PC confirmed Steam invite opens Join UI on main menu (NET-02) & Report Bug UI in settings.",
      "UI-03, NET-07, and NET-08 fixes coded & solo-verified (ui_overlay.cpp integrity check + auto-rebuild on corrupt/0-byte OVL, RequestLobbyData/LobbyDataUpdate_t stale-lobby pruning + SteamAPI_Shutdown hook, main-thread-only early Steam init.",
      "pz2coop_selftest, test_ui_overlay, coop_ui/session_ledger/join_hold PASS.",
      "Awaiting 2-PC confirmation)."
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
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 100,
     "note": "All 9 security/code boxes checked in RELEASE_CHECKLIST.md",
     "done": [
      "Verified between two real Steam PCs.",
      "All 9 security/code boxes checked in RELEASE_CHECKLIST.md.",
      "V0.6.1 2-PC verified diag.log appears on friend PC (LOG-01) and Report Bug UI appears in settings (%LOCALAPPDATA%\\PZ2Coop\\logs fallback, 5 MB/50 MB caps, C++ VEH + re-armed SEH CRASH-01 + Lua error reports, privacy scrubber, zero auto-telemetry)."
     ],
     "left": [],
     "full": "Release hardening (strip dev IPC/WS/hooks, fixed rx_* paths, AppID 3219030, local crash logging)",
     "fullstate": "Live 2-PC"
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
     "pct": 98,
     "note": "Room-code, Join Friends, and Steam invite opening Join UI on main menu (NET-02) verified in v0.6.1 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Room-code, Join Friends, and Steam invite opening Join UI on main menu (NET-02) verified in v0.6.1 2-PC.",
      "NET-07 stale-lobby pruning (RequestLobbyData + LobbyDataUpdate_t, pz2coop_closed, SteamAPI_Shutdown teardown, abandoned-lobby guard) coded & solo-verified (pz2coop_selftest, test_ui_js, coop_ui/session_ledger PASS.",
      "Awaiting 2-PC quit/Alt+F4 check)."
     ],
     "left": [],
     "full": "Lobby hosting, room codes (PZ-xxxxxx), UI join",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Host returns to main menu / host quits cleanly",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 94,
     "note": "Verified in Beta 0.5 2-PC; IMP-05 Start Screen disconnect reason banner & P0-3 modal dismiss coded",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Verified in Beta 0.5 2-PC.",
      "Phase 1+2A (NET-03) clears stale park state/handler in Deactivate().",
      "NET-06 coded & solo-verified: in-zoo hub transitions (Trade Center / Animal Market / Research / Conservation Map) no longer emit host_left_world, clear bGuestWorld, or resend a full baseline on return, while genuine Return to Main Menu still cleans up (test_bridge + cold live session_ledger sl_hub_no_kick / coop_ui / join_hold PASS.",
      "Awaiting 2-PC Trade Center & rejoin check)."
     ],
     "left": [
      "IMP-05 Start Screen disconnect reason banner & P0-3 modal dismiss coded."
     ],
     "full": "Host returns to main menu / host quits cleanly (NET-01, NET-03, NET-06)",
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
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 94,
     "note": "v0.6.1 2-PC verified Resync Zoo UI (UI-02) works cleanly for friend",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "V0.6.1 2-PC verified Resync Zoo UI (UI-02) works cleanly for friend."
     ],
     "left": [
      "BUG-04 Host join progress, G5 guest Resync button, and Phase 2A (ANI-02) resync queue isolation pass live solo (join_hold/guest_resync/coop_ui PASS).",
      "Mismatch & habitat animal Resync check pending."
     ],
     "full": "Join step progress, 0x01 mode/version mismatch, Host Resync Zoo & Guest Resync zoo",
     "fullstate": "Live 2-PC / Solo"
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
     "note": "Verified in Beta 0.5 & v0.6.1 2-PC: Jump to Friend, Walk-Beside, and Hold R teleport to nearest path (AVA-06) all confirmed working 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in Beta 0.5 & v0.6.1 2-PC: Jump to Friend, Walk-Beside, and Hold R teleport to nearest path (AVA-06) all confirmed working 2-PC."
     ],
     "left": [],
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
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 98,
     "note": "v0.6.1 2-PC verified: live Builder->Guest demotion, Guest no-fly lock, Ban & Unban, and demoted Steam friend staying Guest across ban/unban/rejoin (NET-04)",
     "done": [
      "Verified between two real Steam PCs.",
      "V0.6.1 2-PC verified: live Builder->Guest demotion, Guest no-fly lock, Ban & Unban, and demoted Steam friend staying Guest across ban/unban/rejoin (NET-04)."
     ],
     "left": [
      "MaxBuilders handoff offline only."
     ],
     "full": "Roles (Builder / Guest), Steam-friend auto-Builder, Kick / Ban / Unban",
     "fullstate": "Live 2-PC"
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
     "pct": 92,
     "note": "Basic terrain sync works 2-PC & blue outline cleared (mp_terrain_outline)",
     "done": [
      "Verified between two real Steam PCs.",
      "Basic terrain sync works 2-PC & blue outline cleared (mp_terrain_outline).",
      "TER-02 coded & solo-verified (pauses remote terrain via BuildSync.IsLocalBuildBusy() while local placement/preview/commit is active — build_queue bq_terrain_during_preview PASS).",
      "PERF-03 coded & solo-verified (sender/receiver dab coalescing, SampleBrushPre raycast optimization, 0.45 s commit cadence cap & up to 128 dabs/CommitChangeListSync — test_terrainsync + cold live mirror_place mp_terrain_burst_perf PASS 48 dabs/12 pkts -> 4 commits, avgMs=17.4 maxMs=19.3).",
      "Awaiting 2-PC check for TER-02 & 30 s simultaneous sculpting (PERF-03)."
     ],
     "left": [],
     "full": "Terrain brush strokes (0x23)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Paths: draw / extend / move / demolish + ground height/action (tg/ta)",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 94,
     "note": "Verified in Beta 0.5 2-PC & mirror_place 29/29 cold solo (BLD-08)",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Verified in Beta 0.5 2-PC & mirror_place 29/29 cold solo (BLD-08).",
      "BLD-15 sloped path move continuity (ConsistentPathDy by0/by1 seam guard, PathRetryActions bMalformedPathPart[_Tunnel] fallback, receiver Y-band query, IsValidRegion/dedup crash guard) coded & cold solo-verified (mp_sloped_path_move PASS own=9 mir=9 worstDyCm=0.0 worstDzCm=0.0 shiftCm=150.",
      "Awaiting 2-PC sloped move confirmation)."
     ],
     "left": [],
     "full": "Paths: draw / extend / move / demolish + ground height/action (tg/ta)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Building groups, floors, walls & blueprints",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 91,
     "note": "Core works in 2-PC; BLD-13 non-DLC guard (api.content.GetUnownedMask pre-load dlc tag + moveObject:GetRequiredDLC() + 15 s ready timeout) & BLD-14 concurrent build...",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Core works in 2-PC.",
      "BLD-13 non-DLC guard (api.content.GetUnownedMask pre-load dlc tag + moveObject:GetRequiredDLC() + 15 s ready timeout) & BLD-14 concurrent build guards (live PlacementPartExists re-check on delete, brush/commit-token deferral, RemoveMoved rp=1) coded & cold solo-verified (build_queue bq_dlc_guard / mirror_place / build_water PASS).",
      "BLD-05/BLD-09/BLD-13/BLD-14 awaiting 2-PC re-check."
     ],
     "left": [],
     "full": "Building groups, floors, walls & blueprints (place / move / scale / delete, 0 cm drift)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Single scenery pieces",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 92,
     "note": "Works in 2-PC (sign text sync verified 2-PC in v0.6.1); BLD-13 non-DLC part/batch entitlement guard & BLD-14 stale-part delete + brush-contention deferral coded &...",
     "done": [
      "Verified between two real Steam PCs.",
      "Works in 2-PC (sign text sync verified 2-PC in v0.6.1).",
      "BLD-13 non-DLC part/batch entitlement guard & BLD-14 stale-part delete + brush-contention deferral coded & cold solo-verified (build_queue bq_dlc_guard, build_water PASS.",
      "Awaiting 2-PC re-check)."
     ],
     "left": [],
     "full": "Single scenery pieces (place / delete / rotation, incl. while walking)",
     "fullstate": "Live 2-PC"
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
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 92,
     "note": "Sign text verified 2-PC (v0.6.1); remaining pieces passed build_water solo",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Sign text verified 2-PC (v0.6.1).",
      "Remaining pieces passed build_water solo.",
      "BLD-14 concurrent decoration build/delete guards coded & solo-verified (awaiting 2-PC spam check)."
     ],
     "left": [],
     "full": "Part scale, custom screens, sign text, decorations, shops, water filters",
     "fullstate": "Live 2-PC / Solo"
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
     "pct": 84,
     "note": "Passes mirror_place & fences_water solo; BLD-16 Null barrier sync (NormalizeBoundaryPiece bHabitatWall=true/skip nil flexi, panel height clamping, no forced terrain...",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes mirror_place & fences_water solo.",
      "BLD-16 Null barrier sync (NormalizeBoundaryPiece bHabitatWall=true/skip nil flexi, panel height clamping, no forced terrain mod on Null/demolish, forced LakesInLimbo retry on bDisruptsLakePlacement) coded & cold solo-verified (mp_null_barrier & fw_null_barrier PASS local=3/2 mirror=3/2 null=3/2 habWall=2.",
      "Awaiting 2-PC Guest -> Host confirmation).",
      "PHY-01 still open."
     ],
     "left": [
      "Confirm between two real Steam PCs."
     ],
     "full": "Fences & habitat walls (0x22 k=\"fence\", open walls, Null barriers + session habitats)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Premade game-DB blueprints sent whole — incl. rotated habitats, aviaries & unifor...",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 97,
     "note": "v0.6.1 2-PC verified: placing all habitats & aquariums for host and guest works cleanly with rotation (BLD-10, BLD-11)",
     "done": [
      "Verified between two real Steam PCs.",
      "V0.6.1 2-PC verified: placing all habitats & aquariums for host and guest works cleanly with rotation (BLD-10, BLD-11).",
      "Uniform scaling (BLD-09) passed mirror_place cold solo.",
      "BLD-13 non-DLC premade guard (GetBlueprintContentPack + moveObject:GetRequiredDLC()) coded & cold solo-verified (bq_dlc_guard PASS.",
      "Awaiting 2-PC non-DLC guest check)."
     ],
     "left": [],
     "full": "Premade game-DB blueprints sent whole (0x20 k=\"bp\") — incl. rotated habitats, aviaries & uniform scaling",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Recent building speed & fidelity upgrades",
     "state": "Live Solo",
     "kind": "b",
     "pct": 88,
     "note": "Passing unit + 4-peer E2E offline & cold live solo (bw_part_batch, bw_flexi_edit, mp_group_move, bw_delete_batch)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passing unit + 4-peer E2E offline & cold live solo (bw_part_batch, bw_flexi_edit, mp_group_move, bw_delete_batch).",
      "Phase 3B/4 (PERF-02): upgraded wire k=\"pb\" batches to 64 parts / 20 KB cap with brush-tool debounce (0.22 s) and receiver p/pb coalescing up to 256 parts per commit (with 16-part chunk fallback before 1-by-1) + summary batch logging (build_queue bq_part_burst_perf cold PASS: 120 parts / 4 pb pkts -> 1 place commit in 2.64 s, 1 delete commit in 0.20 s, max queue 4)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC confirmation."
     ],
     "full": "Recent building speed & fidelity upgrades (k=\"pb\" batching, k=\"gmove\" transform move, loose-part flexicolours fc, pre-commit OBB shift, lazy group snapshots, gated breadcrumb stalls, tLive fast scan)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Per-player Undo / Redo (Ctrl+Z/Ctrl+Y) — groups, loose parts, paths, scenery-set...",
     "state": "Live Solo + Offline",
     "kind": "b",
     "pct": 80,
     "note": "Core, paths, terrain (mp_terrain_undo), water (bw_water_undo), and fences (mp_fence_undo) passed solo",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Core, paths, terrain (mp_terrain_undo), water (bw_water_undo), and fences (mp_fence_undo) passed solo.",
      "Deferred (TER-01): terrain shape stamp undo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Phase 3B/4 (BLD-12): fixed fast Ctrl+Z flush-on-undo (FlushPendingForUndo), ReplayPath history preservation & post-commit/post-reseat send ordering (bSendAfter), and scenery-set / premade embedded path follow-up undo/redo via generalized BuildSync.JournalFollowUp (mirror_place cold PASS: mp_path_undo, mp_path_undo_editor, mp_scenery_set_path_undo sceneryRef=1->0->1 sceneryMir=1->0->1 undoChunks=0 redoChunks=14 gridMaxDeltaCm=0).",
      "Needs 2-PC confirmation."
     ],
     "full": "Per-player Undo / Redo (Ctrl+Z/Ctrl+Y) — groups, loose parts, paths, scenery-set paths, water, fences, terrain, slot pinning & partner-edit conflict blocking",
     "fullstate": "Live Solo + Offline"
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
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 90,
     "note": "v0.6.1 2-PC confirmed friend joins Career cleanly (CAR-01 join); Phase 1 post-load guards pass solo (animal_career/visitor_sync_career/physics_sync)",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "V0.6.1 2-PC confirmed friend joins Career cleanly (CAR-01 join).",
      "Phase 1 post-load guards pass solo (animal_career/visitor_sync_career/physics_sync)."
     ],
     "left": [
      "Monitor extended Career session stability & ANI-05."
     ],
     "full": "Career mode objective & cutscene sync (pz2coop.careersync.lua, CAR-01)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Pause & game speed sync (SIM-02)",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 95,
     "note": "Verified 2-PC (both Host and Builder pause/speed work)",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified 2-PC (both Host and Builder pause/speed work)."
     ],
     "left": [],
     "full": "Pause & game speed sync (both directions, host authoritative) (SIM-02)",
     "fullstate": "Live 2-PC"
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
     "feature": "Apparent Time-of-Day lighting & weather sync",
     "state": "Live Solo / Partial",
     "kind": "o",
     "pct": 60,
     "note": "Host lighting synced live (no sim-clock setter); v0.6.1 2-PC open bugs: Builder friend cannot change time (SIM-05), weather does not sync (SIM-04)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Host lighting synced live (no sim-clock setter).",
      "V0.6.1 2-PC open bugs: Builder friend cannot change time (SIM-05), weather does not sync (SIM-04)."
     ],
     "full": "Apparent Time-of-Day lighting & weather sync (SIM-01, SIM-04, SIM-05)",
     "fullstate": "Live Solo / Partial"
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
     "feature": "Exhibit & habitat animal add / remove / contraceptives",
     "state": "Live Solo / Partial",
     "kind": "o",
     "pct": 70,
     "note": "Career habitat/aquarium add live solo; v0.6.1 2-PC open bug (ANI-06): aquarium/DLC fish do not sync correctly",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Career habitat/aquarium add live solo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "V0.6.1 2-PC open bug (ANI-06): aquarium/DLC fish do not sync correctly.",
      "Crate-loop fix (ANI-02) needs 2-PC habitat Resync check."
     ],
     "full": "Exhibit & habitat animal add / remove / contraceptives (ANI-01, ANI-02, ANI-06)",
     "fullstate": "Live Solo / Partial"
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
     "state": "Live 2-PC / Partial",
     "kind": "o",
     "pct": 88,
     "note": "v0.6.1 2-PC verified: Explore/Guest mode, guest clothing sync, and Hold-R nearest path (AVA-06)",
     "done": [
      "Verified between two real Steam PCs.",
      "V0.6.1 2-PC verified: Explore/Guest mode, guest clothing sync, and Hold-R nearest path (AVA-06).",
      "AVA-04/AVA-05 awaiting 2-PC check."
     ],
     "left": [
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "V0.6.1 2-PC open bugs: name tags still inconsistent & Host cannot see guests' name tags (AVA-03, AVA-08), Step Height setting doesn't work in-game (FEAT-01)."
     ],
     "full": "Third-person explore on foot, animated avatars & overhead name tags (AVA-03, AVA-08, AVA-04, AVA-05, FEAT-01)",
     "fullstate": "Live 2-PC / Partial"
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
     "state": "Live 2-PC / Partial",
     "kind": "o",
     "pct": 85,
     "note": "v0.6.1 2-PC verified: vehicle drift (VEH-08) and single driver / no standing avatar (VEH-06, VEH-03)",
     "done": [
      "Verified between two real Steam PCs.",
      "V0.6.1 2-PC verified: vehicle drift (VEH-08) and single driver / no standing avatar (VEH-06, VEH-03).",
      "Post-release backlog: aquarium guest gates (VEH-12), vehicle-vs-vehicle collision (VEH-07)."
     ],
     "left": [
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "V0.6.1 2-PC open bugs: Host exit teleports vehicle to outpost on Guest (VEH-09), placing Research Outpost duplicates all cars from all outposts (VEH-10), racing speed mismatch where Host is slightly faster (VEH-11), VEH-01/VEH-04 open."
     ],
     "full": "4-seat Research Vehicles (0x12/0x13, pz2coop.vehicles.lua)",
     "fullstate": "Live 2-PC / Partial"
    },
    {
     "feature": "World seating",
     "state": "Live 2-PC / Partial",
     "kind": "o",
     "pct": 80,
     "note": "v0.6.1 2-PC verified: NPC-occupied seat blocking and smooth single-chair sit-down",
     "done": [
      "Verified between two real Steam PCs.",
      "V0.6.1 2-PC verified: NPC-occupied seat blocking and smooth single-chair sit-down."
     ],
     "left": [
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "V0.6.1 2-PC open bug (AVA-07): single-chair stand-up rubberbands, and benches rubberband on both sitting and standing."
     ],
     "full": "World seating (benches, picnic/restaurant tables, animal talk bleachers, chairs + NPC/player occupancy — pz2coop.seats.lua)",
     "fullstate": "Live 2-PC / Partial"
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
     "feature": "Periodic zoo drift checker & runtime perf (PERF-01)",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 85,
     "note": "Phase 3B/4 (PERF-01): skips truncated SphereQuery (>=4,096 hits) cells to stop false-positive storms, shrinks query radius to 26 m, caps 600 objs/cell, upgrades...",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Phase 3B/4 (PERF-01): skips truncated SphereQuery (>=4,096 hits) cells to stop false-positive storms, shrinks query radius to 26 m, caps 600 objs/cell, upgrades CompareLists to O(N+M) spatial-hash yielding, removes dead BuildSync SpatialDatabase probe (0 callbacks/s), adds O(1) nWatchMask early-out in RegionSync, auto-unregisters PZ2CoopManager probes after 10 samples, and removes idle PhysicsSync per-frame work (guest_resync gr_perf_budget cold PASS: spatialVol=0, driftUsPerFrame=0.4 us, driftTrunc=0)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC 10-min check."
     ],
     "full": "Periodic zoo drift checker (pz2coop.driftsync.lua) & runtime perf (PERF-01)",
     "fullstate": "Live Solo / Offline"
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
