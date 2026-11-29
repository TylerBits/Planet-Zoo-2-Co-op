# Batch 4 - Building & Water (`BLD-05`)

**Recommended Model / Effort:** Opus (Medium)  
**Primary Scope:**
- `src/ovl_mod/pz2coop.buildsync.lua`
- `src/ovl_mod/pz2coop.watersync.lua`
- `src/ovl_mod/pz2coop.autotest.lua`

**Protocol Reference (`docs/NETWORK_PROTOCOL.md` & `docs/ARCHITECTURE.md` §3.C-D):**
- `0x20` (`ACTION_PLACE_OBJECT`, Channel 0 Reliable): building groups (blueprint + AABB centre), loose parts (resource name + pos + yaw/pitch/roll), premade blueprints (`k = "bp"`).
- `0x21` (`ACTION_DELETE_SPATIAL`, Channel 0 Reliable JSON): `{h, x, y, z (cm), r (mm), k = "p", n, p}`.
- `0x22` (`ACTION_PATH_STAMP`, Channel 0 Reliable): also carries water/lake add/remove (`pz2coop.watersync.lua`, diffing `gameterrain:GetAllLakes()` on `LakeUpdate`).

**Critical Engine Lessons (`docs/HANDOFF.md`):**
- Do **not** create new single parts in our own `api.undo` change list (crashes at `PlanetZoo2.exe+0x71675e4`). Use `editMode:RequestUndoOperation`.
- The engine allows only **one** preview and **one** loaded-blueprint slot at a time.
- Remember `BuildSync.IsPremadeQuiet` suppresses duplicate piece sends around premade blueprint commits-verify it isn't over-suppressing normal builds.

---

## Bugs in This Batch

- [~] **[BLD-05] [Medium] Water Pump Appears Then Disappears on Host While Guest Edits It**
  - **Observed:** When the Guest edits a water pump, it briefly appears on the Host's screen and then vanishes.
  - **Investigation targets:**
    - Suspect a race between edit preview/commit (`0x20`) and move/delete (`0x21`) spatial-key cleanup, or an echo-guard/undo-operation rollback deleting the newly placed pump on the Host.

---

## Results (2026-11-29, live solo loopback, plan `build_water` + `build_water_career`)
- **BLD-05 fix (partly live):** a settle caused only by the friend's change re-keyed every seen object, including a part the
  player had picked up and was still moving, and sent it as a delete, so the friend's copy vanished mid-edit. Remote-only
  settles now only record the friend's objects. Also, a facility's footprint changing the path volume right after a remote
  apply was sent back as the player's own path region (seen live before the fix); RegionSync now ignores changes at spots
  BuildSync just applied (`bw_no_echo` PASS, `bw_pump_edit` PASS). The exact held-in-hand-while-a-friend-builds case is not
  automated: needs a 2-PC check.

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification (`tools/test_live_game.py`); quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"`).
3. Commit atomically (`fix(build,water): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.
