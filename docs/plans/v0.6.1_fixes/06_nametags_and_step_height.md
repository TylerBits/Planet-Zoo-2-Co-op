# 06 — Player Name Tags & Step Height

- **Priority:** P2 (UX & Feature)
- **IDs:** `AVA-03`, `AVA-08`, `FEAT-01`
- **Dependencies:** None (complete before Doc 07 `AVA-07` since both edit `pz2coop.presence.lua`)
- **Target commit:** `fix(presence): restore reliable host/guest name tags and fix on-foot step height`

## Issues
- **`AVA-03`:** Name tags still show inconsistently for both guests and host.
- **`AVA-08`:** Host specifically seems unable to see guests' name tags.
- **`FEAT-01`:** Host-configured on-foot Step Height setting (`0.20 m`–`1.00 m`) does not seem to work in-game.

## In-Scope Files & Pointers
- `src/ovl_mod/pz2coop.presence.lua`:
  - Labels: `FlushLabelMux` (L520–553), `EnsureLabelMux` (L555–620), `CoopLabelsEqual` (L622–638), `ClearCoopLabels` (L650–666), `PushLabels` (L669–736), `ShowLabel` (L740–761), `HideLabel` (L763–768), `UpdateFriend` (L1201–1402).
  - Step height: `c_nMaxStepUpM` (L81), `Presence.MaxStepUpM` (L2605), `VerifyWalkableClimb` (L2615–2622), `SweepAndSlide` (L2794–2882).
- `src/ovl_mod/pz2coop.bridge.lua` — peer `sName` / slot lookup, `sth` host flag sync (`GetHostStepHeight` / `HandshakeHello` / `base` / `hostflags`).
- `src/ovl_ui/CoopMenu.js` & `src/ovl_mod/pz2coop.ui.lua` — step height slider command (`step_height`) & `name_tags` / `host_hide_tags` prefs.
- `tools/test_presence.py`, `tools/test_bridge.py`, `src/ovl_mod/pz2coop.at_avatar_ui.lua`, `pz2coop.at_players.lua`, `pz2coop.at_guest_resync.lua`.
- **Out of scope:** Chair/bench seating rubberband (Doc 07).

## Confirmed Log Evidence (2026-12-09 `<game>\PZ2Coop\`)
- **`AVA-08` & `AVA-03` (100% SMOKING GUN):** `diag.log:L318`:
  `presence: name label error: .'PZ2Coop'Bridge.lua:628: attempt to call a nil value (global 'Session')`
  In `src/ovl_mod/pz2coop.bridge.lua:626–630`, `Bridge.GetHostHideTags()` runs `if s.sRole == "host" and not s.bLoopback then local p = Session().tPrefs ...` — global `Session` does NOT exist! Because it is gated on `not s.bLoopback`, solo autotests NEVER hit this branch, while every real 2-PC Host throws on `PushLabels()` and fails to render guest name tags! (Check the whole file for any other stray `Session()` calls too.)
- **`FEAT-01` (PROVEN):** `diag.log:L7534–7542` logged `presence: hostflags broadcast: htags=false wspd=100 sth=100` — UI slider & wire broadcast of `sth=100` (`1.00 m`) WORK! The bug is specifically in the on-foot climb physics (`VerifyWalkableClimb` / `SweepAndSlide` / vanilla `WalkingCamera` ground-probe/step clamp), NOT UI/wire plumbing.

## Investigation & Fix Steps
1. **`AVA-08` & `AVA-03` (Host can't see guests' name tags + inconsistent tags):**
   - Inspect `PushLabels` (L669), `ShowLabel` (L740), and `UpdateFriend` (L1201) for **Host** vs **Guest** asymmetry!
   - Prime suspects:
     - Does `GetPlayer(nSlot)` / `p.sName` stay empty or fall back to nil on Host when a Guest joins (e.g., `Bridge.GetPeerName(nSlot)` vs `sPeerName` only working for 1-to-1 Guest->Host, or Guest slot ID mismatch `slot >= 2`)?
     - Does `Pref("name_tags")` (`"onfoot"` vs `"always"`) hide tags when Host is in overhead build camera while Guest is walking (Host expects to see walking guests, or `CurrentUIMode()` misclassifies Explore vs Build)?
     - Does `EnsureLabelMux` / `BillboardedWidgetLabels` lose co-op slots when `WidgetType_WidgetLabel` is cleared/rebuilt by another manager or when `nMaxInfo` / slot count changes dynamically?
   - Add diagnostic logging on label show/hide transitions (rate-limited) so `diag.log` records exact reason a peer's tag was suppressed (`empty_name`, `pref_off`, `host_hide`, `mode_hidden`, `mux_missing`).
2. **`FEAT-01` (Step height doesn't seem to work):**
   - Trace end-to-end: UI slider -> `pz2coop.ui.lua` `step_height` -> `steam_p2p.cpp` `coop_prefs.hpp` (`stepHeightCm`) -> `Bridge` `sth` -> `Presence.MaxStepUpM()` (L2605).
   - Check TWO layers:
     - **Plumbing:** Is `Presence.MaxStepUpM()` actually returning the updated metre value (e.g. `1.00 m`) on both Host and Guest, or is it staying at `0.32 m` because of unit/key mismatch or missing live push?
     - **Physics (`VerifyWalkableClimb` L2615 & `SweepAndSlide` L2794–2882):** Even when `MaxStepUpM()` returns `1.00 m`, check if `c_nBodyCapsuleRadius` / forward sphere-sweep height, `c_nMaxSlopeTan`, `ResolveFenceCollision`, or vanilla `WalkingCamera` ground-probe / step-up limit still blocks the player at `0.32 m` (or caps vertical rise per tick before `SweepAndSlide` lifts the feet!).
   - Reproduce live by placing a `0.60 m` / `0.85 m` ledge/block, walking into it at `stepHeight = 0.32 m` (blocked) vs `stepHeight = 1.00 m` (climbs smoothly onto top).

## Verification
- **Offline:** `python tools/run_all_tests.py --quiet` (`test_presence`, `test_bridge`, `test_ui_js`).
- **Live cold:** `python tools/test_live_game.py --plan avatar_ui --quiet`, `--plan players --quiet`, `--plan guest_resync --quiet` (add real physical step-climb assertion at `0.32 m` vs `1.00 m` + host-viewing-guest-slot label assertion).
- **2-PC only (flag explicitly):** Host seeing Guest's name tag across build/explore/vehicle transitions; both players stepping over `0.8 m` curbs when Host raises Step Height.

## Done Criteria
- [ ] Offline tests pass
- [ ] Cold `avatar_ui`, `players` & `guest_resync` pass with verbatim `AUTOTEST_CHECK ... PASS` quoted
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
