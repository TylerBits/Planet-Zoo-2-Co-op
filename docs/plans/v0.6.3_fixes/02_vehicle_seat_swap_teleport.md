# 02 — Seat-swap teleport & peer-unstable vehicle keys (`VEH-13`, `VEH-09`, `VEH-10`)

**Symptom:** When the friend driver gets out, the car stays in the right place. When they swap seats inside the car into the Driver seat, the car teleports back to the Research Outpost.
**Evidence:**
- Host known keys `2364,-1308,-22291; 3964,-1308,-23491`; Guest known keys `2364,-1308,-22690; 3964,-1308,-23890`. Same cars, **z differs by 399 cm** on both outposts.
- Both peers log `vehicles: vehicle_key_miss (seat): vid=...` (host `diag.log`, guest `diag.prev.log`). Guest log: `swapped seat 4 -> 1 (Driver)`.
- `VEH-10`: host `remote change refused by the editor, reasons: ...bMultipleOutposts...`, then `remote placement not applied`.
**Suspected cause:** `VehicleKey` (`pz2coop.vehicles.lua:686`) anchors on `vehicles:GetSpawnPoint(car)`. Each peer's car can sit on a different spawn slot of the same outpost (slots about 4 m apart), so the zero-ID key is not peer-stable (rule 3). A seat swap re-sends the key. The peer misses it and falls back to the outpost spawn.
**Tier-1 test first:** offline vehicles test. The same outpost with the car on spawn slot A (host) and slot B (guest) must give an identical vid. A seat swap into Driver keeps the car pose.
**Fix direction:** key = outpost (parent) anchor + deterministic car order (sorted slot index or creation order), not the per-peer spawn point. Then re-check `VEH-09` (exit teleport) and the `VEH-10` refusal with the same key.
**Live plans:** `vehicle_coop`, `avatar_ui` (`vehicle_bounds` is flaky at 70%: rerun once, cold, before investigating).
**Done:** tests green, cold live PASS quoted, `VEH-13` (+ `VEH-09` if covered) moved to PENDING.
