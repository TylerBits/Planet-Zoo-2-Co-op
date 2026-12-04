# Step 01 — Join Flow, Sandbox Loading, Steam Invites & Host/Guest Progress

## 1. Scope & IDs

- **Covered IDs:**
  - `BUG-01`: Sandbox Infinite Loading (both devices connected, joining player stuck infinitely on home screen with no error).
  - `BUG-03`: Steam Invite Missing Join Button (shows `"Play Game"` instead of a Join button).
  - `BUG-04`: No Join Progress on Host UI while a friend is joining.
  - `IMP-05`: Join Timeout, Cancel & Clear Feedback (clear stages on Host + Guest, timeout with readable error + Cancel button, disconnect reason when returning Guests to main menu).
- **In-Scope Files:**
  - `src/proxy_dll/steam_p2p.cpp` (Rich Presence `"connect"`, invite callbacks / `+connect_lobby`, connect/disconnect reason mapping)
  - `src/proxy_dll/file_bridge.cpp` (`sendSave` failure emission + outbound `send_progress` events)
  - `src/proxy_dll/peer_hub.hpp` (forward `SAVE_LOADING` `0x06` to host Lua; handle `sendRaw` non-limit errors cleanly)
  - `src/proxy_dll/selftest.cpp` (unit tests for `PeerHub` `SAVE_LOADING` forwarding & error/progress handling)
  - `src/ovl_mod/managers.pz2coopmanager.lua` (host join stage reporting, `guest_ready`, disconnect reason persistence across return-to-menu)
  - `src/ovl_mod/pz2coop.bridge.lua` (`waitzoo` / `joining` timeout, clear `sMenuLoad` on `left`, host join progress state, `guest_ready` op)
  - `src/ovl_mod/pz2coop.ui.lua` (`LoadFromMenu` Sandbox fixes + error/leave handling, `BuildState` host progress & disconnect reason fields)
  - `src/ovl_ui/CoopMenu.js` & `src/ovl_ui/JoinFriends.js` (minimal functional wiring for Host progress stages, persistent Cancel button during join, and Start Screen disconnect reason banner; visual polish/copy reduction happens in Step 02)
  - `src/ovl_mod/pz2coop.at_join_hold.lua` / `src/ovl_mod/pz2coop.at_session_ledger.lua` (live regression tests)
- **Out-of-Scope Files:**
  - `src/ovl_ui/CoopMenu.css`, `src/ovl_ui/JoinFriends.css` (deferred to Step 02)
  - `src/ovl_mod/pz2coop.presence.lua`, `pz2coop.staffsync.lua`, `pz2coop.seats.lua`, `pz2coop.vehicles.lua`

---

## 2. Codebase Findings

### BUG-01 (Sandbox Infinite Loading)
1. **Unbounded `waitzoo` hang with zero error:**
   - `src/ovl_mod/pz2coop.ui.lua:581–587`: `c_nBusyTimeout` (`20.0 s`) only ticks while `sRole == "none"`. Once `lobby_joined` sets `sRole = "client"`, `s.bBusy = false` and this timeout stops.
   - `src/ovl_mod/pz2coop.bridge.lua:1203–1218`: `c_nJoinHoldTimeout` (`300.0 s`) only ticks when `s.tHeldIn ~= nil`, which is created in `OnSaveBegin` (`L1152`). If `SAVE_BEGIN` never arrives, `JoinPhase` stays `"waitzoo"` forever with no timeout and no error.
2. **Silent host failure in `FileBridge::sendSave`:**
   - `src/proxy_dll/file_bridge.cpp:475–480`: If `readFile(dir_ / file, kMaxSaveFile, data)` fails (file missing, locked, or >512 MB), it logs and returns **without calling `hub_.saveFail(to)` or emitting an error**. Host Lua already cleared `self.nSaveTo = 0` at `managers.pz2coopmanager.lua:801`, so the guest hangs in `waitzoo` for 5 minutes.
3. **Silent chunk drop in `PeerHub::flushPeer`:**
   - `src/proxy_dll/peer_hub.hpp:377–392` + `src/proxy_dll/steam_p2p.cpp:1322–1332`: If `SendMessageToConnection` returns any error other than `kResultLimitExceeded`, `flushPeer` pops and drops the chunk; `receiveSaveChunk` then rejects subsequent chunks as out-of-order.
