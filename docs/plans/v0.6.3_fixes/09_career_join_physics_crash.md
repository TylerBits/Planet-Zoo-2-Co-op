# 09 — Guest crash joining Career zoo during physics re-seat (`CAR-02`, P0)

**Symptom:** Guest's game crashed while opening (joining) the Host's Career zoo (issue #9).
**Evidence** (`build/reports/0.6.3/guest/crash_20261211_111416.log`):
- `exception: 0xC0000005 (EXCEPTION_ACCESS_VIOLATION) at PlanetZoo2.exe+0x13351FEE`, `game_mode: ScenarioCareer scenario=Career_Zoo_02_01`, `coop_role: client (peers=1)`.
- Last lines: `join: zoo is up, applying 20 edit(s) received while it loaded` → a burst of `[PhysicsSync] re-seat h=N old -> new` → `re-seat h=13 waits: walker on old body 722561` → crash.
**Suspected cause:** Guest re-seats (destroys/recreates) physics bodies while the Career zoo is still settling and a walker is still bound to the old body. Same class as the `CAR-01` Career crash note in `docs/BUGS.md`.
**Code anchors:** `pz2coop.physicssync.lua` re-seat path (grep `re-seat`, `waits: walker`), roster bind (grep `phys_roster`).
**Tier-1 test first:** offline test: a roster arriving before the join settles (and with a walker on the old body) does not re-seat until the settle gate opens; a re-seat never destroys a body that a walker still references.
**Fix direction:** gate re-seat on the join-settle signal the manager already uses for `applying N edit(s)`; in Career, never destroy a body with a walker on it (skip instead of wait-then-destroy).
**Live plans:** `physics_sync`, `animal_career`, `join_hold`. Real Career join crash needs a 2-PC retest.
**Done:** offline test green, cold live PASS quoted, `CAR-02` moved to `PENDING_2PC.md`.

## Status (2026-12-12): fixed solo, 2-PC retest pending
- **Sharper evidence:** the crash report's ring buffer has one line more than `diag.prev.log`: `re-seat h=14 done 767597 -> 769028`. The fault followed destroying body `767597`, a body the guest had itself re-seated ~2 s earlier, ~4 s after the zoo loaded.
- **Fix (`pz2coop.physicssync.lua`):** guest starts no re-seat for `c_nJoinReseatHold` = 15 s after the zoo loads (cleared in test-guest mode: no join there), and never re-seats a body younger than `c_nReseatMinAge` = 10 s.
- **New logs for the next playtest:** `re-seat h=N old -> new (<prefab>, off X m, n=K)`; `re-seat h=N destroy <ent> (age X s)` written *before* the destroy; `waits: walker|animal on old body`. Crash reports add `thread: tid=… lua_tid=… (Lua/main thread|other thread)`, which tells a crash inside our Lua call apart from one on a game worker thread.
- **Tests:** `tools/test_physicssync.py` `test_no_reseat_right_after_join`, `test_fresh_reseat_body_not_destroyed_again` (both fail on the old code). Live cold: `physics_sync` 10/10 + `mirror_place` all PASS. `animal_career` / `join_hold` not run (not required by the gate for this file).
