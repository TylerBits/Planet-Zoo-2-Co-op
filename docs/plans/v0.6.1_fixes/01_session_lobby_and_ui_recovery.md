# 01 — Session, Stale Lobby, Post-Crash UI Recovery & Boot Stability

- **Priority:** P0 / P1
- **IDs:** `NET-06`, `NET-07`, `UI-03`, `NET-08` (relates to `NET-05`)
- **Dependencies:** None
- **Target commit:** `fix(session): guard in-zoo UI from kicking guests, clear stale lobbies & harden post-crash UI/boot`

## Issues
- **`NET-06`:** Host opening Trade Center UI kicks guests. *Rule: entering any in-zoo UI/screen must NEVER kick guests; only actually leaving the park to the main menu/closing the zoo should send `host_left_world`.*
- **`NET-07`:** Friend closed Planet Zoo 2 fully, yet Join Friends still shows them hosting a room.
- **`UI-03`:** After crashing, friend lost the multiplayer UI on the main menu; reinstalling the mod brought it back.
- **`NET-08`:** After a crash, player must try launching PZ2 on Steam several times before the game actually opens.

## In-Scope Files & Pointers
- `src/ovl_mod/pz2coop.bridge.lua` — `Bridge.NoteEnvironment` (L1030–1051: sends `host_left_world` on `StartScreenEnvironment:Activate`), `Bridge.GetStartScreenEnvironment` (L1054–1065).
- `src/ovl_mod/database.pz2coopluadatabase.lua` — `Environment` Init/Activate/Deactivate/Shutdown hook calling `Bridge.NoteEnvironment` (L84–91).
- `src/ovl_mod/managers.pz2coopmanager.lua` — `PZ2CoopManager.Deactivate` (L449–465) & `Activate` (L410).
- `src/proxy_dll/steam_p2p.cpp` — friend lobby polling (`GetFriendPersonaState`/`GetFriendGamePlayed` L934–945), `ClearRichPresence` (L1064), `LeaveLobby`, quit/crash cleanup, Steam init / `SteamAPI_RestartAppIfNecessary`.
- `src/proxy_dll/ui_overlay.cpp` — `kStampVersion` (L28), cache/stamp validation, OVL/PPUIPKG output writing & corruption recovery (atomic temp file + rename + verify non-empty/valid header on startup).
- `src/proxy_dll/dllmain.cpp` & `src/proxy_dll/crash_handler.cpp` — process teardown / lock release / early-boot failure logging (`NET-05`).
- `src/ovl_mod/pz2coop.ui.lua` & `src/ovl_ui/JoinFriends.js` — friend lobby filtering & overlay reload resilience.
- **Out of scope:** Building, terrain, vehicles, presence/avatars.

## Confirmed Log Evidence (2026-12-09 `<game>\PZ2Coop\`)
- **`NET-06` (PROVEN):** `diag.log:L7416–7435` — opening Trade Center fires `DarwinEnvironment:Deactivate` -> `StartScreenEnvironment:Activate` (**no `DarwinEnvironment:Shutdown`**), triggering `L7419: host left world: telling friend to return to main menu`. Closing Trade Center 29.7 s later fires `StartScreenEnvironment:Deactivate` -> `DarwinEnvironment:Activate` (re-activating the SAME live park!). Fix: do NOT send `host_left_world` on `StartScreenEnvironment:Activate` while `DarwinEnvironment` is still alive (not shut down); only fire when `DarwinEnvironment` actually shuts down to return to the main menu.
- **`NET-08` (PROVEN):** Three consecutive 6-line 435 B cutoffs (`diag_20261209_084406.log`, `084434.log`, `084452.log` — 28 s & 18 s apart after `084346` crashed) plus `090038.log` (8 L, 566 B after `090007` crashed). All stop right at `steam: event {"event":"steam_ready"}` (+516 ms), BEFORE `Main.ovl` loads (the 3x 435 B runs didn't even log `vehicle_patch` yet).

## Investigation & Fix Steps
1. **`NET-06` (Trade Center kick):** Check `decompiled_lua/vanilla/` and live `diag.log` for which environments/UI modes activate/deactivate when Host opens Animal Trading / Trade Center (e.g., `AnimalTradingEnvironment` or `StartScreenEnvironment` overlay, or `DarwinEnvironment:Deactivate` without `Shutdown`). Gate `host_left_world` so it ONLY fires when the zoo environment (`DarwinEnvironment` / park) is genuinely unloading/returning to the main menu, never during modal/sub-UI transitions while a park remains alive.
2. **`NET-07` (Stale hosting friend):** Inspect `steam_p2p.cpp` friend refresh (`GetFriendGamePlayed`). Verify whether `game.appId == 3219030` + `game.lobby != 0` stays stale in Steam after a crash/close, or if our C++/JS friend list fails to clear removed friends, or if host didn't call `LeaveLobby` + `ClearRichPresence` on exit. Validate lobby liveness (`RequestLobbyData` / `GetNumLobbyMembers > 0` / `GetLobbyOwner == friendId` / `inGame` check) and prune dead lobbies cleanly in C++ and `JoinFriends.js`.
3. **`UI-03` (Lost main menu UI after crash):** Audit `ui_overlay.cpp` write path for `PZ2CoopUI.ovl` / `ui_stamp`. If a crash occurs mid-build or leaves a truncated/corrupted OVL or stale stamp, subsequent boots may see the stamp match and skip rebuilding (explaining why reinstalling fixed it!). Write to `.tmp` -> verify magic/size -> `MoveFileExW(..., MOVEFILE_REPLACE_EXISTING)` -> write stamp last; on startup always validate output file integrity (magic + size + hash) and auto-rebuild if invalid. Also verify `%LOCALAPPDATA%` vs `<game>` fallback paths.
4. **`NET-08` (Multiple Steam launch attempts after crash):** Check `diag_*.log` / `crash_*.log` for 7–9 line early-boot cutoffs (`NET-05`) and check if `version.dll` background threads, named pipes, crash-reporter hooks, or `ui_overlay` file locks keep `PlanetZoo2.exe` / Steam app state wedged or abort early on relaunch. Log every early-init phase in `dllmain.cpp` + ensure fast, non-blocking startup without dangling handles.

## Verification
- **Offline:** `python tools/build_dll.py` (`selftest: 0 check(s) failed`) + `python tools/run_all_tests.py --quiet` (add unit tests for `NET-06` env transition, `NET-07` stale lobby pruning, `UI-03` truncated OVL auto-rebuild).
- **Live cold:** `python tools/test_live_game.py --plan coop_ui --quiet`, `--plan session_ledger --quiet`, `--plan join_hold --quiet` (add Trade Center / non-menu env check in `at_session_ledger` or `at_join_hold`).
- **2-PC only (flag explicitly):** Real Host opening Trade Center with connected Guest; Host Alt+F4 / clean quit disappearing from Guest's Join Friends; post-crash Steam relaunch & main-menu UI recovery.

## Done Criteria
- [ ] Offline tests & C++ selftest pass
- [ ] Required cold live plans pass with verbatim `AUTOTEST_CHECK ... PASS` quoted
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
