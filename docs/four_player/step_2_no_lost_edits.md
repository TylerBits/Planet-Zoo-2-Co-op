# Step 2: no lost edits (A5, A8, A9)

Read first: [master plan](../FOUR_PLAYER_PLAN.md). Needs step 1. All work is in the Lua.

## Task 2.1: own edits made while a remote edit is applied (A9)
1. Reproduce live: commit a local part while a slow remote blueprint is loading. Record whether it is sent.
2. List every `BeginApply` / `EndApply` pair that spans a `coroutine.yield`.
3. Keep rule 2: the guard must cover the remote apply. Where possible, set it only around the engine calls that apply the
   change. Where the engine reports the change frames later, recognise the remote object by key or area instead.
4. An own edit that still falls into a guarded window must be queued and sent afterwards, never refused silently.
   A remote change must never be queued as an own edit: prove zero echoes in the four-peer test.

## Task 2.2: echo area (A8)
`IsNearRecentRemote` ignores every volume change near a remote edit. Make it recognise the remote edit itself: compare
the settled content with what was applied, or consume one expected change per apply. Keep the case it was made for
(a facility's footprint changes the path volume after its apply). Review the recent-remote lists in `buildsync`,
`watersync`, `animalsync` and `staffsync` for the same risk.

## Task 2.3: never give up silently (A5)
- "No idle editor for 30 s" and "undo never free": requeue and keep waiting.
- Requeue without letting later jobs on the same area overtake it (`NextRunnableJob`), and without blocking other areas.
- An editor refusal, or a timeout after the editor accepted the change: first check whether the object exists, as a blind
  retry can place it twice. Retry at most 3 times, then report the area to the host as needing repair.
- Until steps 3 and 4 exist, a needed repair shows a HUD notice and offers Resync to the host.
- Cover every kind: part, group, delete, path, fence, water, terrain. Every "apply failed" ends in one of: applied, already
  there, or repair requested.

## Tests
- Four-peer test: A5, A8 and A9 cases pass; echo count is zero; order per area is kept.
- Live: new cases in `build_queue` (hold a preview for over 30 s while edits arrive; own edit during a remote blueprint).
- Required plans: those named by the Stop hook.

## How it was done
- 2.1: the guard is off while a remote job only waits (blueprint load, idle editor: `BuildSync.YieldOpen`); a commit away from
  every remote job's area is the player's own (`InRemoteArea`); tool hooks queue with `Bridge.SendOwnEdit`.
- 2.2: changes beside a remote edit are held and sent only when the player's path / fence tool commits then (`TakeDoubt`);
  echo notes match the action and the object. Deleting or moving a part a partner placed within 10 s was also lost.
- 2.3: `FinishRemote` (retry without limit while taken, 3 times when refused) then `NeedRepair`: the guest sends
  `0x12 k="session" op="repair"`, the host sees the player marked in the Co-op screen.

## Exit criteria
No path in the Lua drops a remote or own edit without a retry or a repair request. Live cases pass.
