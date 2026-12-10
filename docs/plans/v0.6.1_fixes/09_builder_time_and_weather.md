# 09 — Builder Time Control & Weather Sync

- **Priority:** P2 (Simulation)
- **IDs:** `SIM-05`, `SIM-04`
- **Dependencies:** None
- **Target commit:** `feat(sim): allow builder time-of-day control and sync host weather/seasons`

## Issues
- **`SIM-05`:** Builder friend cannot change time (time-of-day / weather panel time override or time controls blocked/overwritten on Builder guest).
- **`SIM-04`:** Weather does not sync between Host and Guest.

## In-Scope Files & Pointers
- `src/ovl_mod/managers.pz2coopmanager.lua`:
  - Speed hook: `MainHUD.ChangeSimulationSpeedSettings` (L64–85, L1245–1255).
  - Time of day: host read (`GetApparentTimeOfDay` / `GetTimeOfDay`, L1136–1145), guest apply (`_ApplyTimeOfDay` -> `OverrideApparentTimeOfDay`, L1236, L1282–1295, L1526).
  - Session packet handler: `0x12 k="session"` (L1477–1530).
- `src/ovl_mod/pz2coop.bridge.lua` — `c_tHostSessionOps` (L1498), Builder role check (`CanBuild` / `IsBuilder`) for forwarding guest -> host sim requests.
- `docs/LUA_API_MAP.md` §7 — verified Cobra weather, season, and time-of-day Lua APIs (read before coding per `AGENTS.md` rule 7).
- `tools/test_two_peer_e2e.py`, `tools/test_bridge.py`, `src/ovl_mod/pz2coop.at_session_ledger.lua`, `pz2coop.at_guest_resync.lua`.
- **Out of scope:** Trade Center `host_left_world` fix (Doc 01).

## Investigation & Fix Steps
1. **`SIM-05` (Builder friend can't change time):**
   - Check `decompiled_lua/vanilla/` for the UI hook / API invoked when a player changes time of day (e.g. weather/time panel `OverrideApparentTimeOfDay` or park opening-hours / time-of-day UI control) and verify `MainHUD.ChangeSimulationSpeedSettings` behavior on Builder vs Guest.
   - Root cause likely: Guest's local `OverrideApparentTimeOfDay` is immediately overwritten every 1.0 s by Host's `0x11` ledger `_ApplyTimeOfDay` (L1526), AND there is no guest->host `"tod"` session request packet for Builders (only speed requests exist!).
   - Fix: Hook the time-of-day UI/API action (guarded by `Bridge.IsApplying()` echo suppression!). When a **Builder** changes time of day, send `{k = "session", op = "tod_req", tod = ..., override = ...}` to Host; Host validates sender is Builder, applies it locally, and broadcasts the new authoritative `tod` to all peers immediately. Viewers (Guest role) cannot change Host's time.
2. **`SIM-04` (Weather sync):**
   - Read `docs/LUA_API_MAP.md` §7 and verify exact Cobra `weather` / `park` / `seasons` getter & setter APIs in `decompiled_lua/vanilla/`.
   - Host polls/hooks weather & season state (and temperature/precipitation if exposed) and broadcasts changes (plus periodic/join sync in `0x11` / `0x12 k="session" op="weather"`).
   - Guest applies Host's weather cleanly inside `Bridge.BeginApply()` / `EndApply()`, and clears any override cleanly on `Deactivate` / disconnect (`_ApplyTimeOfDay` reset pattern at L1236).
   - Verify whether Builder should also be allowed to request weather changes (if using the same weather panel!) or keep Host-authoritative with optional Builder request.

## Verification
- **Offline:** `python tools/run_all_tests.py --quiet` (add `test_two_peer_e2e` & `test_bridge` cases: Builder `tod_req` accepted by Host -> broadcast to all; Guest/Viewer `tod_req` rejected; Host weather broadcast applied on Guest and cleared on disconnect).
- **Live cold:** `python tools/test_live_game.py --plan session_ledger --quiet`, `--plan guest_resync --quiet` (verify time-of-day override + weather setter apply cleanly in retail Cobra without error).
- **2-PC only (flag explicitly):** Builder friend changing time-of-day updates Host & Guest; Host changing weather/season matches visually on Guest.

## Done Criteria
- [ ] Offline tests pass
- [ ] Cold `session_ledger` & `guest_resync` pass with verbatim `AUTOTEST_CHECK ... PASS` quoted
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
