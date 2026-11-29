# Batch 4 - Building, Scaling, Scenery, Signs, Shops & Water (`BLD-01`-`BLD-06`)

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

- [x] **[BLD-01] [High] Object Resizing / Scaling Does Not Sync**
  - **Observed:** Scaling/resizing objects does not replicate to the other player.
  - **Investigation targets:**
    - `docs/ARCHITECTURE.md` §3.C notes loose parts currently transmit resource name + position + yaw/pitch/roll. Check if scale is omitted from `0x20` serialization/deserialization and whether scaling an existing placed part triggers a commit/edit packet at all.
    - Verify the exact scale getter/setter API in `decompiled_lua/vanilla/` before modifying `0x20` JSON fields.

- [x] **[BLD-02] [High] Decorations (Tables, Seats, etc.) Do Not Sync to Other Player**
  - **Observed:** Placed decorations like tables and seats fail to appear for the other player.
  - **Investigation targets:**
    - Check why functional scenery/decorations (picnic tables, benches, seats-note `pz2coop.actions.lua` also interacts with these) are skipped, filtered, or fail to replay in `pz2coop.buildsync.lua` (check `RequestUndoOperation` failure reasons or part classification).

- [x] **[BLD-03] [High] Shops Do Not Appear When Guest Places Them (Career Mode)**
  - **Observed:** Shops placed by the Guest do not appear on the Host's game when tested in Career Mode.
  - **Investigation targets:**
    - Check how shop/facility placement commits (building group vs. facility entity vs. premade blueprint) and whether Guest → Host sends or Career Mode filters drop shops in `pz2coop.buildsync.lua`.

- [x] **[BLD-04] [High] Water System Not Syncing**
  - **Observed:** Water system changes fail to synchronize between players.
  - **Investigation targets:**
    - Audit **both** subsystems:
      1. **Lakes (`pz2coop.watersync.lua` / `0x22`):** Check why `LakeUpdate` diffing (`gameterrain:GetAllLakes()`) or lake replay fails in 2-PC play.
      2. **Water utility / treatment / piping system:** Check `decompiled_lua/vanilla/` to see how water treatment facilities, water-pipe connections, or clean-water coverage states work and whether they require dedicated sync beyond `pz2coop.watersync.lua`.

- [~] **[BLD-05] [Medium] Water Pump Appears Then Disappears on Host While Guest Edits It**
  - **Observed:** When the Guest edits a water pump, it briefly appears on the Host's screen and then vanishes.
  - **Investigation targets:**
    - Suspect a race between edit preview/commit (`0x20`) and move/delete (`0x21`) spatial-key cleanup, or an echo-guard/undo-operation rollback deleting the newly placed pump on the Host.

- [x] **[BLD-06] [Medium] Sign Graphics Do Not Show on Other Player's Game**
  - **Observed:** Signs placed by one player sync without their chosen/custom graphic on the other player's screen.
  - **Investigation targets:**
    - Search `decompiled_lua/vanilla/` for sign/billboard image/texture property APIs (e.g., `tWorldAPIs.scenery`, sign/screen edit components) and determine whether sign media is serialized inside blueprints or must be explicitly replicated in `0x20` metadata.

---

## Results (2026-11-29, live solo loopback, plan `build_water` + `build_water_career`)
- **BLD-01 fixed (live):** a part's key and `0x20` packet now carry its scale (`scenery:GetPartScaleData`, `sc` x1000), so
  placing at a scale and re-scaling a placed part both reach the friend (`bw_scale_place`: mirrorScale=1.6, `bw_scale_edit`:
  mirrorScale=0.8). Before: mirrorScale=1.0 and a re-scale sent nothing.
- **BLD-02 not reproducible on current code (live PASS):** benches and picnic tables (path extras `SO_Bench_01`,
  `SO_PicnicTable`) sync (`bw_bench`, `bw_table`). Most likely the QA build dropped every friend's single part while the
  receiver was on foot (ANI-04, fixed in bbcbed0). Placement snapped onto a path is not covered by the test.
- **BLD-03 not reproducible on current code (live PASS):** shops sync in Sandbox (`bw_shop`), with the receiver on foot
  (`bw_shop_walking`), and in the Career zoo on foot (`build_water_career --case bw_shop_replay`). Same likely cause as
  BLD-02 (bbcbed0). A Career refusal seen during testing was `bTerrainEditFailed` because the +50 m mirror spot fell inside a
  habitat (test location, not sync; fail reasons of remote editor commits are now logged).
- **BLD-04 fixed (live):** the water treatment network (plumbing tool: junctions, pipes, deletes) ran outside the undo
  system and was never sent. `pz2coop.watersync.lua` now hooks the tool's own methods and replays them by node position
  (`0x22 k = "plumb"`; `bw_pipe`, `bw_pipe_delete`). Filters/pumps are parts and sync (`bw_pump_place`). Lakes unchanged.
- **BLD-05 fix (partly live):** a settle caused only by the friend's change re-keyed every seen object, including a part the
  player had picked up and was still moving, and sent it as a delete, so the friend's copy vanished mid-edit. Remote-only
  settles now only record the friend's objects. Also, a facility's footprint changing the path volume right after a remote
  apply was sent back as the player's own path region (seen live before the fix); RegionSync now ignores changes at spots
  BuildSync just applied (`bw_no_echo` PASS, `bw_pump_edit` PASS). The exact held-in-hand-while-a-friend-builds case is not
  automated: needs a 2-PC check.
- **BLD-06 fixed (live):** custom screen images from the game's own set and sign text/font are part of the part key and
  packet (`bw_screen_texture`, `bw_sign_text`). The texture goes on with a second edit of the placed part (set on a part
  being created it was ignored). Images from the player's own image folder are not transferred (receiver skips them).

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification (`tools/test_live_game.py`); quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"`).
3. Commit atomically (`fix(build,water): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.
