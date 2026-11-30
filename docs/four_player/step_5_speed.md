# Step 5: speed (C1-C5)

Read first: [master plan](../FOUR_PLAYER_PLAN.md). Needs step 4. Measure first. Skip a task whose numbers show no need,
and record the numbers here.

## Task 5.1: measure
Add a summary to `diag.log`, at most once per 30 s in a session: queue length, longest wait, time per job kind,
delay from receipt to apply, bytes sent per guest, and frame time added by the mod.
Test: replay three builders' worth of recorded edits into one game, idle and while the player holds a preview.
Propose limits for delay and frame time from the results. **Ask the user to agree to them**; step 6 uses them.

## Task 5.2: job queue (C1)
- **PROBE:** several parts in one `RequestUndoOperation`. Parts created in our own `api.undo` list crash
  (`PlanetZoo2.exe+0x71675e4`), so use only the editor route. Fallback: keep one part per operation.
- Batch only neighbouring jobs of the same kind. A failed batch is retried one by one, without duplicates.
- Keep `c_nAfterLocalCommit = 1.0`: it prevents a crash after large commits (`PlanetZoo2.exe+0x6e75372`). Shorten it
  for small commits only if repeated live runs and a negative control show it is safe.
- Independent areas already overtake waiting jobs (`NextRunnableJob`), but a running job blocks everything. Do not run two
  applies in parallel: the engine has one preview and one loaded-blueprint slot.

## Task 5.3: undo (C2)
Extend the co-op journal to the gaps listed in `docs/HANDOFF.md`: water, and pre-existing buildings and paths after a
partner's edit. Undo acts on the player's own edits only. If another player changed the object since, refuse and say so.

## Task 5.4: visitors (C3)
The host sends visitors near any connected player, with one shared cap of 200 and a fair share per player. Each guest shows
those near its own camera. Two nearby players share one set of people. Sending stays one common stream unless step 5.1 shows
that per-guest streams are cheaper.

## Task 5.5: avatars (C4)
Only if the frame cost needs it: less animation detail, or hiding by distance. Seats and name labels keep working.

## Task 5.6: upload (C5)
Only if a limit shows: lower crowd and pose rates under load, or set Steam send rates. Measure the save transfer to one
guest while two others play. Verify Steam's default limits in the SDK headers before changing them.

## Exit criteria
Agreed limits are met in the replay test, required live plans pass, and no crash occurs in repeated runs of changed parts.