4. **Sandbox state leakage & silent aborts in `LoadFromMenu`:**
   - `src/ovl_mod/pz2coop.ui.lua:486–522`:
     - Only calls `nextWorld:SetScenarioCode(sScenario)` when `sScenario ~= nil` (`L508–510`); never clears `SetScenarioCode(nil)` or calls `SetIsCareerExport(false)` for Sandbox (contrast with vanilla `decompiled_lua/vanilla/Content0/Main/startscreen.globe.sandboxzooselectmode.lua:741–744, 755–761` and `pz2coop.autotest.lua:194–201`).
     - Queries `INextWorldDataManager` and `IParkLoadSaveManager` on `tEnvironment` (`StartScreenEnvironment`) instead of `api.game.GetEnvironment()`.
     - Silently returns if `Bridge.GetStartScreenEnvironment()` is `nil` (`L487–490`) with no error and no `leave`.
     - On `RequestLoadParkFromFile` failure (`L519–521`), sets `sError = "zoo_transfer_failed"` without calling `Bridge.SendCommand("leave")`, leaving both devices connected on the home screen.
   - Vanilla `managers.parkloadsavemanager.lua:969–1017` (`DoPendingParkLoad`): when transitioning to `"sandbox"` from Home Screen, `SetPlanetHubToSandbox()` failure leaves `tLoadParkFromFileRequest` dirty, causing subsequent calls to fail with `"RequestPending"` (`L567–568`).

### BUG-03 (Steam Invite Missing Join Button)
- `src/proxy_dll/steam_p2p.cpp:290–418, 632–639`: Resolves `SteamAPI_ISteamMatchmaking_InviteUserToLobby`, but **never resolves or calls**:
  - `SteamAPI_ISteamFriends_SetRichPresence` / `ClearRichPresence` (`"connect"` = `"+connect_lobby <lobbyId>"`, `"steam_player_group"`, `"steam_player_group_size"`).
  - `SteamAPI_ISteamMatchmaking_SetLobbyJoinable` / `SetLobbyData`.
  - `SteamAPI_ISteamFriends_InviteUserToGame`.
