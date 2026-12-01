# Why edits are still lost or differ, and the plan

Read first: [master plan](../FOUR_PLAYER_PLAN.md). State: commit `0da889a` (2026-12-01), after step 2.
This file corrects the claim "A5, A8 and A9 are closed" made after step 2. Sections 1 and 2 describe commit `0da889a`.

**Corrected since (offline cases, failing before):** R1 `case_r1_premade`, live `bq_premade_outside`; R2 `case_r2_*`; R3
`case_r3_missed_delete`; R4 `case_r4_areas`; R6 `case_r6_order`; R7 (no case: the simulator has no lakes).
**Closed offline since:** R5 (margin now 5 m), R8, R9, R10, A2-A4 (step 3). **Open limits:**
- R1: an own edit inside a blueprint's box in the 3 s after it is still withheld (at most 10 s while pieces keep arriving).
- R2: recovery is by hand. The edit stays where it is, host and author are told, and Resync asks first. Without a
  comparison of zoos (A6) only failures the mod itself notices are reported.
- R3: an object more than 60 cm off, or one of several, is reported instead of deleted.
- R4: height stamps and lakes still have no area; the 5 m margin (R5) applies to the rest.

**Evidence levels.** *Simulator*: reproduced with the four-peer simulator (`tools/test_four_peer_e2e.py`, probes of
2026-12-01). It models the mod's logic, not the engine. *Code*: read in the source, not reproduced. *Live*: seen in the game,
solo. Nothing here was seen between PCs.

## 1. Summary
| ID | What goes wrong | Evidence | Severity |
|---|---|---|---|
| A2 | Two players redraw one path: one ends with the other path | Simulator | High, step 3 |
| A3 | Push and flatten on one spot: heights differ | Simulator | High, step 3 |
| A4 | Two players move one object: two copies | Simulator | High, step 3 |
| R1 | After a whole blueprint, every further placement in the zoo is withheld while the player keeps building | Simulator | **Critical** |
| R2 | The host cannot apply a guest's edit; the advised Resync deletes that edit everywhere | Simulator | **Critical** |
| R3 | A delete that finds no object counts as done; the object stays on that PC, nobody is told | Simulator | High |
| R4 | Jobs without an area make the whole zoo count as remote while they commit | Simulator | High |
| R5 | Own edits within 25 m of a remote commit, and 0.5 s after, are withheld | Simulator | Medium |
| R6 | Terrain stamps overtake earlier brush strokes, even from one player | Code | Medium |
| R7 | A refused lake beside another lake counts as "already there" | Code | Medium |
| R8 | Own lakes within 1.5 s of a remote lake are withheld | Code | Low |
| R9 | Animals, exhibits, staff and research are tried once and can run before the habitat they need | Code | Medium |
| R10 | An object's footprint change is taken for an own path edit; the capture then undoes the wrong edit | Live | Medium |

They come from five causes.

## 2. Root causes

### Cause 1: edits apply at once, but everyone does not apply them in one order (A2, A3, A4)
A player's own edit is in their zoo at once. Other players' edits arrive later. The host numbers every edit
(`nextOp`, `peer_hub.hpp:273`), but `cb_.deliver` (`:264`) does not pass that number on, so Lua cannot compare (flaw A1).

| Case | Result on [host, Ann, Bob, Cid] | Reading |
|---|---|---|
| A2, Ann draws A, Bob draws B | B, B, **A**, B | Order is A, B. Bob applied his own B first, then A |
| A3, Ann pushes, Bob flattens | 1, 1, **3**, 1 | Order is push, flatten. Bob flattened first |
| Host draws H, Ann draws A (3 delays tried) | A, **H**, A | Order is H, A. Ann applied A first |
| A4, Ann and Bob move one bench | two benches on all four | See below |

**Finding:** in these cases only the author of the *later* edit is wrong. Everyone else receives the edits in order.
So a repair of a path usually needs to go to one player. Exception (*code*): a guest's edit can wait in the host's job queue while
the host makes an own edit. Then the host is the wrong one, and a repair from the host's state must go to everyone.

