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

- [ ] **[BLD-01] [High] Object Resizing / Scaling Does Not Sync**
  - **Observed:** Scaling/resizing objects does not replicate to the other player.
  - **Investigation targets:**
    - `docs/ARCHITECTURE.md` §3.C notes loose parts currently transmit resource name + position + yaw/pitch/roll. Check if scale is omitted from `0x20` serialization/deserialization and whether scaling an existing placed part triggers a commit/edit packet at all.
    - Verify the exact scale getter/setter API in `decompiled_lua/vanilla/` before modifying `0x20` JSON fields.

- [ ] **[BLD-02] [High] Decorations (Tables, Seats, etc.) Do Not Sync to Other Player**
  - **Observed:** Placed decorations like tables and seats fail to appear for the other player.
  - **Investigation targets:**
    - Check why functional scenery/decorations (picnic tables, benches, seats-note `pz2coop.actions.lua` also interacts with these) are skipped, filtered, or fail to replay in `pz2coop.buildsync.lua` (check `RequestUndoOperation` failure reasons or part classification).

- [ ] **[BLD-03] [High] Shops Do Not Appear When Guest Places Them (Career Mode)**
  - **Observed:** Shops placed by the Guest do not appear on the Host's game when tested in Career Mode.
  - **Investigation targets:**
    - Check how shop/facility placement commits (building group vs. facility entity vs. premade blueprint) and whether Guest → Host sends or Career Mode filters drop shops in `pz2coop.buildsync.lua`.

- [ ] **[BLD-04] [High] Water System Not Syncing**
  - **Observed:** Water system changes fail to synchronize between players.
  - **Investigation targets:**
    - Audit **both** subsystems:
      1. **Lakes (`pz2coop.watersync.lua` / `0x22`):** Check why `LakeUpdate` diffing (`gameterrain:GetAllLakes()`) or lake replay fails in 2-PC play.
      2. **Water utility / treatment / piping system:** Check `decompiled_lua/vanilla/` to see how water treatment facilities, water-pipe connections, or clean-water coverage states work and whether they require dedicated sync beyond `pz2coop.watersync.lua`.

- [ ] **[BLD-05] [Medium] Water Pump Appears Then Disappears on Host While Guest Edits It**
  - **Observed:** When the Guest edits a water pump, it briefly appears on the Host's screen and then vanishes.
  - **Investigation targets:**
    - Suspect a race between edit preview/commit (`0x20`) and move/delete (`0x21`) spatial-key cleanup, or an echo-guard/undo-operation rollback deleting the newly placed pump on the Host.

- [ ] **[BLD-06] [Medium] Sign Graphics Do Not Show on Other Player's Game**
  - **Observed:** Signs placed by one player sync without their chosen/custom graphic on the other player's screen.
  - **Investigation targets:**
    - Search `decompiled_lua/vanilla/` for sign/billboard image/texture property APIs (e.g., `tWorldAPIs.scenery`, sign/screen edit components) and determine whether sign media is serialized inside blueprints or must be explicitly replicated in `0x20` metadata.

---

## Batch Exit Criteria
1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and run live autotest verification (`tools/test_live_game.py`); quote verbatim `AUTOTEST_CHECK ... PASS` lines (or mark `"offline only, NOT verified in game"`).
3. Commit atomically (`fix(build,water): ...`) and mark completed IDs in `docs/BUGS_0.4.md`.