- **Receiver side is completely unimplemented:** zero occurrences of `SteamAPI_RegisterCallback`, `GameLobbyJoinRequested_t` (callback ID `333`), `GameRichPresenceJoinRequested_t` (callback ID `337`), or `GetCommandLineW()` (`+connect_lobby`) in `src/proxy_dll/`.
- **Unknown / constraint to verify on 2 Steam accounts:** Steam AppID `3219030` (single-player app config on Valve's backend) controls some chat invite card labeling; setting Rich Presence `"connect"` + `InviteUserToGame`/`InviteUserToLobby` must be verified live between two Steam accounts, and must strictly keep AppID `3219030` (`AGENTS.md` Rule 8).

### BUG-04 (No Join Progress on Host UI) & IMP-05 (Timeouts, Cancel & Disconnect Feedback)
- **Host progress missing end-to-end:**
  - `pz2coop.ui.lua:538`: `JoinPhase` always returns `"host"` once hosting.
  - `file_bridge.cpp:475–494` emits no outbound `send_progress` events.
  - `peer_hub.hpp:289–292`: `PacketType::SAVE_LOADING` (`0x06`) from guest is consumed in C++ and **never forwarded to Host Lua**. No `"guest_ready"` signal exists when guest's `PZ2CoopManager._Start()` finishes.
  - `CoopMenu.js:295–301, 499–520` has no per-peer or banner join stage (`saving` / `sending %` / `loading`).
- **Cancel & Timeout gaps:**
  - `CoopMenu.js:477–478`: `Cancel` button disappears once `s.role === 'client'` (`!inSession` becomes false).
  - `pz2coop.bridge.lua:974–990`: `event == "left"` does **not** clear `s.sMenuLoad` (stale load race on cancel).
  - `steam_p2p.cpp:1228–1255` (`onClosed`): collapses `"session full"`, `"not a lobby member"`, and `versionMismatch_` into `"connect_failed"`.
  - `managers.pz2coopmanager.lua:558–610, 629–680`: returns guest to Start Screen on host leave/crash/transfer fail, but once on Start Screen no popup/banner surfaces `sError` unless the user re-opens `JoinFriendsModal`.

---

## 3. Implementation Plan

### 3.1 Fix Sandbox Join & Save Transfer Reliability (`BUG-01`)
1. **`src/proxy_dll/file_bridge.cpp` (`sendSave`):**
   - On `readFile` failure (missing/locked/oversized), immediately call `hub_.saveFail(to)` and emit a structured host event (`save_send_failed`) so neither Host nor Guest hangs.
   - Emit throttled outbound `send_progress` events (`{event = "send_progress", slot = to, sent = ..., total = ..., bytes = ...}`) as chunks are queued/flushed.
2. **`src/proxy_dll/peer_hub.hpp` (`flushPeer` & `SAVE_LOADING`):**
   - When `sendRaw` fails with a non-limit error during save streaming, abort the save cleanly (`saveFail` / close peer with explicit error) instead of silently dropping a chunk.
   - On receiving `PacketType::SAVE_LOADING` (`0x06`) from a guest, continue decrementing `from.echo` AND forward a lightweight `guest_loading` event to Host Lua.
3. **`src/ovl_mod/pz2coop.ui.lua` (`LoadFromMenu`):**
   - Resolve `INextWorldDataManager` and `IParkLoadSaveManager` via `api.game.GetEnvironment()` (fallback to `tEnvironment`).
   - For Sandbox (`sScenario == nil`), explicitly call `nextWorld:SetScenarioCode(nil)` and `nextWorld:SetIsCareerExport(false)` (guarded by method existence checks) before `RequestLoadParkFromFile`.
   - If `tEnvironment == nil` or `RequestLoadParkFromFile` returns `false` / throws (including `"RequestPending"`), log the exact reason, set a readable `sError`, and call `Bridge.SendCommand("leave")` so the client never stays connected & stuck on the home screen.
4. **Add diagnostic breadcrumbs:**
   - Log Host `StartSaveJob` start/settle/save/send outcomes and Guest `LoadFromMenu` mode/result to `diag.log` so any future 2-PC hang is immediately pinpointed.

### 3.2 Implement Steam Rich Presence & Invite Join Handling (`BUG-03`)
1. **`src/proxy_dll/steam_p2p.cpp`:**
   - Resolve `SteamAPI_ISteamFriends_SetRichPresence`, `SteamAPI_ISteamFriends_ClearRichPresence`, `SteamAPI_ISteamFriends_InviteUserToGame`, `SteamAPI_ISteamMatchmaking_SetLobbyJoinable`, and `SteamAPI_ISteamMatchmaking_SetLobbyData` (optional/null-safe).
   - When hosting a lobby (`onLobbyCreated` / player count changes):
     - Call `SetLobbyJoinable(lobbyId, true)`.
     - Call `SetRichPresence("connect", "+connect_lobby " + std::to_string(lobbyId))`, `SetRichPresence("steam_player_group", roomCode)`, and `SetRichPresence("steam_player_group_size", std::to_string(count))`.
   - On `cmd == "invite"`: call `InviteUserToLobby(lobbyId, friendSteamId)` (and if Rich Presence `"connect"` is active, verify whether `InviteUserToGame` improves the Join button on AppID `3219030`).
   - On `leave()` / shutdown: call `ClearRichPresence()`.
   - Register Steamworks callbacks (via `SteamAPI_RegisterCallback` or polling `SteamAPI_ManualDispatch` if used — match existing callback pattern in `steam_p2p.cpp`) for `GameLobbyJoinRequested_t` (ID `333`) and `GameRichPresenceJoinRequested_t` (ID `337`), plus parse `+connect_lobby <id>` from `GetCommandLineW()` at startup.
   - Queue any incoming invite lobby ID as `pendingInviteLobby_` and trigger `startJoinLobby` once the game is on the Start Screen (and never while in Franchise mode per `AGENTS.md` Rule 6).

### 3.3 Host Join Progress, Timeouts, Cancel & Disconnect Reasons (`BUG-04`, `IMP-05`)
1. **End-to-end Join Stages (`managers.pz2coopmanager.lua`, `pz2coop.bridge.lua`, `pz2coop.ui.lua`):**
   - Track per-joining-slot stage on Host: `"waiting_settle"` -> `"saving"` -> `"sending"` (with `%` / `MB`) -> `"loading"` (triggered by forwarded `SAVE_LOADING` `0x06`) -> `"ready"` (triggered when guest's `PZ2CoopManager._Start()` sends `0x12` `{k="session", op="guest_ready"}`).
   - Expose `hostJoin` (or per-player `joinStage`, `joinPct`, `joinSecs`) in `UI.BuildState()`.
2. **Bounded Timeouts & Clean Cancel (`pz2coop.bridge.lua`, `pz2coop.ui.lua`, `CoopMenu.js`, `JoinFriends.js`):**
   - Add an explicit timeout in `pz2coop.bridge.lua` for **every** pre-joined client phase:
     - `"connecting"` / `"joining"`: e.g., `25 s` -> abort with `"connect_timeout"`.
     - `"waitzoo"` (before `SAVE_BEGIN` arrives): e.g., `45 s` (extended if host reports `"saving"`) -> abort with `"host_save_timeout"`.
     - `"download"` (stalled with zero chunk progress for `30 s`): abort with `"download_stalled"`.
   - On `event == "left"` in `pz2coop.bridge.lua:974–990`, immediately clear `s.sMenuLoad = nil` and reset join hold timers so a cancelled join can never trigger a late park load.
   - Keep the **Cancel** button visible in `StatusPanel` (`CoopMenu.js` and `JoinFriends.js`) for the entire pre-joined flow (`connecting`, `joining`, `waitzoo`, `download`, `loading`).
3. **Distinct Disconnect Reasons & Start Screen Notice (`steam_p2p.cpp`, `managers.pz2coopmanager.lua`, `pz2coop.ui.lua`, `JoinFriends.js`):**
   - Preserve distinct end reasons in `steam_p2p.cpp:1228–1255`: `"host_left"` (graceful close / `host_left_world`), `"connection_lost"` (timeout/crash), `"kicked"`, `"banned"`, `"session_full"`, `"version_mismatch"`, `"connect_timeout"`.
   - When returning a Guest to the Start Screen (`managers.pz2coopmanager.lua:558–610`), persist the disconnect reason in `Bridge` session state so `UI.BuildState()` exposes it on the Start Screen and `JoinFriends.js` / a native toast displays a brief, clear message (e.g., `"Host left the session"` vs. `"Connection to Host lost"`), dismissible by the user.

### Edge Cases & Risks
- **Protocol compatibility:** Adding `guest_ready` as a JSON op inside `0x12` (`k = "session"`) and forwarding `0x06` to Host Lua does NOT break `kProtocolVersion = 0x04` wire framing.
- **Re-entry / Double-cancel:** Clicking Cancel while `LoadFromMenu` is already transitioning must not crash or leave `tHeldIn` active.
- **Thread safety:** `SteamAPI_RegisterCallback` callbacks fire during `SteamAPI_RunCallbacks()` on the Steam thread; push invite lobby IDs through the existing thread-safe command queue (`SPSCQueue`), never calling Lua directly.

---

## 4. Verification & Exit Criteria

### Automated Tests (Offline + Live)
1. **C++ & JS Offline Tests:**
   - `python tools/build_dll.py`
   - `python tools/run_all_tests.py` (includes `pz2coop_selftest` with new tests for `PeerHub` `SAVE_LOADING` forwarding and `sendSave` failure handling, plus `node tools/test_ui_js.mjs`).
2. **Live Autotests (`tools/verify_gate.py` required plans):**
   - `python tools/build_ovl_mod.py --install`
   - `python tools/test_live_game.py --plan session_ledger`
   - `python tools/test_live_game.py --plan join_hold`
   - `python tools/test_live_game.py --plan coop_ui`
   - `python tools/test_live_game.py --plan host_stress`
   - Add/extend a live check in `pz2coop.at_join_hold.lua` verifying: (a) `LoadFromMenu` clears stale scenario state for Sandbox and leaves cleanly on error, (b) `waitzoo` timeout fires with readable error when `SAVE_BEGIN` never arrives, (c) `left` clears pending `sMenuLoad`, (d) Host state exposes `saving`/`sending`/`loading` stages.

### 2-PC Manual Verification Required (Flag Explicitly in Reply)
- Sandbox join from Home Screen succeeds end-to-end on 2 PCs; Host sees `Saving -> Sending % -> Loading -> Joined`; Guest sees matching stages + Cancel button.
- Clicking Cancel mid-join cleanly aborts on both PCs with no late load.
- Killing Host vs. Host clicking Leave returns Guest to Home Screen with distinct reason messages (`"Connection lost"` vs. `"Host left"`).
- Steam invite card sent from Host shows Join option / clicking it joins the lobby via `GameLobbyJoinRequested_t` or `+connect_lobby`.

### Atomic Commit Boundary
- Commit 1: `fix(join): Sandbox load flow, timeouts/cancel, host join progress & Steam invite hooks (BUG-01, BUG-03, BUG-04, IMP-05)`
