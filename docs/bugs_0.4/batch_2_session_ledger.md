# Batch 2 - Session Lifecycle, Exit Crash & Ledger Sync (`NET-01`, `NET-02`, `SIM-01`-`SIM-03`)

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

**Optional Crash Dump Output (Paste Guest `.dmp` summary here before running Claude):**
```text
<!-- Run in PowerShell before starting this batch:
$latest = Get-ChildItem "$env:LOCALAPPDATA\Temp\Frontier Developments\Planet Zoo 2\CrashDumps\*.dmp" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
python tools/crashdump_info.py $latest.FullName
-->

```

---

## Bugs in This Batch

* [ ] **[NET-02] [High] Crash Reporter Triggered on Clean Guest Exit**
* **Observed:** When the Guest closes *Planet Zoo 2* normally, Frontier's crash report dialog pops up.
* **Investigation targets:**
* Audit `DLL_PROCESS_DETACH` and shutdown sequence in `src/proxy_dll/dllmain.cpp`, `steam_p2p.cpp`, `mem_bridge.*`, and `diag.cpp`.
* Check for background threads (Steam polling thread / memory-bridge scanner) touching freed game/Lua memory or calling into unloaded `steam_api64.dll` during process exit, or deadlocks/races on `g_steamMutex` and IAT hooks (`SetCursorPos` / `CreateFileW` / `SteamAPI_RunCallbacks`).
* Rebuild DLL with `python tools/build_dll.py` (`/W4 /WX`, confirm `selftest: 0 check(s) failed`).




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
