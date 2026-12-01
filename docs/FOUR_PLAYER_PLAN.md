# Four-player building: master plan

Goal: a host and 3 builders edit one zoo together without lost edits, diverging zoos or forced reloads.
Baseline: commit `d13d079` (2026-12-01), protocol v3, `kLobbyPlayers = 2`. Line numbers below refer to that commit;
search for the symbol if they moved.

**Evidence:** the flaws come from reading code. Step 0 reproduced A2-A5, A8, A9 and B1-B6 offline (see "Reproduced offline");
none was reproduced between PCs. Every step starts by reproducing its flaws. If one does not reproduce, record that here
and do not "repair" it.

## Instructions for the agent
1. Read `AGENTS.md`, then this file, then only the step you are on.
2. Do one task per session and commit it. Do not start a step before the previous step's exit criteria are met. If one
   needs more PCs than the user has available, stop and ask.
3. Release builds keep 2 players (`PZ2COOP_LOBBY_PLAYERS` in `src/proxy_dll/CMakeLists.txt`); `make_installer.py` refuses others.
4. Write the failing test first. Never loosen a check (rule 10).
5. Engine behaviour marked **PROBE** is unknown. Test it with an eval probe in the live game before writing code that
   depends on it. Never invent an `api.*` name (rule 7). If the probe fails, use the stated fallback.
6. A solo plan never proves behaviour between PCs. Report "offline only, NOT verified in game" where that applies.
7. Packets are untrusted: validate every new field by type, range and sender. Host-only messages must be refused when they
   come from a guest, in both the DLL and the Lua.
8. Update the status table below and `docs/NETWORK_PROTOCOL.md` in the same commit as the change.

## Steps
| Step | Document | Closes | Status |
|---|---|---|---|
| 0 | [Test base](four_player/step_0_test_base.md) | - | 0.1 and 0.2 done; 0.3 (two-PC baseline, user) open |
| 1 | [Joining and leaving](four_player/step_1_join_leave.md) | B1-B7 | 1.1-1.4 done (B1-B6 closed offline; not proven between PCs); B7 closed offline (`case_b7`); the 2-PC join and Resync test is open (the user has no second PC for now and asked on 2026-12-01 to continue) |
| 2 | [No lost edits](four_player/step_2_no_lost_edits.md) | A5, A8, A9 | done offline (`case_r5_margin`, `case_r10_footprint`, R8 in `test_watersync.py`, R9 in `test_animalsync.py`); not proven between PCs. Limits: [analysis](four_player/analysis_remaining_losses.md) |
| 3 | [Conflicting edits](four_player/step_3_conflicts.md) | A1-A4 | done offline (`case_a2`, `case_a2_host`, `case_a3`, `case_a4*`, `case_conflict_*`); ground repair measured live, solo; fences have no simulator case; habitats and areas over 200 m are reported instead. The 2-PC session is open |
| 4 | [Drift check and viewers](four_player/step_4_drift_viewers.md) | A6, A7 | done offline (`case_a6_*`, `case_a7_viewer`); cost measured live, solo. The 2-PC checks and 30 minutes without a false alarm are open |
| 5 | [Speed](four_player/step_5_speed.md) | C1-C5 | 5.1 log lines and 5.4 done; 5.2, 5.3, 5.5 and 5.6 not done (need measured numbers with 3-4 players; limits to be agreed with the user) |
| 6 | [Raise the cap](four_player/step_6_raise_cap.md) | - | 6.1 done (`build_dll.py --players 4`); 6.2 and 6.3 open (need the PCs) |

Steps 1-3 are required before any 3-PC session. Set `kProtocolVersion` to 4 with the first wire change in step 1. Steps 1-3
all belong to v4, so do not release between them.

## Flaws
### A. Correctness
| ID | Flaw | Where | Result |
|---|---|---|---|
| A1 | The host stamps `op`, but `deliver` does not pass it on | `peer_hub.hpp` `receive` | Lua cannot order edits |
| A2 | Path and fence edits replace a whole area | `regionsync.lua` `OnPacket`, `Job_ApplyPath` | Overlapping edits can end swapped |
| A3 | Terrain dabs depend on order | `terrainsync.lua` | Ground heights can differ |
| A4 | A move is an unlinked delete and place | `buildsync.lua` send path | Two builders moving one object can leave two copies |
| A5 | A remote edit is given up after 30 s, 100 undo retries, or an editor refusal | `Yielding_ModeOperation`, `QueueRemote` | Permanent difference, only logged |
| A6 | No comparison between zoos | - | Nobody notices a difference |
| A7 | A viewer can build locally; nothing is shared | roles | The viewer's zoo differs, also after promotion |
| A8 | Volume changes within 2 m and 3 s of a remote edit are ignored as echoes | `BuildSync.IsNearRecentRemote` | The player's own path or fence edit there can be lost |
| A9 | `bApplying` stays true while a remote job yields over several frames; `SendPacket` then refuses every edit | `QueueRemote`, `Bridge.SendPacket` | An own edit in that window can be lost |

