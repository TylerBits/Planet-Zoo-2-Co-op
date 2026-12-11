# 07 — Rehired staff invisible to Guest (`NPC-04`; `NPC-03` backlog)

**Symptom:** The Host fires staff (that works). When the Host rehires them, the Guest cannot see the new staff. Backlog (`NPC-03`): fired staff vanish instantly on the Guest instead of walking out.
**Code anchors (`pz2coop.staffsync.lua`):** the SyncUUID = staff type + quantized placement position + sequence (header lines 1–9). `tBySyncId` (line 66), `RegisterKnown` (line 203), `EmitFire` (line 323).
**Suspected cause:** a rehire at the same spot yields the **same SyncUUID** as the fired member. The Guest still maps that id in `tBySyncId` (or keeps a tombstone), so the hire is treated as a duplicate and skipped.
**Tier-1 test first:** 2-peer offline E2E: hire, fire, then rehire at the same position. The Guest has exactly 1 live staff member.
**Fix direction:** on fire, drop the `tBySyncId`/`tKnown` entries on both peers. Make the sequence part of the UUID advance on every hire.
**Live plans:** `animal_staff`.
**Done:** E2E green, cold live PASS quoted, `NPC-04` moved to PENDING. `NPC-03` stays backlog.
