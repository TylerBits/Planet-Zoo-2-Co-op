# Step 02 — UI Styling Cleanup & Name Tag Flickering Fix

## 1. Scope & IDs

- **Covered IDs:**
  - `BUG-06`: Name Tag Flickering While Building (name tags—and vanilla build tags sharing the same text/background UI element—flicker while building).
  - `IMP-06`: UI Styling & Cleanup (remove blue background from `"Playing with (name)"`, reduce descriptive text across Co-op UI in favor of concise labels, scannable layout, and clear `Host` / `Builder` / `Guest` role badges).
- **In-Scope Files:**
  - `src/ovl_mod/pz2coop.presence.lua` (`PushLabels` and `UIBillboardWidgetsManager` coordination for `WidgetType_WidgetLabel`)
  - `src/ovl_ui/CoopMenu.js` (concise copy, clear role badges, scannable layout)
  - `src/ovl_ui/CoopMenu.css` (remove blue `var(--positive-filter)` tint on `.CoopMenu_status.live .InnerPanel_bg`, style role badges cleanly)
  - `src/ovl_ui/JoinFriends.js` & `src/ovl_ui/JoinFriends.css` (concise copy, consistent status/badge styling)
  - `tools/test_ui_js.mjs` (UI JS unit tests updated for revised labels/badges)
  - `src/ovl_mod/pz2coop.at_avatar_ui.lua` (live test for `WidgetType_WidgetLabel` non-interference while building)
- **Out-of-Scope Files:**
  - `src/proxy_dll/ui_overlay.cpp` (pure binary OVL/PPUIPKG server; no markup or colors)
  - `src/ovl_mod/pz2coop.presence.lua` explore/drag/role logic (deferred to Step 04)

---

## 2. Codebase Findings

### BUG-06 (Name Tag Flickering While Building)
1. **Shared UI element:**
   - `billboardwidgets.WidgetType_WidgetLabel` is a single shared widget channel managed by `UIBillboardWidgetsManager` (`decompiled_lua/vanilla/Content0/Main/managers.uibillboardwidgetsmanager.lua:24, 43–66, 104–124`) backed by one singleton `BillboardedWidgetLabels` (`ui.billboardedui.billboardedwidgetlabels.lua:17–25, 74–149`) with one 1920x1080 4x16 UI2 texture atlas and one `"widgetLabels"` DataStore context indexed `"1"`, `"2"`, ...
2. **Vanilla building tools sharing `WidgetType_WidgetLabel`:**
   - `editors.volume.volumeedithelper.lua:68, 156, 602–608` (paths, plazas, pools/volumes)
   - `editors.habitatboundary.habitatboundaryeditmode.lua:515, 689, 5668–5671` (habitat barriers/fences)
   - `editors.cameras.camerarouteeditoruimode.lua:181, 219, 1192–1196` (camera routes)
3. **Root cause in `src/ovl_mod/pz2coop.presence.lua:503–532` (`PushLabels`), called every frame from `Presence.Update` (`L4202`) and `PlaceFriendLabelInVehicle` (`L4358`):**
   - **Whole-array replacement & 1-based slot collision:** `PushLabels` writes slots `1..#tLabels` via `SetBillboardWidgetUIInfo(WidgetType_WidgetLabel, n, tLabel)` and replaces the entire active array via `SetBillboardWidgetData(WidgetType_WidgetLabel, tLabels)`. Vanilla build tools write their own `1..M` slots and replace the array on the same frame -> per-frame tug-of-war in the async UI2 atlas.
   - **Per-frame destructive clear even when tags are hidden:** When `name_tags == "off"`, or `name_tags == "onfoot"` (true in build mode!), or `#tLabels == 0`, `PushLabels` calls `manager:ClearBillboardWidgetData(WidgetType_WidgetLabel)` **every frame** (`L507, L513, L525`). `BillboardedWidgetLabels.ClearBillboardData` (`L138–145`) deletes the entire `"widgetLabels"` DataStore context, wiping out vanilla build measurement labels every tick.

### IMP-06 (UI Styling & Cleanup)
1. **Blue background on `"Playing with (name)"`:**
   - Text is rendered by `StatusPanel` (`src/ovl_ui/CoopMenu.js:295–301, 327–333, 477`).
   - Root cause is `src/ovl_ui/CoopMenu.css:78–84`:
     ```css
     .CoopMenu_status.live .InnerPanel_bg {
       filter: var(--positive-filter);
       opacity: 1;
     }
     .CoopMenu_status.live {
       color: var(--white);
     }
     ```
     Applying `var(--positive-filter)` (a `hue-rotate` filter meant for white icons) onto `.InnerPanel_bg` (a warm beige/brown native panel texture) shifts the panel to bright **blue/teal**. (Check `.CoopMenu_notice.error .InnerPanel_bg` at `L85–88` for the same filter-on-textured-panel pattern.)
2. **Verbose descriptive text inventory:**
   - `CoopMenu.js:464` (modal `subHeader`), `L600, L614` (Host/Join lobby hints), `L671` (room code hint), `L674` (3-sentence Builder vs Guest paragraph), `L682, L722, L734` (repeated `"On foot, press C..."` hint), `L685` (2-sentence Resync hint), `L690–692` (privacy hint), `L720` (Guest viewer `Notice`), `L819` (vehicle keybinds hint), `L480` & `JoinFriends.js:127` (long `diag.log` slow warning), `JoinFriends.js:121, 137, 156`.
3. **Role badges:**
   - `CoopMenu.js:132`: `ROLE_LABEL = { host: 'Host', builder: 'Builder', viewer: 'Guest' }`.
   - `CoopMenu.js:505, 511–513, 519` (`playerRow`): Currently renders an icon + inline detail text (`Builder (you) · 24ms`) rather than a crisp visual role pill/badge.