### B. Joining and leaving
| ID | Flaw | Where | Result |
|---|---|---|---|
| B1 | The save goes to every guest | `drainOutgoing` -> `sendLocal` | Every join or Resync reloads everyone |
| B2 | A joiner starts holding edits at `SAVE_LOAD_COMMIT`; the host holds only its own edits while saving | `bridge.lua` `Pump`, `HoldEdits` | Other builders' edits can be lost |
| B3 | `_SendBaseline` returns if a save is already running | `managers.pz2coopmanager.lua:649` | A second joiner can get no save or part of one |
| B4 | `peer_connected` / `peer_disconnected` carry no slot or ID | `steam_p2p.cpp` `onConnected`, `onClosed` | One leaver clears all avatar looks and `bPeerConnected`; names can be wrong |
| B5 | Duplicate edits are skipped by position only | `IsAlreadyThere` | A repeated terrain dab is not recognised |
| B6 | Any leaver clears every remote seat and the remote driver | `Vehicles.OnPeerDisconnected` | Remaining riders lose their seat |
| B7 | A rider's seat is sent on its own `peer_connected` only (`Vehicles.OnPeerConnected`) | `pz2coop.vehicles.lua` | A guest who joins later does not see a riding guest in its seat (found in 1.1, seen in the four-peer simulator; no case yet) |

### C. Speed and workarounds
| ID | Flaw | Result |
|---|---|---|
| C1 | Remote jobs run singly; editor jobs wait 1 s after each own commit | The queue can grow with 3 other builders |
| C2 | Remote applies call `ClearHistory` (engine limit) | The co-op journal must cover more undo cases |
| C3 | The visitor mirror follows one player | Other players see different crowds |
| C4 | Every avatar is drawn in full detail | Unmeasured frame cost |
| C5 | The host uploads each stream once per guest | Unmeasured upload cost |

### Reproduced offline (step 0)
Cases: `flaw_*` in `tools/test_four_peer_e2e.py` (`KNOWN_FAILURES`).
They fail as soon as a flaw stops showing: move the case to `CASES` in the commit that repairs it.
The test zoo models loose parts, path chunks and one ground cell per dab. It proves the mod's logic, not the engine.
Differences from the tables above:
- **A9:** a part placed during a long remote apply never reaches `SendPacket`. Its commit message is counted as the remote
  action's own (`MsgType_PlacementPartCommittedMessage` while `IsApplying`), so task 2.1 must start at detection.
- **B1 and B3 are closed** (task 1.2; selftest `b1`, `case_b1`, `case_b3`).
- **B2 and B5 are closed** (task 1.3; `case_b2`, `case_b2_during_save`, `case_b5`, `case_resync_both_sides` and the cases
  around it). Beyond the step document: a recipient's own edits after the fence come back to it, and it waits for its last
  edits to be sent before it loads. Limits: an edit the host gives up (A5) counts as applied, an edit swallowed during a
  remote apply (A9) is still never sent, and habitat animals are found by polling, so one added in the moment of the save
  can be sent as well.
- **B3** (as recorded in step 0): "no save" did not reproduce. The running save goes to everyone connected, so the second joiner gets it, but it was
  taken before that player connected: edits relayed in between are missing. "Part of a save" was not tested (DLL timing).
- **B4 and B6 are closed** (task 1.1; `case_b4`, `case_b6`). The same task made the mod version mismatch per player
  (`case_version_mismatch`). As recorded in step 0, B4: the cleared avatar looks come back when the players send them again; `bPeerConnected` stays false. The leave
  notice names the guest in the lowest slot, as `emitStatus` reports only that one.
- **A5, A8 and A9** (step 2; `case_a5_*`, `case_a8*`, `case_a9*`): the recorded cases pass, but related losses remain. Causes, what
  is corrected and what is open: [analysis](four_player/analysis_remaining_losses.md).
- **A1, A6, A7, C1-C5** have no case yet; step 0 did not ask for one.

## Design decisions
- **The host is the authority.** Guests still see their own edit at once. The host repairs conflicts afterwards.
- **Joins use a fence**, not position matching: edits before it are in the save, edits after it are held and replayed.
- **`op` is for conflicts only.** The join itself needs no `op`.
- **Terrain is repaired by heights.** `heightstamp` replays a named stamp asset and cannot repair arbitrary ground. Start
  from `SampleGround` / `Yielding_RestoreGround` in `regionsync.lua`.
- **`ClearHistory` stays.** No undo-free commit is known.

## How steps 3 and 4 were done
- **Edit counts instead of `op` (task 3.1):** each edit carries `q` and `b` (`docs/NETWORK_PROTOCOL.md`). The host's own edits then
  need no `own_op` event, whose pairing a dropped line would break. The DLL is unchanged by steps 3 and 4.
- **Repairs (`pz2coop.conflictsync.lua`):** path, fence and ground of both edits' area, sent by the host to everyone.
- **PROBE 3.4** (`tools/eval_probes/ground_repair.lua`, flat zoo, 30 x 30 m, 2026-12-01): ground sculpted up to 84 cm came back
  to 7.4 cm at worst, 0.7 cm on average, in 0.4 s. Tunnels and caves: not covered by a height grid, not tested.
- **PROBE 3.3 (habitats):** not run. The stated fallback is used.
- **PROBE 4.3 (stop a viewer from building):** none found in the vanilla Lua; the fallback is used.
- **Comparison (`pz2coop.driftsync.lua`):** the keys of a cell are sent instead of a hash. Not compared: ground, lakes, habitats,
  what is over 25 m above or below the ground, and cells that are empty on the host and were not edited in this session.
  Cost: 25 cells with 10,714 objects at 23.4 ms a frame, the same as without it.
- **Objects and terrain:** two players customising one object at once can leave different looks; the comparison does not see it.

## Out of scope
Object locking, host migration, more than 4 players, sync of Franchise zoos.