A4 is different: a move is sent as an unlinked delete and place (`Emit`, `buildsync.lua:665`). The second delete finds nothing at the
old place, and both places land. All four zoos match, so a comparison of zoos (A6) will **not** find it.

### Cause 2: "whose edit is this" is answered by time and area, not by identity (R1, R5, R8, R10)
The engine reports a commit without naming its author. The mod guesses from windows:
- **R1.** `nPremadeUntil` opens a 3 s window after a whole blueprint. `Emit` (`buildsync.lua:675`) absorbs *every* placement in it, anywhere
  in the zoo, and each absorbed placement extends the window by 3 s. A remote blueprint also absorbs deletes. Paths, fences
  and lakes are held back too (`IsPremadeQuiet`).
  Probe: 8 parts, one every 2 s, 400 m from the blueprint. Reached the host: **0 of 8** (own blueprint), **0 of 8** (remote). Control: 8 of 8.
  The "3 s" limit stated after step 2 was wrong: there is no upper limit. It existed before step 2; step 2 left it in.
- **R5.** `InRemoteArea` uses a 25 m margin. Probe: own part at 10 m and 24 m not sent, at 40 m sent.
- **R8.** `OnLakeUpdate` ignores changes for 1.5 s, then `RefreshSnapshot` learns whatever exists as already shared.
- **R10.** A placed or moved facility changes the path volume. `OnSpatialChanged` takes that for a path edit, sends "0 chunks, area now empty", and
  `Yielding_CaptureBefore` undoes the newest edit, which is the facility's, not a path. Live: `bw_pump_edit` sent three moves
  instead of one. `HoldSettle` hides the resend. The false path edit and the wrong undo remain.

### Cause 3: some remote jobs have no area (R4, R6)
Terrain, water and the path height correction (`CorrectPathHeight`, `regionsync.lua:1380`) call `QueueRemote` without `_tArea`. Then:
- `InRemoteArea` answers "remote" for the whole zoo. Probe: a part placed 400 m away was not sent with no area, and was sent with one.
- `NextRunnableJob` cannot keep their order against other jobs.
- Terrain has its own two queues, and `PumpRemoteQueue` serves stamps before strokes (R6).

### Cause 4: "nothing to do" and "could not do it" are not separated (R3, R7)
- **R3.** Step 2 changed "delete found no object" from `apply failed` to `already gone`, which needs no repair. Probe: the
  copy on Bob's PC was 40 cm off (the search radius is 25 cm); Bob keeps the object, `NeedsRepair` is false.
- **R7.** On a retry, `Job_ApplyAddLake` accepts any lake within 3 m (`c_nRemoveSearchRadiusM`) as its own.

### Cause 5: recovery assumes the host is right, and covers only some kinds (R2, R9)
- **R2.** `_OnRepairNeeded` on the host marks all guests and tells the host to use Resync. The host's zoo is the one that lacks the edit.
  Probe: has the rock before: [no, yes, yes]; after the Resync as advised: **[no, no, no]**.
- **R9.** Animal, exhibit, staff and research jobs use `QueueJob`: no area, no retry, no repair. A job can overtake the habitat it
  needs, log "no exhibit found near" or "no habitat found near", and end.

### Why the tests missed this
- Step 2's cases were written from the flaw list. No case covered whole blueprints, jobs without an area, or recovery on the host.
- `case_a5_repair` fails a *guest*, never the host.
- The simulator has no habitats, lakes, whole blueprints, stamps or undo history.
- A6 (comparison of zoos) does not exist, so a lost edit is silent.

## 3. Plan
One task per session, one commit each. Write the failing case first. A task is done when its case passes, offline tests pass and the plans named
by the Stop hook pass. Do these before step 3: the conflict repair of step 3 reuses the areas, identities and recovery below.

### Task 2.4: record the flaws (done)
Turn the probes into `flaw_r1` to `flaw_r5` in `KNOWN_FAILURES` (the numbers above are the expected results). Add `flaw_a2_host` for
the host as the wrong player. Reopen A5, A8 and A9 in the master plan and replace its "Known limits" with a link to this file.

### Task 2.5: whole blueprints (R1) (done)
PROBE (`tools/eval_probes/premade_box.lua`, 9 blueprints placed): pieces commit within 0.1 s and at most 4.1 m outside the box of the
control points (65 % of its half size), so the box is doubled plus 5 m. Large habitats were refused by the test ground: not measured.

