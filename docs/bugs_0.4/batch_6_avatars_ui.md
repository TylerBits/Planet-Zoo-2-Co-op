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

- [x] **[AVA-01] [Low] Player Hats Disconnected from Avatar** *(fixed; live structural check, hat look NOT verified by eye)*
  - **Observed:** Hats detach or offset from player character heads.
  - **Investigation targets:**
    - Inspect how `items.Hats` / accessory `"PeepBodyPart"` entities are parented, attached (`bAttach`), or bone-bound in `src/ovl_mod/pz2coop.avatar.lua` (and whether head bone attachment or transform sync breaks during locomotion/idle/vehicle transitions).

- [x] **[AVA-02] [Low] Player Nameplate Disconnected from Avatar** *(fixed, live solo)*
  - **Observed:** Player overhead nameplate detaches/disconnects from the player avatar's world position.
  - **Investigation targets:**
    - Inspect `WidgetType_WidgetLabel` world-position updates in `src/ovl_mod/pz2coop.presence.lua`.
    - Check whether the nameplate position is updated from stale `cursor_pos` instead of the interpolated avatar/vehicle world position, stops ticking in certain camera/vehicle/explore states, or is cleared/overwritten by other editors sharing `WidgetType_WidgetLabel` (volume/fence/camera-route editors).

- [x] **[AVA-03] [Low] Career Mode Nameplate Shows Hardcoded `"friend"` Instead of Username** *(fixed offline only, NOT verified in game: needs 2 PCs)*
  - **Observed:** In Career Mode, the Guest's overhead nameplate displays `"friend"` instead of their Steam username.
  - **Investigation targets:**
    - Locate the `"friend"` fallback string in `pz2coop.presence.lua` / `pz2coop.ui.lua`.
    - Check why `partner_name` from the DLL `status` event is lost, reset, or not re-queried (`{"cmd":"status"}`) after a Career world load/transition (remember module re-execution / `_G` persistence rule in `docs/HANDOFF.md`).

- [x] **[UI-01] [Medium] Career Tasks Don't Update While in Explore Mode** *(closed: not a bug, see Results)*
  - **Observed:** In Career Mode, tasks/objectives fail to visually update while in Explore Mode, then suddenly update once exiting back to the normal overhead camera.
  - **Investigation targets:**
    - Inspect `src/ovl_mod/pz2coop.careersync.lua` and `src/ovl_mod/pz2coop.presence.lua`.
    - Check whether `pz2coop.careersync.lua` pauses/skips ticks during `"Walking"` / `"WalkingCamera"` mode, or whether the Career objective HUD data store needs an explicit refresh trigger while in Explore Mode (verify vanilla objective UI refresh calls in `decompiled_lua/vanilla/`).

---

## Results (2026-11-30)

Live solo plan `avatar_ui` (`src/ovl_mod/pz2coop.at_avatar_ui.lua`): loopback friend, a hat injected through the
0x12 avatar packet path, then the friend drives a buggy (fed 0x13 poses) with us as front passenger.

- **AVA-01:** vanilla hangs the hat on `Head`, a direct child of the animated root (`startscreenavatar.lua:442`).
  The hat's root entity has no components of its own (feature probe: `hat{}`); its parts reach the skeleton by
  relative path. Our `Head` sits one level deeper (under the `PZ2CoopHeadRig` RenderGroup), so the hat's
  grandparent was the HeadRig, not the skeleton. Fix: the hat goes on `HeadRig` (`pz2coop.avatar.lua`), same depth
  to the animated root, still turns with head look. Check `ava_hat_reaches_skeleton` asserts that topology. The
  hat's own transform is only the inherited head-rig transform, so no world-position check can show the bug;
  **whether the hat now looks right needs a look in game.**
- **AVA-02:** in a moving vehicle the label trailed the avatar (repro: 0.22 m at 5 m/s). Presence.Update runs before
  Vehicles.Update, and only after Vehicles.Update is the vehicle at this frame's pose (in Presence's phase even the
  vehicle's and the rig's world transforms still read the old pose). Fix: Vehicles re-places the label right after
  it sets the friend's seat (`Presence.PlaceFriendLabelInVehicle`). On foot the label was already exact (same
  smoothed pose as the body). Live: moving 5 m/s maxHoriz 0.08 m = the constant seat-vs-rig-root offset.
- **AVA-03:** the Steam name only arrives in a DLL `status` reply, which the bridge requested on hello and while the
  co-op screen is open; a partner who connected after that (e.g. once a Career zoo loaded, screen never opened)
  stayed "Friend". Fix: while the label is shown without a partner name, `status` is re-requested every 3 s
  (`pz2coop.presence.lua` ShowLabel; offline test in `tools/test_presence.py`). Loopback always shows "You
  (mirror)", so this needs a 2-PC run.
- **UI-01 (closed, not a bug, per user 2026-11-30):** objectives did update for every change that syncs; the ones
  that stayed stale were partner actions we did not sync yet (animals added to habitats, food stands placed), so the
  objective never saw them. No code change. Earlier analysis kept for reference: not our tick: `pz2coop.careersync.lua` runs in every mode, vanilla `_UpdateDatastore` runs every
  narrative loop, and the Gameface objectives panel (`ObjectivesPanel.js`) is data-bound in explorer mode too.
  But the whole narrative coroutine yields inside stage events, and the datastore refresh sits in the same loop:
  `EventActionBlockForMode` waits for edit mode `"Select"` (walking reports `"Empty"`), `EventActionBlockForDialogue`
  (34 uses in Career Zoo 01_01) waits for a requested dialogue to finish. A blocker that waits for the overhead
  camera explains "updates all at once on exit". Still to confirm live which event blocks (a Career probe that
  completes objectives changes the save's progress, so it needs the user's OK) and whether solo vanilla behaves
  the same; a fix that skips Frontier's blockers risks the cutscene/dialogue baseline.

---

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification where feasible; quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"`).
3. Verify Career baseline (objective sync + cutscenes) is unregressed.
4. Commit atomically (`fix(avatars,ui): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.
