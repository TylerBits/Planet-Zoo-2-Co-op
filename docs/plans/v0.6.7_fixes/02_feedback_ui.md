# 02 - Feedback & Issue Reporter UI input (`UI-05`, P1, report #21; #20 star icon)

**Symptoms:** Ctrl+C / V / A do nothing; Shift+Enter does not add a new line; long text (~2000 chars) cannot be scrolled; Feature Request icon is a yellow star, wanted white.
**Anchors:** grep `report` / `textarea` in `src/ovl_ui/*.js|css`; key handling in the UI bridge.
**Likely cause:** game input capture or the page's key handler calls `preventDefault`/`stopPropagation` on all keys.
**Tier-1 (offline, `tools/test_ui_js.mjs`):** keydown with ctrl+C/V/A/X and shift+Enter is not default-prevented in the textarea; textarea has `overflow-y:auto` and fixed max height; star icon uses the white asset/class.
**Fix:** let ctrl+key and shift+Enter reach the textarea default; block only game hotkeys; add scroll CSS. Anchor patches only (rule 8, no Frontier files).
**Done:** offline green; user checks layout in game. No live plan.

## Status (2026-12-16): partial, offline only
- Done (CSS, `BugReporter.css`): description box `overflow-y: auto` (scroll, #21); tag icon `filter: brightness(0) invert(1)` (white star, #20). Asserted in `tools/test_ui_js.mjs`; `node tools/test_ui_js.mjs` PASS. User must check layout and that a mouse wheel / drag scrolls long text in game.
- NOT fixed: Ctrl+C/V/A and Shift+Enter. The box is the game's own `InputField` (`/js/project/components/InputField.js`), so key handling is inside vanilla code that is not in the repo. Next step: unpack the game JS (rule 7, no guessing), read how `InputField` handles keys/`multiline`, then patch with an anchor patch only if it exposes a hook.
