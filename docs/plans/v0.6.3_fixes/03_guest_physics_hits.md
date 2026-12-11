# 03 — Guest cannot hit physics toys (`PHY-02`) — run after doc 09

**Symptom:** In the Host's session, the friend cannot knock physics/enrichment objects.
**Evidence:** the guest log has `[PhysicsSync] claim sent h=1 slot=1 seq=1` and `seq=2`. The host log has **no** claim/grant line. The Guest also re-seats the same handles every 1–3 s (`re-seat h=7 194635 -> 194638`, then `-> 194644`).
**Code anchors (`pz2coop.physicssync.lua`):** client claim send (~line 1165). Host claim receive: `d.k == "phys_claim"` (~line 1315). Grant logic (~line 251). Claim range/speed constants (lines 69–82).
**Suspected cause:** (a) the Host drops `phys_claim` (a packet-type/slot check at line 1315, or a handle mismatch after a re-seat changes the body). Or (b) the re-seat churn resets the local kick before the grant arrives.
**Tier-1 test first:** 2-peer offline E2E: the Guest walker pushes toy h=1. The Host receives the claim, grants it, and applies the Guest pose. The Host rebroadcasts the pose, and the Guest is not snapped back.
**Live plans:** `physics_sync`.
**Done:** E2E green, cold live PASS quoted, `PHY-02` moved to PENDING. Change "Toys and other moving objects" in the Site Checklist.