---

## 3. Implementation Plan

### 3.1 Fix `WidgetType_WidgetLabel` Flickering (`BUG-06`)
1. **Multiplex `WidgetType_WidgetLabel` cleanly in `UIBillboardWidgetsManager` (preferred) OR non-destructive yield:**
   - Wrap `UIBillboardWidgetsManager.SetBillboardWidgetData`, `SetBillboardWidgetUIInfo`, and `ClearBillboardWidgetData` (installed once, idempotent, guarded by `WidgetType_WidgetLabel`):
     - Maintain two separate buckets: `tVanillaData` / `tVanillaInfo` (indices `1..V`) and `tCoopData` / `tCoopInfo` (appended at indices `V+1 .. V+C`).
     - When vanilla calls `SetBillboardWidgetData(WidgetType_WidgetLabel, tData)` or `ClearBillboardWidgetData`, update `tVanillaData` and flush the merged array `[tVanillaData..., tCoopData...]` (only calling the underlying `ClearBillboardWidgetData` when BOTH buckets are empty).
     - When `PushLabels()` updates co-op name tags, update `tCoopData` and flush the merged array **only when data/positions actually changed or on a dirty flag** — NEVER calling raw `ClearBillboardWidgetData` when `tVanillaData` is non-empty!
   - **Fix the per-frame hidden clear bug (`pz2coop.presence.lua:507, 513, 525`):**
     - Track `s.bLabelsPushed` (boolean). When `name_tags == "off"` / `"onfoot"` / `#tLabels == 0`, only clear the **co-op bucket** once when transitioning from pushed -> empty (`if s.bLabelsPushed then ... s.bLabelsPushed = false end`), never every frame.
   - **Atlas capacity guard:** `BillboardedWidgetLabels` atlas holds `4 x 16 = 64` slots; cap co-op labels to `max(0, 64 - #tVanillaData)` so vanilla build measurements always have priority and never overflow the atlas.
   - **Cleanup on session leave / manager shutdown:** clear only the co-op bucket and restore vanilla labels if any are active.

### 3.2 Remove Blue Background & Polish Co-op UI (`IMP-06`)
1. **`src/ovl_ui/CoopMenu.css`:**
   - Remove `filter: var(--positive-filter)` from `.CoopMenu_status.live .InnerPanel_bg` (keep native `.InnerPanel_bg` look with a subtle accent border or green status dot next to `"Playing with (name)"` so it blends naturally with the native game HUD).
   - Ensure text color in `.CoopMenu_status.live` matches native panel contrast (remove forced `color: var(--white)` if the native panel background is light/warm).
   - Add clean, compact CSS classes for role badges (`.CoopMenu_badge`, `.CoopMenu_badge--host`, `.CoopMenu_badge--builder`, `.CoopMenu_badge--guest`) with clear contrast and compact padding.
2. **`src/ovl_ui/CoopMenu.js` & `src/ovl_ui/JoinFriends.js`:**
   - Render explicit role badges (`Host`, `Builder`, `Guest`) in `playerRow` next to the player name, keeping ping/status compact.
   - Trim verbose paragraphs and repeated hints (`L464, 600, 614, 671, 674, 682, 685, 690–692, 720, 722, 734, 819` in `CoopMenu.js`; `L121, 127, 137, 156` in `JoinFriends.js`) down to short, scannable labels (e.g., 3–6 word section labels, single short status line, no multi-sentence explanations, no `diag.log` jargon in the UI).
   - Keep all existing functional controls intact (Room Code copy, Invite, Friends list, Role toggle, Kick, Teleport, Jump to Friend, Walk-Beside, Resync, Leave/Cancel).

### Edge Cases & Risks
- Vanilla editors (`VolumeEditHelper`, `HabitatBoundaryEditMode`) sometimes call `SetBillboardWidgetUIInfo` *before* `SetBillboardWidgetData` and sometimes *after*; the multiplexer must store `tVanillaInfo[idx]` independently and re-apply `SetBillboardWidgetUIInfo` for shifted co-op indices `V + i` whenever `V` changes.
- Verify UI layout in-game (per `AGENTS.md` Rule 10, `tools/test_ui_js.mjs` validates logic/markup, while visual alignment needs an in-game check).

---

## 4. Verification & Exit Criteria

### Automated Tests (Offline + Live)
1. **Offline UI & Repo Tests:**
   - `node tools/test_ui_js.mjs`
   - `python tools/run_all_tests.py`
2. **Live Autotests (`tools/verify_gate.py` required plans):**
   - `python tools/build_ovl_mod.py --install`
   - `python tools/test_live_game.py --plan avatar_ui`
   - `python tools/test_live_game.py --plan coop_ui`
   - `python tools/test_live_game.py --plan players`
   - Add a live test case in `pz2coop.at_avatar_ui.lua` that writes mock vanilla `WidgetType_WidgetLabel` entries while `Presence.Update` runs (both with `name_tags = "always"` and `name_tags = "onfoot"`), asserting vanilla label slots `1..V` remain intact and non-flickering alongside co-op slots `V+1..V+C`.

### Manual Visual Check
- Open Co-op menu while connected: `"Playing with (name)"` has native HUD styling (no blue background), role badges (`Host`, `Builder`, `Guest`) are crisp, and text is concise.
- Enter Path / Habitat Barrier build mode with a friend connected: both friend name tags and vanilla length/angle measurement tags stay steady with zero flickering.

### Atomic Commit Boundary
- Commit 2: `fix(ui): eliminate WidgetLabel flicker in build mode & polish Co-op UI (BUG-06, IMP-06)`
