# 06 — Seating rubberband & Host stand-up clip (`AVA-07`, `AVA-09`) — run after doc 05

**Base plan:** [`../v0.6.1_fixes/07_seating_chairs_and_benches.md`](../v0.6.1_fixes/07_seating_chairs_and_benches.md) covers `AVA-07`. Do not repeat it here.
**v0.6.3 additions:**
- `AVA-07` re-confirmed: when the Guest sits, the other player sees them rubberband (remote sit pose vs. presence interpolation).
- `AVA-09` (new): the Host sits correctly, but standing up plays the wrong animation. Guest log for comparison: `actions: standing up from picnic`, then `actions: finished standing up`.
**Code anchors:** `pz2coop.actions.lua` action table (~lines 149–163: `exit = "$PicnicSitOut"` etc.) and exit clip selection (~line 396 `$SitRestaurantEat`). `pz2coop.seats.lua` (seat kind refine ~line 156).
**Tier-1 test first:** extend `tools/test_actions.py`: for each seat kind (chair, bench, picnic, restaurant), the stand-up clip matches that kind's `exit`. A remote sit pose freezes presence interpolation until stand-up ends.
**Live plans:** `seats`, `players`, `avatar_ui`.
**Done:** tests green, cold live PASS quoted, `AVA-07`/`AVA-09` moved to PENDING.
