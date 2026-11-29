# Batch 6 - Career Nameplate (`AVA-03`)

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

- [~] **[AVA-03] [Low] Career Mode Nameplate Shows Hardcoded `"friend"` Instead of Username** *(fixed offline only, NOT verified in game: needs 2 PCs)*
  - **Observed:** In Career Mode, the Guest's overhead nameplate displays `"friend"` instead of their Steam username.
  - **Investigation targets:**
    - Locate the `"friend"` fallback string in `pz2coop.presence.lua` / `pz2coop.ui.lua`.
    - Check why `partner_name` from the DLL `status` event is lost, reset, or not re-queried (`{"cmd":"status"}`) after a Career world load/transition (remember module re-execution / `_G` persistence rule in `docs/HANDOFF.md`).

---

## Results (2026-11-30)

- **AVA-03:** the Steam name only arrives in a DLL `status` reply, which the bridge requested on hello and while the
  co-op screen is open; a partner who connected after that (e.g. once a Career zoo loaded, screen never opened)
  stayed "Friend". Fix: while the label is shown without a partner name, `status` is re-requested every 3 s
  (`pz2coop.presence.lua` ShowLabel; offline test in `tools/test_presence.py`). Loopback always shows "You
  (mirror)", so this needs a 2-PC run.

---

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification where feasible; quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"`).
3. Verify Career baseline (objective sync + cutscenes) is unregressed.
4. Commit atomically (`fix(avatars,ui): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.
