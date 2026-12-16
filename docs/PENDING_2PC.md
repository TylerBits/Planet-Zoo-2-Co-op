# Pending 2-PC Verification

Fixes coded and solo-verified (offline + live `PlanetZoo2.exe`), awaiting confirmation between two real Steam PCs. Check off and remove once verified in 2-PC playtest. v0.6.3 2-PC passes (`NET-06`, `TER-02`, `NPC-02`, `BLD-14`, `BLD-16`, `BLD-18`, `VEH-05`, `AVA-04`) moved to `RELEASE_CHECKLIST.md`.

## P0 — Crashes, Session & Boot
- [ ] **CAR-02** — Guest joins Host's Career zoo (`Career_Zoo_02_01`, toys in habitats) with no crash. Fix: guest waits 15 s after load before re-seating toys and never destroys a re-seated body under 10 s old. If it still crashes, send `crash_*.log` (new `thread:` line) and `diag.log` (`re-seat ... destroy` lines name the body).
- [ ] **PHY-03 / CRASH-0.6.6** — Guest in the Host's Career zoo (340 ms ping) places food enrichment 5+ times and plays 30 min: no crash `PlanetZoo2.exe+0x13A77A5E` (reports #15-#19). Fix: one toy is re-seated at most twice, 60 s apart, never within 10 s of a local build commit. Cold `physics_sync` 10/10 PASS (solo).
- [ ] **BLD-22** — Guest builds an aquarium, then presses Ctrl+Z: on the Host the parts go in about one second, not one by one (~0.3 s each). Host diag.log shows `part delete batch (N)` instead of many `remote part delete applied`. Also check the aquarium walls go on both PCs and a premade's ground paint comes back (not reproduced from report #20).
- [ ] **BLD-21** — Guest places three ready-made habitats, one of them very wide (`HAB_Cust_Afri_Hoofstock`, 118 m), then presses Ctrl+Z three times: all three go, with no "another player edited this area". Neither diag.log shows `local fence change` for them.
- [ ] **BLD-20** — Guest places `HAB_Afri_Avian_L` in a zoo that loaded with habitats: Host does not freeze, and Guest's diag.log shows no `local open fence change ... 374 posts` (only `journaled premade fence`). See `BUGS.md`.
- [ ] **LOG-03** — Freeze watchdog: a real freeze (no Lua heartbeat 60 s) writes `crash_*.log` with `trigger: LuaStall` and every thread's stack; long loading screens write none.
- [ ] **ANI-07** — (Birds no longer boxed: confirmed 2-PC in v0.6.5, report #15. Rest still open.) Host opens a bird's transport crate while the Guest's copy is still crated: on the Guest the crate stays put, opens within about 10 s, and the bird then follows the Host's. Also: Host boxes or moves an animal, and the Guest's copy is not thrown to the map centre. Both PCs need the new build. See `BUGS.md`.
- [ ] **CRASH-01** — Confirm `crash_*.log` is written on a real 2-PC crash (no false-positive dumps during normal play).
- [ ] **BLD-13** — Non-DLC Guest stays stable when Host places DLC premades, groups, or scenery parts (skipped cleanly with log).
- [ ] **NET-08** — Game relaunches cleanly on Steam on first attempt after a crash (no multi-attempt hang).

## P1 — Sync, Lobby, UI & Performance
- [ ] **NPC-04** — Host fires a staff member then rehires (Rehire button): Guest sees the staff member again. Fix: Host re-sends a hire when a fired entity turns `WasStaffMemberFired == false`. Live Solo `as_staff_rehire_send` PASS (without the fix: FAIL `copy=nil`).
- [ ] **UI-04** — Invite button returns next to a friend who joined and then left. v0.6.3 release failed after a kick, but the fix (`d671a39`) is not in that release; add a kick test, retest 2-PC — see `BUGS.md`.
- [ ] **NET-07** — Host quitting or Alt+F4 disappears promptly from Guest's Join Friends list.
- [ ] **UI-03** — Main-menu multiplayer UI auto-recovers on next launch after a crash (no reinstall needed).
- [ ] **PERF-03** — 30 s simultaneous Host + Guest terrain sculpting runs smoothly without heavy lag.
- [ ] **BLD-15** — Moving sloped paths between Host and Guest preserves continuity with no vertical jumps.
- [ ] **UI-01** — Co-op / Join Friends UI appears reliably on main menu after closing and reopening the game.
- [ ] **BLD-08** — Elevated/sloped path placement does not flicker, rubberband, or stack duplicates.
- [ ] **BLD-05** — Moving objects while partner is building does not rubberband moved objects back.
- [ ] **BLD-09** — Full blueprint / scene uniform scaling syncs cleanly in both directions (Host <-> Guest).

## P2 / P3 — UX, Undo & Runtime Perf
- [ ] **TER-01** — Ctrl+Z / Ctrl+Y on a shape stamp and a height stamp change both zoos.
- [ ] **NPC-05** — Change a job uniform colour, then one staff member's colour, from each PC (Staff tab and info popup, incl. Apply and Reset): both PCs match. Offline only so far.
- [ ] **SIM-04** — Host changes weather and season; then a Builder friend does, including Shuffle and Reset: both PCs look the same, and natural weather changes on the host reach the friend. A guest (viewer) changing season must not affect the host, with the speed setting on Everyone too. Live Solo `sl_sky` PASS.
- [ ] **SIM-05** — Builder friend changes and resets the time of day in the weather panel: both PCs follow. Fix: the change is sent to the Host (permission: host setting "Who can change time and weather"; try Builders, Everyone and Host only with a guest). Live Solo `sl_friend_tod_request` PASS; the panel click itself is untested.
- [ ] **BLD-19** — Guest places a ready-made habitat (walls, water, ground cut), then presses Ctrl+Z once: on both PCs the scenery, walls and water are gone and the ground is back. Fix: the premade's walls, water and ground join its own undo step; a friend's premade waits until your own premade's 3-10 s window closes. Live Solo `mp_rotated_aviary_premade` PASS. If the Host log shows `remote change refused` for the premade itself, that is a separate apply bug.
- [ ] **TER-03** — Ctrl+Y after Ctrl+Z on your own terrain stroke restores the ground exactly on both PCs. Fix: redo replays the stroke's own dabs instead of flattening to the 2 m after-grid. Live Solo `mp_terrain_redo` PASS (host 1 cm, mirror 3 cm; old code 10 cm).
- [ ] **AVA-10** — Restaurant Station gives no Sit / Dine prompt; restaurant tables still do. Offline only (`test_actions.py`), NOT verified in game.
- [ ] **AVA-11** — Food stall / shop staff doors show no Open Door prompt and stay solid; staff building doors still open. Offline only, NOT verified in game.
- [ ] **FEAT-01** — Host sets Step Height to 1.00 m: both players walk onto a knee-high ledge (0.5-0.85 m, e.g. a sunk primitive cube); at 0.32 m both stop at its face. Live Solo (`avatar_ui --case step`).
- [ ] **AVA-12** — Explore camera: no Donate popup at donation bins, no Read Info popup at info boards, and no avatar animation when opening a door/gate. Offline only (`test_actions.py`), NOT verified in game. Still open from report #20: idle avatar walks in place (suspect: turn-in-place steps in `Avatar.UpdateAnimation`, needs a live repro).
- [ ] **SYNC-01** — Host moves the weather panel's season slider: Guest follows. Not reproduced solo (code path looks right, `sl_sky` passes). Breadcrumbs added: host `sky: host changed season ...`, guest `sky: following host season ...` in `diag.log`. If the guest line is missing, the ledger is not carrying it; if present, the game ignores the override on the guest.
- [ ] **SYNC-04** — Guest builds something on a Career zoo and the host cash stays within $0.00 of the guest after the next ledger (was $0.01 off). Guest compares cash in integer cents since `3c2f2c8`; live solo ledger plans pass, the 1-cent case itself is untested. Look for `ledger: cash overwritten` in the guest `diag.log`.
- [ ] **FEAT-02** — Placeable scenery doors and shutters show no Open Door prompt and their doorways stay walkable; guest gates and staff doors still open.
- [ ] **AVA-05** — Host toggling "Hide Names" hides/shows overhead name tags on Guest's screen.
- [ ] **PERF-01** — 10-minute 2-PC playtest frametime matches v0.5.0 baseline (no `SpatialDatabase`/`DriftSync` lag).
- [ ] **PERF-02** — Rapid 500+ part nature stamp placement syncs smoothly without queue stalls.
- [ ] **SYNC-02** — Education board species/topic edit appears on the other PC (Career zoo); solo `education_career` PASS; needs two PCs.
