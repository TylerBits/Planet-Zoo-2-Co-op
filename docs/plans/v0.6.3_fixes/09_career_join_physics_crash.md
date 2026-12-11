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
