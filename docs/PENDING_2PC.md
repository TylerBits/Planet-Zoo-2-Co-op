# Pending 2-PC Verification

Fixes coded and solo-verified (offline + live `PlanetZoo2.exe`), awaiting confirmation between two real Steam PCs. Check off and remove once verified in 2-PC playtest.

## P0 — Crashes, Session & Boot
- [ ] **CRASH-01** — Confirm `crash_*.log` is written on a real 2-PC crash (no false-positive dumps during normal play).
- [ ] **BLD-13** — Non-DLC Guest stays stable when Host places DLC premades, groups, or scenery parts (skipped cleanly with log).
- [ ] **BLD-14** — Simultaneous Host + Guest decoration place/delete spam syncs without crash or stale-part errors.
- [ ] **TER-02** — Host terrain push/sculpt while Guest is building/previewing does not crash Guest.
- [ ] **NET-06** — Host opening Trade Center / Animal Market / Research / Map does not kick Guests or resend baseline save on return.
- [ ] **NET-08** — Game relaunches cleanly on Steam on first attempt after a crash (no multi-attempt hang).
- [ ] **NPC-02** — Guest hires staff via `StaffPlacement` and right-clicks to exit: spawns once on Host (no preview ghost duplicate) and Guest does not crash.

## P1 — Sync, Lobby, UI & Performance
- [ ] **BLD-18** — Copy a decoration selection, move and place it while the partner builds: no crash (crashed on v0.6.2; guard shipped in v0.6.3).
- [ ] **UI-04** — Invite button returns next to a friend who joined and then left (offline tested only).
- [ ] **NET-07** — Host quitting or Alt+F4 disappears promptly from Guest's Join Friends list.
- [ ] **UI-03** — Main-menu multiplayer UI auto-recovers on next launch after a crash (no reinstall needed).
- [ ] **PERF-03** — 30 s simultaneous Host + Guest terrain sculpting runs smoothly without heavy lag.
- [ ] **BLD-15** — Moving sloped paths between Host and Guest preserves continuity with no vertical jumps.
- [ ] **AVA-03 / AVA-08** — Host sees Guest name tags (and vice versa) consistently across build/explore/vehicle/lobby transitions on real P2P (v0.6.2).
- [ ] **BLD-16** — Guest-placed Null barriers appear on Host as habitat boundaries.
- [ ] **UI-01** — Co-op / Join Friends UI appears reliably on main menu after closing and reopening the game.
- [ ] **BLD-08** — Elevated/sloped path placement does not flicker, rubberband, or stack duplicates.
- [ ] **BLD-05** — Moving objects while partner is building does not rubberband moved objects back.
- [ ] **BLD-09** — Full blueprint / scene uniform scaling syncs cleanly in both directions (Host <-> Guest).
- [ ] **VEH-05** — Both players see each other driving after placing a Research Vehicle Outpost.

## P2 / P3 — UX, Undo & Runtime Perf
- [ ] **AVA-04** — Guest receives Host's initial run speed immediately upon joining.
- [ ] **AVA-05** — Host toggling "Hide Names" hides/shows overhead name tags on Guest's screen.
- [ ] **PERF-01** — 10-minute 2-PC playtest frametime matches v0.5.0 baseline (no `SpatialDatabase`/`DriftSync` lag).
- [ ] **PERF-02** — Rapid 500+ part nature stamp placement syncs smoothly without queue stalls.
