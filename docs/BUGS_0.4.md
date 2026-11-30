# PZ2-Coop v0.4 - 2-PC QA Bug Tracker

**Test Configuration:** 2-PC Live Steam P2P (1 Host, 1 Guest)  
**Modes Tested:** Sandbox & Career Mode *(Career sync via `pz2coop.careersync.lua` is intentionally supported per `docs/ARCHITECTURE.md` §4 and `docs/HANDOFF.md`; only Franchise is disabled).*  
**Terminology:** **Guest** = connecting co-op player (NOT Zoo Guest NPCs).

---

## ✅ Confirmed Working Baseline (Do Not Regress)
- **Career Mode Objectives (`pz2coop.careersync.lua`):** Task/objective updates triggered by the Guest properly sync to the Host.
- **Career Mode Cutscenes (`pz2coop.careersync.lua`):** Cutscenes trigger and play properly on both Host and Guest.

---

## 📦 Execution Batches (Run One Per Clean Session, `/clear` Between Batches)

| Batch | File | Bug IDs | Primary Files | Recommended Model / Effort | Status |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **1. Vehicles** | `docs/bugs_0.4/batch_1_vehicles.md` | `VEH-01`-`VEH-05` | `pz2coop.vehicles.lua`, `pz2coop.avatar.lua` | Opus (High) | `[~]` VEH-02, VEH-05 fixed; VEH-01/03/04 open (see batch file) |
| **2. Session & Ledger** | `docs/bugs_0.4/batch_2_session_ledger.md` | `NET-01`, `NET-02`, `SIM-01`-`SIM-03` | `src/proxy_dll/*`, `managers.pz2coopmanager.lua`, `pz2coop.ui.lua` | Opus (High) | `[~]` NET-02 fixed (live solo); SIM-02 host side live, guest side offline; NET-01, SIM-01 (partial: no sim-clock setter), SIM-03 offline (see batch file) |
| **3. Animals & Staff** | `docs/bugs_0.4/batch_3_animals_staff.md` | `ANI-01`-`ANI-05`, `NPC-01`, `NPC-02` | `pz2coop.animalsync.lua`, `pz2coop.staffsync.lua` | Opus (Medium) | `[~]` NPC-01 fire fixed (live), hire send live; ANI-01 add route live in Career zoo, habitat + aquarium (2-PC untested); ANI-02 fixed offline only; ANI-04 fixed live (friend's parts dropped while host on foot); ANI-05 likely same cause; ANI-03 + staff positions implemented, live solo `mob_sync`, 2-PC untested (see batch file) |
| **4. Building & Water** | `docs/bugs_0.4/batch_4_building_water.md` | `BLD-01`-`BLD-06` | `pz2coop.buildsync.lua`, `pz2coop.watersync.lua` | Opus (Medium) | `[~]` BLD-01/04/06 fixed (live solo); BLD-02/03 not reproducible on current code (live PASS, likely bbcbed0); BLD-05 fixed, held-edit case needs 2-PC (see batch file) |
| **5. Paths & Collision** | `docs/bugs_0.4/batch_5_paths_collision.md` | `BLD-07`, `PHY-01` | `pz2coop.regionsync.lua`, `pz2coop.presence.lua` | Opus (High) | `[~]` BLD-07 fixed (live solo); PHY-01 open: habitat wall never sent (sender side, pre-existing) (see batch file) |
| **6. Avatars & UI** | `docs/bugs_0.4/batch_6_avatars_ui.md` | `AVA-01`-`AVA-03`, `UI-01` | `pz2coop.avatar.lua`, `pz2coop.presence.lua`, `pz2coop.careersync.lua` | Sonnet (Medium) | `[~]` AVA-02 fixed (live solo); AVA-01 fixed (live structural check, look not verified); AVA-03 fixed offline only (2-PC); UI-01 closed, not a bug (stale objectives were unsynced actions: animals into habitats, food stands) |

---

## 🔒 Non-Negotiable Rules for Every Batch (`AGENTS.md`)
1. **Start every session with:** `python tools/agent_status.py`.
2. **Surgical edits only (Rule 1):** Never rewrite unchanged sections of 70-174 KB Lua modules; zero `TODO` placeholders.
3. **Echo suppression & Spatial/UUID identity (Rules 2-3):** Guard all outgoing hooks with `g_IsApplyingRemoteAction`; never rely on raw Entity IDs across peers.
4. **Zero hallucinated Cobra APIs (Rule 7):** Verify every engine call against `docs/LUA_API_MAP.md` or `decompiled_lua/vanilla/` before writing code.
5. **Do NOT re-enable `c_bApplyFences`:** Fence receiving remains `[OFF]` until separately bisected.
6. **Live proof before claiming fixed (Rule 10):** Reproduce with a failing autotest case first where feasible (`python tools/test_live_game.py --plan <plan>`), run `python tools/run_all_tests.py --quiet`, and quote verbatim `AUTOTEST_CHECK ... PASS` lines. Without a fresh live PASS, state `"offline only, NOT verified in game"`.
7. **No release zip (Rule 9):** Dev install (`python tools/build_ovl_mod.py --install`) is allowed after offline tests pass; do **not** run `make_installer.py`.
8. **Atomic commits:** Commit each verified batch cleanly, update checkboxes in this file and the batch file, and update `docs/HANDOFF.md` if verified status changes.

---

## 🚀 Claude Code Launch Prompt (Copy & Swap Batch Filename)

```text
Read `docs/bugs_0.4/batch_1_vehicles.md` and execute ONLY that batch.
Do not read or modify files outside the batch's listed scope unless strictly required by a call site.

Workflow:
1. Run `python tools/agent_status.py`.
2. Grep/inspect only the relevant functions in the target files and `decompiled_lua/vanilla/` (avoid reading whole 100 KB+ files when targeted line ranges suffice).
3. Summarize root causes in <= 10 lines before making edits.
4. Follow AGENTS.md Rules 1-10: reproduce with a failing live autotest where feasible, apply surgical edits, run `python tools/run_all_tests.py --quiet`, run dev install + live verification (`python tools/test_live_game.py --plan <plan>`), and quote verbatim `AUTOTEST_CHECK ... PASS` lines (or explicitly label `"offline only, NOT verified in game"`).
5. Commit verified fixes atomically, mark completed IDs in the batch file and `docs/BUGS_0.4.md`, and stop immediately after this batch.
```
