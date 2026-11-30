# Step 3: conflicting edits (A1-A4)

Read first: [master plan](../FOUR_PLAYER_PLAN.md). Needs step 2.

## Task 3.1: bring `op` to Lua (A1)
- `PeerHub` `deliver` passes `op`; `NetMessage` and the bridge line carry it to Lua. Extend the line format
  `<type>@<slot>` and its parser together.
- The host's own edits get their `op` in `sendLocal`. Send the host Lua an `own_op` event per edit, in send order.
- Each edit a player sends carries `base`: the newest `op` whose edits this player has all applied. With jobs waiting,
  `base` is the lowest waiting `op` minus 1. Otherwise it is the highest received `op`. A player does not receive its own
  edits back, so gaps are normal.
- Capture `base` when the player makes the edit, not when it is sent: a job may be applied in between.
- After a save load, `base` starts from the `op` at the fence. Add it to `SAVE_BEGIN`.
- `op` is `uint32` and lasts one session; reset `base` when a session starts.

## Task 3.2: the host finds conflicts
- The host logs each edit: `op`, sender, kind, area, and object key for single objects. Cap the list and drop the oldest;
  treat a `base` older than the list as a conflict.
- An incoming edit conflicts if an entry from another sender, with `op` above its `base`, has the same kind and touches
  its area. Reuse `AreasTouch`. Paths, fences and the ground under them count as one kind, because they change each other.
- Validate `base`: an integer between 0 and the host's newest `op`. A wrong `base` can only cause an extra repair or
  miss one; rate-limit repairs per sender.

## Task 3.3: repair paths and fences (A2)
When the area is quiet and the host's queue for it is empty, the host captures its own final state of the combined area
and sends it to every guest, using the existing region send and apply. Mark it as a repair: host only, never journaled
as a player's undo step. Merge repairs of touching areas.

**PROBE:** repairing a habitat wall ring. Fallback: skip habitats and offer a Resync of the affected players.

## Task 3.4: repair terrain (A3)
Do not use `heightstamp`: it replays a named asset.

**PROBE:** sample heights with `SampleGround` and restore them with `Yielding_RestoreGround` on an open area without paths.
Measure error, time and size limit. Check tunnels and caves separately; a height grid cannot describe them.
Fallback: report the area and offer a Resync of the affected players.

## Task 3.5: moves (A4)
- Give both halves of a move one ID (`mv`), unique by sender slot and counter.
- If two moves of one object conflict, the first by `op` wins. The host deletes the losing copy for everyone.
- Match by object key and resource name, never by engine ID (rule 3). If the losing copy was already edited again by a
  player, do not delete it; report it instead.
- A delete that conflicts with a move must give the same result on every PC: the host's state.

## Tests
- Selftest: `op` delivery, `own_op` order.
- Four-peer test: every pair of place, move, delete, path, fence and terrain on one spot, with several seeds and delays. All
  four states match when quiet. Edits without a conflict send no repair, and repairs stop.
- Live: a repair of a path area and a terrain area, solo.

## Exit criteria
A1, A2 and A4 pass offline. A3 passes live or uses its fallback. A 2-PC session with two builders on one path, one fence and
one object ends with matching zoos.
