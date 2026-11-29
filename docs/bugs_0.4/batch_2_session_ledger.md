# Batch 2 - Session Lifecycle & Ledger Sync (`NET-01`, `SIM-01`-`SIM-03`)

**Recommended Model / Effort:** Opus (High)  
**Primary Scope:**
- `src/proxy_dll/dllmain.cpp`
- `src/proxy_dll/steam_p2p.cpp`
- `src/proxy_dll/mem_bridge.hpp` / `mem_bridge.cpp`
- `src/proxy_dll/diag.cpp`
- `src/ovl_mod/managers.pz2coopmanager.lua`
- `src/ovl_mod/pz2coop.ui.lua`
- `src/ovl_mod/pz2coop.careersync.lua` *(read/edit only if `SIM-03` reputation lives there)*

**Protocol Reference (`docs/NETWORK_PROTOCOL.md`):**
- `0x11` (`LEDGER_SYNC_1HZ`, Channel 1 - 20 Bytes): `{int64 cash_cents, int32 conservation_credits, uint32 game_speed_state (0=Paused, 1=1x, 2=2x, 3=5x), float time_of_day [0.0, 24.0]}`
- Local bridge events: `peer_disconnected`, `left`, `error` (`connection_lost`, `connect_failed`).

---

## Bugs in This Batch

* [ ] **[NET-01] [High] Orphaned Guest Remains in World When Host Leaves**
* **Observed:** When the Host leaves the session, the Guest remains stuck in the world without proper teardown.
* **Investigation targets:**
* Trace Host `leave` → Steam lobby/socket teardown → Guest receiving `peer_disconnected` / `left` / `connection_lost` in `steam_p2p.cpp`, `managers.pz2coopmanager.lua`, and `pz2coop.ui.lua`.
* Ensure the Guest cleanly tears down co-op state (clears remote avatar/markers/sync hooks, notifies the user clearly, and returns to start via `api.game.RequestReturnToStart` or clean solo fallback-verify intended UX in `pz2coop.ui.lua` / `HANDOFF.md`).




* [ ] **[SIM-01] [High] Time-of-Day Desync**
* **Observed:** In-game time fails to stay synchronized between Host and Guest.
* **Investigation targets:**
* Check how `0x11` (`LEDGER_SYNC_1HZ` `time_of_day`) is read on Host, packed in `src/proxy_dll/`, unpacked in Lua, and applied on Guest in `managers.pz2coopmanager.lua`.
* Verify the exact Cobra time-of-day API in `decompiled_lua/vanilla/` (avoid hallucinating setters; confirm apparent vs. simulation time).




* [ ] **[SIM-02] [High] Pausing Time Does Not Sync**
* **Observed:** Pausing/unpausing simulation time does not synchronize between Host and Guest.
* **Investigation targets:**
* Check `0x11` `game_speed_state` (`0 = Paused`, `1 = 1x`, `2 = 2x`, `3 = 5x`) read/apply paths in `managers.pz2coopmanager.lua` and verify `api.time.Pause` / `Unpause` / `SetTimeScaler` vs. world park speed APIs in `decompiled_lua/vanilla/`.
* Confirm Esc-menu pause vs. HUD simulation pause behavior and echo suppression.




* [ ] **[SIM-03] [Medium] Zoo Reputation Does Not Sync**
* **Observed:** Zoo reputation diverges between Host and Guest.
* **Investigation targets:**
* Search `decompiled_lua/vanilla/` for zoo reputation/rating getter and setter APIs (e.g., `tWorldAPIs.park`, `tWorldAPIs.marketing`, or reputation manager).
* If a setter exists: sync authoritatively from Host to Guest (wire carefully without breaking existing `0x11` 20-byte struct compatibility unless protocol/C++ struct + selftest are updated cleanly).
* If no engine setter exists (like Conservation Credits): document the exact API audit finding in `docs/LUA_API_MAP.md` and `docs/HANDOFF.md` rather than fabricating a hack.





---

## Batch Exit Criteria

1. If `src/proxy_dll/` changed: `python tools/build_dll.py` passes with `selftest: 0 check(s) failed`.
2. Offline suite passes: `python tools/run_all_tests.py --quiet`.
3. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification; quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"`).
4. Commit atomically (`fix(session,ledger): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.

---

## Batch 2 Results (2026-11-29, live solo plans `session_ledger` + `quit_probe`, `src/ovl_mod/pz2coop.at_session_ledger.lua`)
`session_ledger` hosts a real Steam room (loopback), checks speed / time / reputation, then calls `api.game.Quit(true)`
with the room still open; `tools/test_live_game.py` watches the exit (no `crash_reporter.exe`, no new dump, bridge
detached, DLL told `quitting`). `quit_probe` is the same quit with no room.
- **SIM-02 fixed host side (live), guest side offline only:** three causes. (1) The guest skipped a host speed equal
  to the last one it applied, so a guest's own pause / a failed apply was never corrected; it now re-applies whenever
  it differs. (2) A guest's own pause / speed change never reached the host; `MainHUD.ChangeSimulationSpeedSettings`
  is now wrapped, a guest change is sent as `0x12 {k="session", op="speed"}` and applied by the host. (3) Host
  changes waited for the next 1 Hz ledger; the hook now sends at once. Live: `sl_pause_broadcast PASS` (broadcast
  0.02 s after pause), `sl_paused_ledger_runs PASS` (ledger keeps running while paused), `sl_friend_speed_request
  PASS`. Guest apply and request: `test_two_peer_e2e.py`.
- **SIM-01 partial:** no sim-clock setter exists (vanilla Lua never sets it; runtime probe of the park API found none,
  `docs/LUA_API_MAP.md` §7.1). The guest's lighting now follows the host every ledger (the old 15-minute threshold
  could freeze the override at a stale value), the host sends its own apparent override when it uses one, and the
  override is cleared on disconnect. The guest's HUD clock and sim schedule can still differ; that is the engine
  limit. Live: `sl_tod_override PASS`.
- **SIM-03 implemented, guest side offline:** reputation lives in Lua (`ParkRatingManager`, recomputed every 5 s from
  the local sim, no setter). The host sends its table every 5th ledger; the guest lays it over `tZooReputation`
  after each `_CalculateReputation`. Live: `sl_rep_overlay PASS` (overlay survives the recalculation and clears).
- **NET-01 offline only:** two gaps found. (1) A host returning to the main menu keeps the room open, so the guest had
  no disconnect at all and stayed in a world nobody hosted; the host now sends `host_left_world` and the guest returns
  to the main menu (a later zoo load by the host reaches it through the menu join path). (2) The return used
  `SaveAgent:OnPauseMenu_ReturnToStartScreen`, which silently does nothing while another SaveAgent coroutine runs;
  it is now used only when idle and retried twice through `api.game.RequestReturnToStart`. A quitting host now closes
  the connection at once. Needs a 2-PC run with both diag logs.
- `mirror_place` still has the pre-existing `mp_path_undo FAIL` (same numbers as before this batch).
