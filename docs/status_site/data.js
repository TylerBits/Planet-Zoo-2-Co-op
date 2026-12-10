window.STATUS={
 "date": "2026-12-11",
 "code": "90–95",
 "ver": "70–75",
 "milestones": [
  "Finish remaining v0.6.1 fix pack (docs/plans/v0.6.1_fixes/README.md): Resolve open bugs in BUGS.md (VEH-09/10/11, AVA-07, FEAT-01, ANI-06, SIM-04/05).",
  "2-PC verification & cold release gate: Confirm PENDING_2PC.md items and RELEASE_CHECKLIST.md between two real Steam PCs, pass all required live plans cold (verify_gate.py), then build dist/PZ2Coop.zip.",
  "Nexus publish: page images and screenshots, VirusTotal scan, upload.",
  "Post-1.0: 3–4 player cap, held props, VEH-07/VEH-12, Conservation Credits (if API found), native IK head/foot."
 ],
 "bottom": "Core sync and Phase 1–4 fixes pass solo live plans; remaining work is the 5 remaining v0.6.1 fix-pack docs, one 2-PC confirmation pass, and Nexus page images.",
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
     "note": "NET-02 verified 2-PC; UI-03 post-crash rebuild & NET-07/NET-08 pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "NET-02 verified 2-PC."
     ],
     "left": [
      "UI-03 post-crash rebuild & NET-07/NET-08 pending 2-PC."
     ],
     "full": "Main-menu Join Friends & zero-Frontier UI patcher",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Main-menu update popup (Nexus)",
     "state": "Live Solo",
     "kind": "b",
     "pct": 90,
     "note": "Fetches GitHub latest.json live solo; popup layout needs user check",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Fetches GitHub latest.json live solo."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Popup layout needs user check."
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
     "note": "LOG-01 & Report Bug UI verified 2-PC; CRASH-01 VEH/SEH pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "LOG-01 & Report Bug UI verified 2-PC."
     ],
     "left": [
      "CRASH-01 VEH/SEH pending 2-PC."
     ],
     "full": "Release hardening (strip dev IPC/WS/hooks, fixed rx_* paths, AppID 3219030, local crash logging)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Steam P2P & LZ4 compression",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 95,
     "note": "g_steamMutex wraps callbacks; monitor rare steamclient64.dll AV in 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "g_steamMutex wraps callbacks."
     ],
     "left": [
      "Monitor rare steamclient64.dll AV in 2-PC."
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
     "note": "Room-code, Join Friends, and NET-02 invite verified 2-PC; NET-07 pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Room-code, Join Friends, and NET-02 invite verified 2-PC."
     ],
     "left": [
      "NET-07 pending 2-PC."
     ],
     "full": "Lobby hosting, room codes (PZ-xxxxxx), UI join",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Host returns to main menu / host quits cleanly",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 94,
     "note": "NET-03 rejoin verified 2-PC; NET-06 Trade Center hub guard solo-verified, pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "NET-03 rejoin verified 2-PC."
     ],
     "left": [
      "NET-06 Trade Center hub guard solo-verified, pending 2-PC."
     ],
     "full": "Host returns to main menu / host quits cleanly (NET-01, NET-03, NET-06)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Baseline save transfer & load on join",
     "state": "Live 2-PC / Offline",
     "kind": "w",
     "pct": 85,
     "note": "Save fence passes solo (join_hold); save_fail recovery offline only, needs 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Passes offline unit / E2E tests.",
      "Save fence passes solo (join_hold)."
     ],
     "left": [
      "save_fail recovery offline only, needs 2-PC."
     ],
     "full": "Baseline save transfer & load on join (0x02)",
     "fullstate": "Live 2-PC / Offline"
    },
    {
     "feature": "Join step progress, 0x01 mode/version mismatch, Host Resync Zoo & Guest Resync zoo",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 94,
     "note": "UI-02, Guest resync (ANI-02) verified 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "UI-02, Guest resync (ANI-02) verified 2-PC."
     ],
     "left": [],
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
     "note": "Jump to Friend, Walk-Beside, and Hold R (AVA-06) verified 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Jump to Friend, Walk-Beside, and Hold R (AVA-06) verified 2-PC."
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
     "note": "IMP-06 layout & UI-01 solo-verified, pending 2-PC; UI-04 re-invite button offline only",
     "done": [
      "Verified between two real Steam PCs."
     ],
     "left": [
      "IMP-06 layout & UI-01 solo-verified, pending 2-PC.",
      "UI-04 re-invite button offline only."
     ],
     "full": "Esc Co-op menu & Join HUD (src/ovl_ui/CoopMenu.js)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Streamer mode (hide/show room code) & persistent coop_prefs.txt",
     "state": "Live Solo",
     "kind": "b",
     "pct": 94,
     "note": "AVA-04/AVA-05 solo-verified (needs 2-PC); FEAT-01 open bug",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "AVA-04/AVA-05 solo-verified (needs 2-PC).",
      "FEAT-01 open bug."
     ],
     "full": "Streamer mode (hide/show room code) & persistent coop_prefs.txt",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Roles (Builder / Guest), Steam-friend auto-Builder, Kick / Ban / Unban",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 98,
     "note": "Roles, Ban/Unban & NET-04 verified 2-PC; maxBuilders handoff offline only",
     "done": [
      "Verified between two real Steam PCs.",
      "Roles, Ban/Unban & NET-04 verified 2-PC."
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
     "note": "Gamepad focus works; auto-scroll (scrollFocusedIntoView) offline only, needs eye-check",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Gamepad focus works."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Auto-scroll (scrollFocusedIntoView) offline only, needs eye-check."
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
     "note": "Basic sync 2-PC; TER-02 crash guard & PERF-03 coalescing pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Basic sync 2-PC."
     ],
     "left": [
      "TER-02 crash guard & PERF-03 coalescing pending 2-PC."
     ],
     "full": "Terrain brush strokes (0x23)",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Paths: draw / extend / move / demolish + ground height/action (tg/ta)",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 94,
     "note": "Path sync 2-PC, no crashes; BLD-08 & BLD-15 sloped path move solo-verified; pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Path sync 2-PC, no crashes.",
      "BLD-08 & BLD-15 sloped path move solo-verified."
     ],
     "left": [
      "Pending 2-PC."
     ],
     "full": "Paths: draw / extend / move / demolish + ground height/action (tg/ta)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Building groups, floors, walls & blueprints",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 91,
     "note": "Core 2-PC; BLD-05/BLD-09/BLD-13/BLD-14 solo-verified, pending 2-PC; BLD-18 move-selection crash guard (v0.6.3) needs 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Core 2-PC."
     ],
     "left": [
      "BLD-05/BLD-09/BLD-13/BLD-14 solo-verified, pending 2-PC.",
      "BLD-18 move-selection crash guard (v0.6.3) needs 2-PC."
     ],
     "full": "Building groups, floors, walls & blueprints (place / move / scale / delete, 0 cm drift)",
     "fullstate": "Live 2-PC / Solo"
    },
    {
     "feature": "Single scenery pieces",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 92,
     "note": "Sign text 2-PC; BLD-13 DLC guard & BLD-14 concurrent guards pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Sign text 2-PC."
     ],
     "left": [
      "BLD-13 DLC guard & BLD-14 concurrent guards pending 2-PC."
     ],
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
     "note": "Sign text 2-PC; BLD-14 concurrent decoration guards pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Sign text 2-PC."
     ],
     "left": [
      "BLD-14 concurrent decoration guards pending 2-PC."
     ],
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
     "state": "Live 2-PC / Partial",
     "kind": "o",
     "pct": 88,
     "note": "Habitat sync 2-PC, no crashes; BLD-16 Null barriers solo-verified (pending 2-PC); PHY-01 open bug",
     "done": [
      "Verified between two real Steam PCs.",
      "Habitat sync 2-PC, no crashes."
     ],
     "left": [
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "BLD-16 Null barriers solo-verified (pending 2-PC).",
      "PHY-01 open bug."
     ],
     "full": "Fences & habitat walls (0x22 k=\"fence\", open walls, Null barriers + session habitats)",
     "fullstate": "Live 2-PC / Partial"
    },
    {
     "feature": "Premade game-DB blueprints sent whole — incl. rotated habitats, aviaries & unifor...",
     "state": "Live 2-PC",
     "kind": "w",
     "pct": 97,
     "note": "BLD-10/BLD-11 verified 2-PC; BLD-09 scale & BLD-13 DLC guard pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "BLD-10/BLD-11 verified 2-PC."
     ],
     "left": [
      "BLD-09 scale & BLD-13 DLC guard pending 2-PC."
     ],
     "full": "Premade game-DB blueprints sent whole (0x20 k=\"bp\") — incl. rotated habitats, aviaries & uniform scaling",
     "fullstate": "Live 2-PC"
    },
    {
     "feature": "Recent building speed & fidelity upgrades",
     "state": "Live Solo",
     "kind": "b",
     "pct": 88,
     "note": "PERF-02 (64/20 KB wire, 256-part commit) solo-verified; needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "PERF-02 (64/20 KB wire, 256-part commit) solo-verified."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC."
     ],
     "full": "Recent building speed & fidelity upgrades (k=\"pb\" batching, k=\"gmove\" transform move, loose-part flexicolours fc, pre-commit OBB shift, lazy group snapshots, gated breadcrumb stalls, tLive fast scan)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Per-player Undo / Redo (Ctrl+Z/Ctrl+Y) — groups, loose parts, paths, scenery-set...",
     "state": "Live 2-PC / Partial",
     "kind": "o",
     "pct": 75,
     "note": "Undo works 2-PC (some lag); redo open bugs: terrain (TER-03), path gaps (BLD-17); TER-01 deferred",
     "done": [
      "Verified between two real Steam PCs.",
      "Undo works 2-PC (some lag).",
      "TER-01 deferred."
     ],
     "left": [
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Redo open bugs: terrain (TER-03), path gaps (BLD-17)."
     ],
     "full": "Per-player Undo / Redo (Ctrl+Z/Ctrl+Y) — groups, loose parts, paths, scenery-set paths, water, fences, terrain, slot pinning & partner-edit conflict blocking",
     "fullstate": "Live 2-PC / Partial"
    },
    {
     "feature": "Live partner build-intent ghost ring & [Tool] label",
     "state": "Offline Only",
     "kind": "s",
     "pct": 65,
     "note": "Coded & unit-tested; NOT verified in game",
     "done": [
      "Passes offline unit / E2E tests.",
      "Coded & unit-tested."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Verify in the live game (not verified in game yet).",
      "NOT verified in game."
     ],
     "full": "Live partner build-intent ghost ring & [Tool] label (0x13 k=\"bintent\")",
     "fullstate": "Offline Only"
    },
    {
     "feature": "Dynamic physics / enrichment object sync (IMP-01)",
     "state": "Live Solo",
     "kind": "b",
     "pct": 82,
     "note": "physics_sync solo PASS; 3 s parked-walker drop & glide offline only; needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "physics_sync solo PASS."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "3 s parked-walker drop & glide offline only.",
      "Needs 2-PC."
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
     "note": "Verified live ($8 float32 steps at $100M); needs 2-PC purchase check",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Verified live ($8 float32 steps at $100M)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC purchase check."
     ],
     "full": "Host cash ledger overwrite (0x11)",
     "fullstate": "Live Solo"
    },
    {
     "feature": "Career mode objective & cutscene sync",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 90,
     "note": "CAR-01 join verified 2-PC; monitor post-join stability & ANI-05",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "CAR-01 join verified 2-PC."
     ],
     "left": [
      "Monitor post-join stability & ANI-05."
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
     "note": "Host overlay live; guest side offline only, needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Host overlay live."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Guest side offline only, needs 2-PC."
     ],
     "full": "Park Reputation overlay (SIM-03)",
     "fullstate": "Live Solo / Offline"
    },
    {
     "feature": "Apparent Time-of-Day lighting & weather sync",
     "state": "Live Solo / Partial",
     "kind": "o",
     "pct": 60,
     "note": "Host lighting live; open bugs: Builder time (SIM-05), weather (SIM-04)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Host lighting live."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Open bugs: Builder time (SIM-05), weather (SIM-04)."
     ],
     "full": "Apparent Time-of-Day lighting & weather sync (SIM-01, SIM-04, SIM-05)",
     "fullstate": "Live Solo / Partial"
    },
    {
     "feature": "Research tier unlocks",
     "state": "Offline Only",
     "kind": "s",
     "pct": 70,
     "note": "Offline only; needs live & 2-PC verification",
     "done": [
      "Passes offline unit / E2E tests."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Verify in the live game (not verified in game yet).",
      "Offline only.",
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
     "note": "coop_ui & mirror_place solo PASS; needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "coop_ui & mirror_place solo PASS."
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
     "note": "No engine setter exists (tWorldAPIs.money has ModifyCash only)",
     "done": [],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "No engine setter exists (tWorldAPIs.money has ModifyCash only)."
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
     "note": "Movement verified 2-PC; distance-tiering & shutdown fix offline only; mob_sync_career solo PASS",
     "done": [
      "Verified between two real Steam PCs.",
      "Passes offline unit / E2E tests.",
      "Movement verified 2-PC.",
      "mob_sync_career solo PASS."
     ],
     "left": [
      "Distance-tiering & shutdown fix offline only."
     ],
     "full": "Staff & habitat animal live movement mirror (0x30/0x31, pz2coop.mobsync.lua)",
     "fullstate": "Live 2-PC + Offline upgrades"
    },
    {
     "feature": "Park visitor crowd mirror",
     "state": "Live 2-PC + Offline",
     "kind": "w",
     "pct": 85,
     "note": "Verified 2-PC; visitor_sync_career solo PASS (10.5 us/peep); time-slice upgrades offline only",
     "done": [
      "Verified between two real Steam PCs.",
      "Passes offline unit / E2E tests.",
      "Verified 2-PC.",
      "visitor_sync_career solo PASS (10.5 us/peep)."
     ],
     "left": [
      "Time-slice upgrades offline only."
     ],
     "full": "Park visitor crowd mirror (0x30/0x31, pz2coop.visitorsync.lua, 120 m / 200 peeps)",
     "fullstate": "Live 2-PC + Offline upgrades"
    },
    {
     "feature": "Exhibit & habitat animal add / remove / contraceptives",
     "state": "Live Solo / Partial",
     "kind": "o",
     "pct": 70,
     "note": "ANI-02 resync verified 2-PC; open bug: aquarium/DLC fish (ANI-06)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "ANI-02 resync verified 2-PC."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Open bug: aquarium/DLC fish (ANI-06)."
     ],
     "full": "Exhibit & habitat animal add / remove / contraceptives (ANI-01, ANI-02, ANI-06)",
     "fullstate": "Live Solo / Partial"
    },
    {
     "feature": "Staff hire / fire sync",
     "state": "Live 2-PC / Solo",
     "kind": "w",
     "pct": 92,
     "note": "Hire & positions verified 2-PC; NPC-02 preview-ghost fix solo-verified; relocate/patrol not synced",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Hire & positions verified 2-PC.",
      "NPC-02 preview-ghost fix solo-verified."
     ],
     "left": [
      "Relocate/patrol not synced."
     ],
     "full": "Staff hire / fire sync (NPC-01, NPC-02, pz2coop.staffsync.lua)",
     "fullstate": "Live 2-PC / Solo"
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
     "note": "Verified on both screens (Social & Reactions active; Props hidden)",
     "done": [
      "Verified between two real Steam PCs.",
      "Verified on both screens (Social & Reactions active.",
      "Props hidden)."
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
     "note": "Explore/clothing/AVA-06 2-PC; open bugs: FEAT-01; AVA-03/AVA-08 fixed v0.6.2, pending 2-PC",
     "done": [
      "Verified between two real Steam PCs.",
      "Explore/clothing/AVA-06 2-PC."
     ],
     "left": [
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Open bugs: FEAT-01.",
      "AVA-03/AVA-08 fixed v0.6.2, pending 2-PC."
     ],
     "full": "Third-person explore on foot, animated avatars & overhead name tags (AVA-03, AVA-08, AVA-04, AVA-05, FEAT-01)",
     "fullstate": "Live 2-PC / Partial"
    },
    {
     "feature": "World interactions",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 75,
     "note": "Doors, facility doors & vines solo PASS; needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "Doors, facility doors & vines solo PASS."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC."
     ],
     "full": "World interactions (photo boards, doors/gates)",
     "fullstate": "Live Solo / Offline"
    },
    {
     "feature": "4-seat Research Vehicles",
     "state": "Live 2-PC / Partial",
     "kind": "o",
     "pct": 85,
     "note": "VEH-08/VEH-06/VEH-03 2-PC; open bugs: VEH-09/VEH-10/VEH-11/VEH-01/VEH-04",
     "done": [
      "Verified between two real Steam PCs.",
      "VEH-08/VEH-06/VEH-03 2-PC."
     ],
     "left": [
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Open bugs: VEH-09/VEH-10/VEH-11/VEH-01/VEH-04."
     ],
     "full": "4-seat Research Vehicles (0x12/0x13, pz2coop.vehicles.lua)",
     "fullstate": "Live 2-PC / Partial"
    },
    {
     "feature": "World seating",
     "state": "Live 2-PC / Partial",
     "kind": "o",
     "pct": 80,
     "note": "NPC blocking & chair sit 2-PC; open bug: AVA-07 stand/bench rubberband",
     "done": [
      "Verified between two real Steam PCs.",
      "NPC blocking & chair sit 2-PC."
     ],
     "left": [
      "Not shipping in v1.0 as-is: blocked, planned or cut.",
      "Open bug: AVA-07 stand/bench rubberband."
     ],
     "full": "World seating (benches, picnic/restaurant tables, animal talk bleachers, chairs + NPC/player occupancy — pz2coop.seats.lua)",
     "fullstate": "Live 2-PC / Partial"
    },
    {
     "feature": "Held props, shop/vending pickups & trash-bin tossing",
     "state": "Deferred / Disabled",
     "kind": "o",
     "pct": 40,
     "note": "Disabled in active build (c_bPropsEnabled = false); revisit post-1.0",
     "done": [
      "Disabled in active build (c_bPropsEnabled = false).",
      "Revisit post-1.0."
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
     "note": "players solo PASS; needs 2-PC",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Players solo PASS."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC."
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
     "note": "Tested with synthetic players solo; release cap stays 2 players",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Tested with synthetic players solo.",
      "Release cap stays 2 players."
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
     "note": "BLD-05 gmove & rp=1 repair fixes offline only; needs 2-PC",
     "done": [
      "Passes offline unit / E2E tests."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Verify in the live game (not verified in game yet).",
      "BLD-05 gmove & rp=1 repair fixes offline only.",
      "Needs 2-PC."
     ],
     "full": "Conflict detection & host repair (pz2coop.conflictsync.lua)",
     "fullstate": "Offline Only"
    },
    {
     "feature": "Periodic zoo drift checker & runtime perf (PERF-01)",
     "state": "Live Solo / Offline",
     "kind": "b",
     "pct": 85,
     "note": "PERF-01 solo-verified (0.4 us/frame, spatialVol=0); needs 2-PC 10-min check (2-PC play laggy at times, cause unknown: mod or device)",
     "done": [
      "Verified in retail PlanetZoo2.exe via tools/test_live_game.py.",
      "Passes offline unit / E2E tests.",
      "PERF-01 solo-verified (0.4 us/frame, spatialVol=0)."
     ],
     "left": [
      "Confirm between two real Steam PCs.",
      "Needs 2-PC 10-min check (2-PC play laggy at times, cause unknown: mod or device)."
     ],
     "full": "Periodic zoo drift checker (pz2coop.driftsync.lua) & runtime perf (PERF-01)",
     "fullstate": "Live Solo / Offline"
    },
    {
     "feature": "Raising lobby cap to 3–4 players (post-1.0 roadmap)",
     "state": "Deferred / Post-1.0",
     "kind": "o",
     "pct": 45,
     "note": "--players 4 flag exists; make_installer.py locks v1.0 to 2 players",
     "done": [
      "--players 4 flag exists.",
      "make_installer.py locks v1.0 to 2 players."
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
