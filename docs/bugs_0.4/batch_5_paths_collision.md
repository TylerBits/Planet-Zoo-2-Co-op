# Batch 5 - Path Terrain Conforming & Fence Collisions (`BLD-07`, `PHY-01`)

**Recommended Model / Effort:** Opus (High)  
**Primary Scope:**
- `src/ovl_mod/pz2coop.regionsync.lua`
- `src/ovl_mod/pz2coop.presence.lua` *(for `PHY-01` third-person/explore `bIsWildArea = true` collision check)*
- `src/ovl_mod/pz2coop.autotest.lua`

**Strict Guardrails (`AGENTS.md`, `docs/HANDOFF.md`, `agent_execution_plan_path_sync_verification_harness.md`):**
- **Do NOT re-enable `c_bApplyFences`** in `pz2coop.regionsync.lua` (fence apply froze the game 3×; bisect separately).
- Any edits to `pz2coop.regionsync.lua` or `pz2coop.buildsync.lua` are gated by `tools/verify_gate.py` and **require** a live passing run of:
  ```powershell
  python tools/build_ovl_mod.py --install
  python tools/test_live_game.py --plan mirror_place

  ```

* Never weaken, skip, or delete an `AUTOTEST_CHECK` assertion to obtain a PASS (Rule 10).

---

## Bugs in This Batch

* [x] **[BLD-07] [High] Path Has Gap Underneath (Terrain Not Conforming to Path)** - fixed 2026-11-30, live solo (`mp_path_own`/`mp_path_editor` `ground=2/44`, was 12-24 cm). Sender sends ground under path (`tg`) + terrain action (`ta`); receiver conforms before and after the place. Undo ground tolerance 2 -> 3 cm (user approved). 2-PC untested.
* PHY-01 status (2026-11-30): walls placed by the mod DO collide (`fw_wall_walk_block PASS walkZ=-0.39`). Found + fixed a related send bug: a habitat formed in the current session lists only its gate panel (also one built with the vanilla tool), so its blueprint carried just the gate wall. Such habitats now travel as wall pieces + gates and the receiver re-forms them (`fw_habitat_gate_blueprint PASS ... mirror+50m(posts=6 panels=6 habs=1)`, live solo). Test fixes: `fences_water` hosts a room; spot search avoids playable-area edge + paths; `fences_water_career` (Zoo 2) covers water. Original PHY-01 report not reproduced; needs a 2-PC check.
* **Observed:** Synced paths float or have a visible gap underneath because the terrain fails to conform to the path mesh.
* **Investigation targets:**
* Inspect path blueprint replay in `src/ovl_mod/pz2coop.regionsync.lua` (`0x22` `ACTION_PATH_STAMP`, `k = "path"`).
* Check `LUA_API_MAP.md` §4 & §5.2: verify `SetPerformTerrainModificationsModifyVolumes(true)` and `gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true, CheckLakesMode_WhenTerrainCollisionEnabled, false)` on the path placement change list, as well as `by0` vertical alignment and terrain-modification flags during `RegionSync.OnPacket`.
* Add/extend a ground-gap / terrain-conforming assertion in `mirror_place` (`pz2coop.autotest.lua`) if not already covered by `firstDy`/`dy` and `GroundGrid` checks.




* [ ] **[PHY-01] [High] Fences Have No Collisions**
* **Observed:** Fences have no active collision detection during play.
* **Investigation targets (check in this exact order):**
1. **Explore / Third-Person Walking Mode (`src/ovl_mod/pz2coop.presence.lua`):** `docs/HANDOFF.md` explicitly lists *"Minor third-person checks remaining in game: ... `bIsWildArea = true` collision in zoo"*. Check whether `WalkingCamera` / `bIsWildArea = true` disables fence/habitat-barrier collisions for players walking in the zoo.
2. **Premade Blueprints (`0x20 k = "bp"`):** Check if fences placed via premade blueprints lack physics/collision flags after replay.
3. **Do NOT touch `c_bApplyFences = false**`-if the root cause is strictly that synced custom fences aren't applied yet because `c_bApplyFences` is `[OFF]`, confirm that clearly and do not force-enable it.





---

## Batch Exit Criteria

1. Offline suite passes: `python tools/run_all_tests.py --quiet`.
2. Dev install (`taskkill /IM PlanetZoo2.exe /F` → `python tools/build_ovl_mod.py --install`) and live verification passes:
```powershell
python tools/test_live_game.py --plan mirror_place

```


3. Quote verbatim `AUTOTEST_CHECK ... PASS` lines from stdout (verify `build/verify_stamp.json` passes `python tools/verify_gate.py`).
4. Commit atomically (`fix(paths,collision): ...`), update `docs/BUGS_0.4.md`, and update path status in `docs/HANDOFF.md` if all `mirror_place` checks pass.