- Absorb only objects inside the blueprint's box, never by time alone. Measure the box from the move object before the commit.
- Only pieces inside the box extend the window; cap the window at a fixed time.
- Paths, fences and lakes: same box. Absorb no delete outside it.
- **PROBE:** is the move object's box complete (roof net, loose parts, water) before the commit? Fallback: the box of the pieces
  seen so far plus a margin.
- Live: `mirror_place` (aquarium cases) and a new case: place a whole blueprint, then 5 parts outside it; all 5 are sent, no piece is
  sent twice.

### Task 2.6: recovery without loss (R2) (done, difference kept; the author makes the edit again instead of an automatic resend)
- A failure on the host must not lead to a Resync from the host. The host asks the author to send the edit again, then retries.
- If that fails too, tell the host and the author which edit is missing, and say that a Resync will remove it. The host decides.
- An own edit that could not be sent: tell the author the same; do not mark the author for Resync.
- **Decision for the user:** after the second failure, keep the difference (recommended) or remove the edit on every PC.

### Task 2.7: deletes and lakes (R3, R7) (done)
- Count "already gone" only if this PC deleted that object, or received its delete, recently. Otherwise search again within
  a wider radius with the same name; one match: delete it. None or several: ask for a repair.
- Lakes: compare with the lakes that existed before the first attempt, not with any lake nearby.

### Task 2.8: every job has an area, terrain has one order (R4, R6) (done except lakes and height stamps)
- Strokes: the box of their dabs. Stamps: position and size. Path height correction: the area of its path. Lakes: **PROBE** for the
  real extent; fallback: the blocked "whole zoo" only for lakes.
- One terrain queue in arrival order. A waiting area blocks later jobs that touch it, as for parts.

### Task 2.9: identity instead of margin (R5, R8, R10) (done; R5 by a margin of 5 m, inside it own parts are still withheld)
- Parts and groups: collect the IDs that the remote job creates or edits (preview groups, the created part) and match commits
  by ID. Keep the area only for changes the engine reports without an object, with a margin as small as the live plans allow.
- Lakes: learn only lakes near the remote one; send the rest.
- R10: before sending an empty path area, check that this PC knew chunks there. Run `Yielding_CaptureBefore` only for a commit made
  by a path tool, so it cannot undo another edit. Reproduce live first (`bw_pump_edit` with a check that no path is sent).
- Keep zero echoes: the four-peer echo counts and `mirror_place` must stay clean. An echo is worse than a held edit.

### Task 2.10: animals, staff, research (R9) (done)
Give these jobs the area of their habitat or exhibit so they wait for it, and use `FinishRemote` (retry, then repair). Check for the
animal or staff member before each retry.

### Then step 3, with these changes
- 3.1 first (pass `op` to Lua). Nothing else in step 3 works without it.
- 3.2: the author of the later edit needs the repair. If that is the host, everyone does.
- 3.5 (moves) does not depend on the zoo comparison, which cannot see A4.
- 3.4 (terrain) still needs its PROBE. Without it, report the area and let the host decide.

Step 4 stays the safety net for what is still unknown. Step 5 needs the user's limits, step 6 needs 3-4 PCs, and the two-PC test of step 1 is open.

### Order
| # | Task | Why here | Needs |
|---|---|---|---|
| 1 | 2.4 | Failing cases first | - |
| 2 | 2.5 | Loses most in normal play | Live PROBE |
| 3 | 2.6 | The advice shown to the host deletes work | User decision |
| 4 | 2.7, 2.8 | Independent repairs; 2.8 is needed by 2.9 | Live PROBE (lakes) |
| 5 | 2.9, 2.10 | Riskiest change (echoes), so after the areas exist | Live |
| 6 | 3.1-3.5, then 4 | As planned | Live PROBEs |

## Exit criteria
`case_r1` to `case_r6` pass (done; R5 has no case yet), the live cases of 2.5 and 2.9 pass, echo counts are zero, and no path ends an edit as
"done" without the object being in the expected state. Until then, do not describe step 2 as "no lost edits".
