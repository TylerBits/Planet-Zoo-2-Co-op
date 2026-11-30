# Step 4: drift check and viewers (A6, A7)

Read first: [master plan](../FOUR_PLAYER_PLAN.md). Needs step 3.

## Task 4.1: compare zoos (A6)
- The host sends a digest per grid cell: count and an order-independent hash for parts and groups, paths, and fences.
- Objects on a rounding or cell border must not raise false alarms. Confirm a hash difference by comparing that cell's
  keys with the sync's own tolerance.
- The digest must also cover objects from the loaded save. Measure the cost of listing them.
- Work in cell slices with a time budget. Compare a cell only when both sides are quiet and the guest has applied
  everything up to the host's `op`.
- Leave out what is not synced, and kinds with known gaps in `docs/HANDOFF.md`.
- A cell must differ in two checks in a row before anything happens.

## Task 4.2: repair
- Path or fence difference: area repair from step 3.
- Anything else: log the cell and kind, tell the host, and offer Resync for that player only. Never Resync automatically.
- Limit repairs per cell, so a difference that cannot be repaired does not repeat forever.

## Task 4.3: viewers (A7)
**PROBE:** a verified way to stop a local player from editing. Search `docs/LUA_API_MAP.md` and the unpacked vanilla Lua.
- If there is one: block editing for viewers, show why, and lift the block on promotion.
- Fallback: note that the viewer edited locally, and offer the host a Resync of only that player on promotion.
- Demotion must not lose edits already sent.

## Tests
- Offline: matching zoos give no alarm over many random edits; one missing, extra, moved or rounded object behaves as
  specified; pending edits do not cause an alarm.
- Live: cost of a digest pass on the large test zoo, and viewer handling in `coop_ui`.
- 2 PCs: promote, demote, and repair a forced difference.

## Exit criteria
A forced difference is found and repaired or reported, and 30 minutes of normal 2-PC building gives no false alarm.
