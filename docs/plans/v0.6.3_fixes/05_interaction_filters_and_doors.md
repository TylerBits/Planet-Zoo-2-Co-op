# 05 — Interaction filters: Restaurant Station, food-staff door, placeable doors (`AVA-10`, `AVA-11`, `FEAT-02`)

**Symptoms:** (1) The Restaurant Station facility offers a seat. (2) Food-stall staff show an "Open Door" interaction. (3) User request: switch off the Open Door interaction on normal placeable scenery doors. Keep staff gates, staff building doors and guest gates: they work 2-PC.
**Evidence:** guest log `actions: opened scenery_door (id=123702)` (placeable doors are wire kind `scenery_door`).
**Code anchors (`pz2coop.actions.lua`):**
- `c_tObjectMatchers` (~line 224): `{pat = "restaurant", kind = "restaurant"}` matches any resource name containing `restaurant`, including the Restaurant Station facility. `{pat = "seat", ...}` and `{pat = "table", ...}` are also broad.
- Door classification (~lines 1290–1320 `sKind = "door"` styles `shutter`/`swing`; ~1763 `bMotionGraphDoor` = facility; ~1880 wire kinds `facility_door`/`gate`/`wide_gate`/`scenery_door`/`shutter`).
- Existing switch pattern: `c_bPropsEnabled = false` (~line 37).
**Tier-1 test first:** extend `tools/test_actions.py`: resource names → kind. The Restaurant Station resource name must not give `restaurant`; restaurant tables still give `restaurant`. A food-stall staff entrance gives no door. A placeable scenery door gives no interaction while the new flag is off. A staff gate, facility door and guest gate still give a door/gate.
Get the exact resource names from `decompiled_lua/vanilla/` or from a live `probe` line. Do not guess them (rule 7).
**Fix direction:** narrow the `restaurant` matcher to table/bench names (or use the native `IsRestaurantBench` check already in `pz2coop.seats.lua:169`). Exclude food-stall staff doors from detection. Add `c_bSceneryDoorsEnabled = false` that skips `scenery_door`/`shutter` only.
**Live plans:** `avatar_ui`, `players`.
**Done:** tests green, cold live PASS quoted. `AVA-10`/`AVA-11` go to PENDING. Change the Site Checklist line `[-b] Opening placeable doors` to note "switched off".
