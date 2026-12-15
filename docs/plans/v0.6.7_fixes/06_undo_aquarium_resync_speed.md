# 06 - Undo, aquarium walls, resync speed (`BLD-22`, P2, #20)

Items: undoing a premade habitat leaves its terrain paint; undoing an aquarium fails to remove walls; undo/redo slow and full resync slow at guest ping 340+.
**Anchors:** `pz2coop.buildsync.lua`, `pz2coop.terrainsync.lua`, `pz2coop.regionsync.lua`; extends v0.6.3 doc 08 (`BLD-19`).
**First:** measure batch sizes/times from `build/reports/20/diag.log` (grep `resync`, `undo`); optimize only the largest cost.
**Tier-1:** undo of premade restores paint layer; aquarium wall set deleted on undo.
**Live:** `mirror_place`, `fences_water` cold once. Speed claims need 2-PC at high ping.
