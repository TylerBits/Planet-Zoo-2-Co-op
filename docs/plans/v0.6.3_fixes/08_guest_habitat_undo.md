# 08 — Guest undo of a full placed habitat (`BLD-19`)

**Symptom:** The Guest undoes a fully placed habitat. All scenery disappears, but the terrain, walls and water stay.
**Evidence:** guest log `build sync settle: committed parts=0 ... undo=true`, then `notify (Red): The host could not make your change (removal). A Resync removes it: undo it and make it again`. The host log shows earlier Guest premade placements refused: `remote change refused by the editor, reasons: bMalformedPathPart_Facility,bMalformedPathPart,...` and `remote placement not applied`.
**Suspected cause:** the Guest undo sends only the part removals. The terrain (`terrainsync`), fence/wall (`regionsync` `k="fence"`) and water (`0x22`) sub-actions of the premade `bp` are not in the undo set. Or the Host rejects the removal because its copy of the habitat was never fully applied.
**Code anchors:** `pz2coop.buildsync.lua` (grep `undo=`, `could not make your change`, `k="bp"`), `pz2coop.terrainsync.lua` (grep `undo`).
**Tier-1 test first:** 2-peer offline E2E: the Guest places a premade habitat bp with terrain, fence and water, then the Guest undoes it. The Host ends with zero parts, the terrain is restored, and there are no fence or water records.
**Live plans:** `mirror_place`, `fences_water`, `build_water`.
**Done:** E2E green, cold live PASS quoted, `BLD-19` moved to PENDING.
