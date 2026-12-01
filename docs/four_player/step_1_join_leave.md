# Step 1: joining and leaving (B1-B6)

Read first: [master plan](../FOUR_PLAYER_PLAN.md). Needs step 0.

## Task 1.1: identify peers (B4, B6)
- `steam_p2p.cpp` `onConnected` / `onClosed`: add `slot`, `id` and `name` to the events. Read them before `removePeer`.
- `bridge.lua` `TrackSession`: `bPeerConnected` is true while at least one peer is connected. On a leave, clear only that
  slot's avatar. Clear session-wide fields only when the last peer leaves, or on a guest when the host leaves.
- `managers.pz2coopmanager.lua` `_OnSessionEvent`: use the event's name in notifications. Call `_ClearHostOverrides` only
  when the session really ended.
- `Vehicles.OnPeerDisconnected(nSlot)`: clear only that slot's seat, and the remote driver only if it was the driver.
- Check every other `IsPeerConnected` user for the same one-partner assumption.

## Task 1.2: save to chosen players (B1)
- The save line from Lua carries recipient slots. `file_bridge.cpp` `sendSave` passes them on, and `steam_p2p.cpp`
  `drainOutgoing` uses `hub_.sendTo` for each slot instead of `sendLocal`.
- Validate slots in the DLL. Extend `NetMessage` rather than encoding recipients in the packet body.
- Share the encoded frame between recipients if two join at once.
- Solo loopback ("Test join") must still work.

## Task 1.3: the join fence (B2, B3, B5)
New host-only packet `SAVE_BEGIN` (choose an unused type; update `isKnownPacketType`, `isHostOnly` and the Lua check).

Sequence:
1. Host Lua collects the waiting slots, starts `HoldEdits`, and sends the command `save_begin` with those slots.
2. When the DLL processes it, it sends `SAVE_BEGIN` to those slots and puts a `save_fence` event into the host's own
   incoming queue. Both happen at one point on the Steam thread, so they split the edit stream at the same place.
3. Host Lua applies edits that arrived before `save_fence`, and holds those that arrived after it.
4. Host Lua waits until `s.tJobs` and the running worker are done, and the same in every sync module that queues remote work.
5. It saves, sends the save to the recipients, then releases held outgoing and held incoming edits, in order.
6. A recipient holds zoo edits from `SAVE_BEGIN` on, drops any it held from an earlier transfer, loads the save, then
   replays the held edits. Edits before `SAVE_BEGIN` are already in the save.
7. Guests that are not recipients notice nothing.

Commands and packets use one FIFO from Lua to the DLL. Confirm this for `save_begin` before relying on it.

Rules:
- A player who connects during a transfer joins the next one. A player who leaves is removed from the list.
- If the host's own preview blocks the queue, tell the host who is waiting. After 120 s end that join with a clear error;
  never save with unapplied edits.
- A failed save releases both holds and tells the recipients. A dropped connection or lost save must not hold forever:
  keep `c_nJoinHoldTimeout`, but end the join with an error instead of playing on without the edits.
- A host edit that is made but not yet detected when the save starts is in the save and is also sent afterwards. Wait for
  detection to settle before saving. Keep `bReplay` position matching as a second check; it cannot cover terrain.

## Task 1.4: Resync one player
`Resync zoo` takes one player or all. The UI shows it per player. Only the chosen players reload.
Done offline (`case_resync_one`): the player row sends `resync:<Steam ID>`, the button below the list `resync`.

## Tests
- Selftest: recipients, fence position, guest-sent `SAVE_BEGIN` refused, recipient leaving mid-transfer.
- Four-peer test: join while two others build; two joins at once; leave during a transfer; failed save; no reload for others.
- Live plans: those named by the Stop hook, at least `join_hold`, `session_ledger`, `coop_ui`, `vehicle_coop`.

## Exit criteria
B1-B6 cases pass offline, the live plans pass, and a 2-PC join and Resync with edits on both sides loses nothing.
