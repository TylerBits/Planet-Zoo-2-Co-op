# 07 — Seating Rubberband: Single Chairs (Stand-Up) & Benches (Sit + Stand)

- **Priority:** P2 (Polish)
- **IDs:** `AVA-07`
- **Dependencies:** Doc 06 (both edit `pz2coop.presence.lua`)
- **Target commit:** `fix(seats): eliminate stand-up rubberband on chairs and sit/stand rubberband on benches`

## Issues
- **`AVA-07`:** Sitting down on a single chair works cleanly, but **standing back up rubberbands**; on **benches**, it rubberbands on **both sitting down AND standing back up**.

## In-Scope Files & Pointers
- `src/ovl_mod/pz2coop.actions.lua` — local sit/stand state machine, entry/exit coordinate calculation, `CompleteSeatExit` call, remote `action` sit/clear packet emission & playback.
- `src/ovl_mod/pz2coop.seats.lua` — single-chair vs multi-seat bench seat discovery, slot world transform, approach/entry offset geometry, NPC occupancy checks (do NOT regress NPC seat blocking!).
- `src/ovl_mod/pz2coop.presence.lua` — `tSeatOverride` (L186), `tSeatExitHandoff` (L187), `nSeatExitGraceUntil` (L188), `CompleteSeatExit`, `WalkingCamera.Advance` suppression, `UpdateFriend` (L1232–1289), `ApplyThirdPerson` (L1515–1525), `SendPose` (L795).
- `tools/test_actions.py`, `tools/test_presence.py`, `src/ovl_mod/pz2coop.at_seats.lua`, `pz2coop.at_players.lua`, `pz2coop.at_avatar_ui.lua`.
- **Out of scope:** Name tags & step height (Doc 06), vehicles (Doc 05).

## Investigation & Fix Steps
1. **Contrast single chair vs bench (the key clue!):**
   - Single chair sit-down is smooth, bench sit-down rubberbands -> compare how `pz2coop.seats.lua` & `pz2coop.actions.lua` compute seat target pose, local camera/avatar transition, and `Flag_Prop` collision for a single chair vs a multi-slot bench (e.g. bench bounding box / `Flag_Prop` sweep pushing the avatar back out during the sit approach or slot offset mismatch between `WalkingCamera` and `tSeatOverride`!).
2. **Trace stand-up rubberband (affects BOTH chairs and benches):**
   - Inspect `CompleteSeatExit` and the exact 1–5 frames after `tSeatOverride` clears:
     - Does `WalkingCamera.Advance` still hold pre-sit position or overwrite the seeded `tSeatExitHandoff` on the next engine tick?
     - Does `SweepAndSlide` / `ResolveFenceCollision` / bench `Flag_Prop` collision push the player right back into/away from the chair/bench on the first frame after `nSeatExitGraceUntil` (0.30 s) or even *during* the exit frame?
     - On the remote peer's screen, does `SendPose` (L795) briefly emit the old seat XYZ or raw `WalkingCamera` XYZ before `tSeatExitHandoff` settles, causing a 1-frame snap back and forth?
3. **Verify both 1P and 3P + remote observer:**
   - Record per-frame local camera/avatar XYZ and remote peer XYZ during sit-in (0..1 s) and stand-up (0..1 s) in `at_seats` / `at_players`. Assert monotonic smooth progression with zero backward jump (`> 0.15 m` reversal) on BOTH single chair and bench.
   - Preserve NPC-occupied seat blocking (v0.6.1 confirmed positive).

## Verification
- **Offline:** `python tools/run_all_tests.py --quiet` (`test_actions`, `test_presence`).
- **Live cold:** `python tools/test_live_game.py --plan seats --quiet`, `--plan players --quiet`, `--plan avatar_ui --quiet` (add per-frame monotonic sit/stand check for both single chair AND 2-seat bench).
- **2-PC only (flag explicitly):** Both local feel and remote observer smoothness on single chair stand-up and bench sit + stand.

## Done Criteria
- [ ] Offline tests pass
- [ ] Cold `seats`, `players` & `avatar_ui` pass with verbatim `AUTOTEST_CHECK ... PASS` quoted
- [ ] `docs/BUGS.md`, `docs/FEATURE_STATUS.md` (+ `build_status_site.py`), and `README.md` updated
- [ ] Clean atomic commit
