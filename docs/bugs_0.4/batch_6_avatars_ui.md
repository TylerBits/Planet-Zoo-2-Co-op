# Batch 6 - Avatars, Nameplates & Career Explore-Mode UI (`AVA-01`-`AVA-03`, `UI-01`)

**Recommended Model / Effort:** Sonnet (Medium)  
**Primary Scope:**
- `src/ovl_mod/pz2coop.avatar.lua`
- `src/ovl_mod/pz2coop.presence.lua`
- `src/ovl_mod/pz2coop.careersync.lua`
- `src/ovl_mod/pz2coop.ui.lua` *(read/edit only if `partner_name` plumbing lives here)*

**Known Cobra Engine Notes (`docs/LUA_API_MAP.md` §12 & `docs/NETWORK_PROTOCOL.md` §4-§5):**
- Avatars are built via `PZ2Coop.Avatar` (`BakedAnimation` + `AnimationControl` + `"PeepBodyPart"` attachments) with `0x12` carrying sanitized `tAvatar` (`parts`, `items.Hats`). Never spawn bare `Peep` / `Peep_Avatar`.
- Overhead name tags use `Interfaces.IUIBillboardWidgetsManager` (`WidgetType_WidgetLabel`, `SetBillboardWidgetUIInfo` / `SetBillboardWidgetData`).
- Real partner Steam names come from the DLL local bridge `status` event (`partner_name`, escaped plain text).
- Walk mode uses camera mode `"Walking"` and UI mode `"WalkingCamera"` (or `"Select"` via `WalkingCameraInit`).
- **Baseline to preserve:** Career objectives syncing from Guest → Host and Career cutscenes playing on both PCs must keep working.

---

## Bugs in This Batch

- [ ] **[AVA-01] [Low] Player Hats Disconnected from Avatar**
  - **Observed:** Hats detach or offset from player character heads.
  - **Investigation targets:**
    - Inspect how `items.Hats` / accessory `"PeepBodyPart"` entities are parented, attached (`bAttach`), or bone-bound in `src/ovl_mod/pz2coop.avatar.lua` (and whether head bone attachment or transform sync breaks during locomotion/idle/vehicle transitions).

- [ ] **[AVA-02] [Low] Player Nameplate Disconnected from Avatar**
  - **Observed:** Player overhead nameplate detaches/disconnects from the player avatar's world position.
  - **Investigation targets:**
    - Inspect `WidgetType_WidgetLabel` world-position updates in `src/ovl_mod/pz2coop.presence.lua`.
    - Check whether the nameplate position is updated from stale `cursor_pos` instead of the interpolated avatar/vehicle world position, stops ticking in certain camera/vehicle/explore states, or is cleared/overwritten by other editors sharing `WidgetType_WidgetLabel` (volume/fence/camera-route editors).

- [ ] **[AVA-03] [Low] Career Mode Nameplate Shows Hardcoded `"friend"` Instead of Username**
  - **Observed:** In Career Mode, the Guest's overhead nameplate displays `"friend"` instead of their Steam username.
  - **Investigation targets:**
    - Locate the `"friend"` fallback string in `pz2coop.presence.lua` / `pz2coop.ui.lua`.
    - Check why `partner_name` from the DLL `status` event is lost, reset, or not re-queried (`{"cmd":"status"}`) after a Career world load/transition (remember module re-execution / `_G` persistence rule in `docs/HANDOFF.md`).

- [ ] **[UI-01] [Medium] Career Tasks Don't Update While in Explore Mode**
  - **Observed:** In Career Mode, tasks/objectives fail to visually update while in Explore Mode, then suddenly update once exiting back to the normal overhead camera.
  - **Investigation targets:**
    - Inspect `src/ovl_mod/pz2coop.careersync.lua` and `src/ovl_mod/pz2coop.presence.lua`.
    - Check whether `pz2coop.careersync.lua` pauses/skips ticks during `"Walking"` / `"WalkingCamera"` mode, or whether the Career objective HUD data store needs an explicit refresh trigger while in Explore Mode (verify vanilla objective UI refresh calls in `decompiled_lua/vanilla/`).

---

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification where feasible; quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"`).
3. Verify Career baseline (objective sync + cutscenes) is unregressed.
4. Commit atomically (`fix(avatars,ui): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.
