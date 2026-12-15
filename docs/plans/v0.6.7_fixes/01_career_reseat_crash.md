# 01 - Guest Career crash after repeated toy re-seat (`PHY-03` / `CAR-02`, P0)

**Symptom:** Guest (client) game crashes in the Host's Career zoo, usually just after placing food enrichment (reports #16 #17 #19, #20 line 11). Four crashes in a row, v0.6.6.
**Evidence** (`build/reports/{16,17,19}/crash_*.log`, `diag.prev.log` tails):
- All three: `0xC0000005 read AV at PlanetZoo2.exe+0x13A77A5E`, `ScenarioCareer Career_Zoo_02_01`, `coop_role: client`, "other thread" (engine worker). Same RVA as report #15.
- Before each crash: the same `en_tennisball_Game` re-seated over and over (`h=14 ... off 15.89 m n=1`, `5.56 m n=2`, `5.26 m n=3`), each time `destroy <ent> (age 10-15 s)`; ping 340 ms so the pose never settles. Then `build sync: local place part ... en_fruit_spike_tree`, `CashSpentMessage`, another `re-seat h=10 destroy`, crash.
- 0.6.6 change (no re-seat while an animal is at the toy) did not stop it.
**Cause (likely, not proven):** guest destroys a physics body while an engine worker thread still reads it; a local enrichment commit changes the animal-interest set at the same moment.
**Code anchors:** `pz2coop.physicssync.lua` (grep `re-seat`, `c_nReseatM`, `c_nJoinReseatHold`, `waits: walker|animal`).
**Tier-1 tests first** (`tools/test_physicssync.py`, must fail on current code):
1. No re-seat starts within ~10 s after a local `build sync: local place part` / part commit.
2. One handle is re-seated at most once per 60 s and at most twice per session; then it is left alone.
3. In `ScenarioCareer` the guest never destroys a body: it moves it (`SetTransform`-style call already used by the file, check `docs/LUA_API_MAP.md` TOC first) or skips.
**Fix direction:** one guard in the shared re-seat starter, not per caller. Log `reseat skipped: <reason>` (rate-limited) so the next report shows what ran. Add last-commit age to the pre-destroy ring line.
**Live plans:** `physics_sync`, `animal_career` (cold, once). Real proof needs 2-PC (340 ms, place enrichment in friend's Career zoo): label "Live Solo" until then.
**If it still crashes:** extend the crash writer to dump bytes around the RIP, then analyze the module offline before guessing again.
**Done:** tests green, cold PASS quoted, `PHY-03`/`CAR-02` moved to `PENDING_2PC.md`.
