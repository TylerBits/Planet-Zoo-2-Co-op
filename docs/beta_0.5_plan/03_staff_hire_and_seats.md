# Step 03 — Staff Hire Host Crash & NPC Sitting Conflicts

## 1. Scope & IDs

- **Covered IDs:**
  - `BUG-02`: Host Crash on Staff Hire (Host's game crashed while the other player was hiring staff).
  - `BUG-05`: Sitting Conflicts with NPCs (player guests experience sitting issues when NPCs are already sitting in the same seats).
- **In-Scope Files:**
  - `src/ovl_mod/pz2coop.staffsync.lua` (`EmitHire`, `Update`, `Job_ApplyHire`, safe async cleanup & path validation)
  - `src/ovl_mod/pz2coop.researchsync.lua` (guard against half-loaded/suspended remote staff entities)
  - `src/ovl_mod/pz2coop.seats.lua` (`CollectNearbyNpcs`, `RefreshGuestRoster`, visual-entity pose lookup & hidden-NPC filtering)
  - `src/ovl_mod/pz2coop.visitorsync.lua` (expose lightweight read helper for mirrored visual pose / hidden status if not already exported)
  - `src/ovl_mod/pz2coop.mobsync.lua` (expose lightweight read helper for mirrored staff visual pose if needed)
  - `src/ovl_mod/pz2coop.actions.lua` (`StepOwnSeat` conflict guard during `entering`/`seated` transitions)
  - `src/ovl_mod/pz2coop.at_animal_staff.lua` & `src/ovl_mod/pz2coop.at_seats.lua` (reproduce-first live test cases)
- **Out-of-Scope Files:**
  - `src/proxy_dll/*`
  - `src/ovl_ui/*`
  - `src/ovl_mod/pz2coop.presence.lua`, `pz2coop.vehicles.lua`

---

## 2. Codebase Findings

### BUG-02 (Host Crash on Staff Hire)
- **Pipeline:** Client `StaffPlacementMode._CommitStaffMember` (`pz2coop.staffsync.lua:185–205`) + `OnStaffMessage` (`L268–294`) -> `StaffSync.Update` (`L540–560`) -> `EmitHire` (`L208–236`) sends `0x30` `{k="staff", op="hire", t=sType, id=sSyncId, x, y, z}` -> Host `StaffSync.OnPacket` (`L603–620`) queues `Job_ApplyHire` (`L298–361`) via `BuildSync.QueueEvent` (main-thread coroutine).
- **Four concrete crash vectors identified:**
  1. **No path/NavMesh validation or clamping before unsuspending (`pz2coop.staffsync.lua:304, 337–341`):**
     - Vanilla `decompiled_lua/vanilla/Content0/Main/editors.staff.staffplacementmode.lua:231–237, 261` clamps coordinates to `[-1000, 1000]` and strictly requires `api.crowdsimulation.IsPointOnPath(v3PathPos)` before committing.
     - `Job_ApplyHire` accepts any finite coord up to `±100 km`, never checks `IsPointOnPath`, and calls `SetPosition` -> `SetStaffMemberSuspended(nEntityID, false)` -> `IncreasePriorityOfNearestApplicableJobInRange(nEntityID)`. `pcall` cannot catch a native C++ access violation in crowd/nav/job code if the staff member is unsuspended off-path or at `(0,0,0)`.
     - On Client, `StaffSync.Update:547` has a `2.0 s` fallback (`or (s.nClock - tPend.nSince >= 2.0)`) that can emit `(0, 0, 0)` or an uncommitted preview ghost while `StaffMovement` tool is active.
  2. **Origin spawn (`nil` transform) + zero-frame-gap `SetPosition` / `SetStaffMemberSuspended(false)` (`L318, 337–341`):**
     - `InstantiatePrefab` is called with `nil` transform (spawning at `(0,0,0)`), then on the exact frame `HaveRequestsCompleted(token)` returns true, `SetPosition`, `SetStaffMemberSuspended(false)`, and `IncreasePriorityOfNearestApplicableJobInRange` execute back-to-back with no yield frame.
  3. **Destroying entity while `InstantiatePrefab` is still in flight (`L328–331, 348–350`):**
     - On `c_nSpawnTimeout` (`10 s`), the error handler immediately calls `api.entity.DestroyEntity(nEntityID)` without waiting for `HaveRequestsCompleted(token)` (vanilla `StaffPlacementMode.TransitionOut:144–166` explicitly yields until `HaveRequestsCompleted` before `DestroyEntity`) and outside `Bridge.BeginApply()`.
  4. **Mid-load entity exposed during yield (`L328–335`):**
     - While `Job_ApplyHire` yields, `nEntityID` is visible to `ResearchSync` (`pz2coop.researchsync.lua:68–71`: `GetResearchTopicForStaff`), `Seats.CollectNearbyNpcs` (`pz2coop.seats.lua:442`), and vanilla `StaffManagementTab:ProcessStaff()` if Host has Staff Management open. `Job_ApplyHire` also doesn't re-verify `HasTransform`/`IsStaffAlive` after yielding.
- **Unknown to confirm via live repro:** No crash dump exists in the workspace; add `BuildSync.Breadcrumb` around each step of `Job_ApplyHire` and reproduce live (including off-path coords, `(0,0,0)`, rapid multi-hire, and Staff Management tab open).

### BUG-05 (Sitting Conflicts with NPCs)
1. **Primary root cause (Guest-specific) in `src/ovl_mod/pz2coop.seats.lua:426–446` (`CollectNearbyNpcs`):**
   - On a Guest (client), `VisitorSync.Step` (`pz2coop.visitorsync.lua:719–741`) mirrors Host visitors by moving the **visual child entity** `nVis = guests:GetGuestVisualEntityID(nEnt)` via `transform:SetTransform(nVis, trBody:ToLocal(trShow))`, while the local root entity `nEnt` continues simulating elsewhere. Unbound local guests are hidden via `guests:SetPeepHidden(nEnt, true)` (`L419, 594`), yet remain in `SelectAndEditComponent.tEntities`.
   - `MobSync.StepStaff` (`pz2coop.mobsync.lua:928–945`) similarly moves the staff `"Visuals"` child `nVis`.
   - `Seats.CollectNearbyNpcs` (`L431`) calls `ExtractPose(_tWorld, nEnt)` on the **root** `nEnt` without checking `VisitorSync.IsHidden(nEnt)` or reading `nVis`:
     - **False negative:** A host NPC visibly sitting on a bench (via `nVis`) has its root `nEnt` far away -> `Seats` marks the seat FREE and seats the player guest inside the NPC.
     - **False positive:** A hidden local guest or a bound guest whose local root sat on an empty bench falsely marks that empty seat occupied by `"npc"`.
2. **Secondary root cause in `src/ovl_mod/pz2coop.actions.lua:529–615` (`StepOwnSeat`):**
   - Player avatars don't reserve vanilla `Bench_Seat*` slots in the crowd simulation. `StepOwnSeat` only checks `Seats.IsSlotOccupied` at the end of `"approaching"` (`L529–550`), never during `"entering"` or `"seated"`.
3. **Minor cache staleness:** `RefreshGuestRoster` (`pz2coop.seats.lua:44, 377–381`) caches the guest list for `2.0 s` even when `_bForce = true`.

---

## 3. Implementation Plan

### 3.1 Harden Remote Staff Hire (`BUG-02`)
1. **Client capture hardening (`src/ovl_mod/pz2coop.staffsync.lua`):**
   - Never emit a hire for an uncommitted preview ghost or invalid `(0, 0, 0)` position: require `tPend.bCommitted == true` (or verified non-preview/non-suspended staff entity) and a valid non-origin path position before calling `EmitHire`. Drop stale uncommitted entries after timeout instead of emitting them.
2. **Host `Job_ApplyHire` hardening (`src/ovl_mod/pz2coop.staffsync.lua:298–361`):**
   - Clamp & validate incoming coordinates (`[-1000, 1000]` m, finite).
   - Validate `api.crowdsimulation.IsPointOnPath(vPos)`: if off-path (e.g., path sync slightly delayed or minor float drift), wait briefly / snap to nearest valid path point within a small radius (e.g., `2–4 m`, or retry once after pending build queue drains); if still off-path, abort safely with a log line instead of unsuspending off-path.
   - Pass `TransformQ.Identity:WithPos(vPos)` directly to `api.entity.InstantiatePrefab` instead of `nil` so the entity is never created at `(0,0,0)`.
   - Track `nEntityID` in `s.tSpawning[nEntityID] = true` until fully unsuspended; expose `StaffSync.IsSpawning(nEntityID)` and skip spawning entities in `ResearchSync` (`pz2coop.researchsync.lua:68–71`) and `Seats.CollectNearbyNpcs` (`pz2coop.seats.lua:442`).
   - After `HaveRequestsCompleted(token)` returns true: verify entity still exists (`HasTransform`), call `SetPosition(nEntityID, vPos)`, **yield 1 frame** so transform/crowd registration settles, verify again, then call `SetStaffMemberSuspended(nEntityID, false)`, yield 1 frame, and only then call `IncreasePriorityOfNearestApplicableJobInRange(nEntityID)` (only if still alive & on path).
   - On timeout/error: **always wait for `HaveRequestsCompleted(token)`** before calling `DestroyEntity` (inside `Bridge.BeginApply()` / `EndApply()`), matching vanilla `StaffPlacementMode.TransitionOut:144–166`.
   - Add `BuildSync.Breadcrumb` calls before instantiate, setpos, unsuspend, and priority boost.

### 3.2 Fix Guest NPC Sitting Conflicts (`BUG-05`)
1. **Use mirrored visual transforms & skip hidden NPCs (`src/ovl_mod/pz2coop.seats.lua`):**
   - For guests in `CollectNearbyNpcs`:
     - If `VisitorSync.IsActive()` (client mirroring host visitors): skip any `nEnt` where `VisitorSync.IsHidden(nEnt)` is true.
     - Read the pose from the **visual entity** `nVis = guests:GetGuestVisualEntityID(nEnt)` (falling back to `nEnt` only if `nVis` is nil or lacks a transform), or read directly from `VisitorSync`'s active mirrored world pose table (which is even faster and avoids transform-hierarchy drift).
   - For staff in `CollectNearbyNpcs`:
     - Skip entities where `StaffSync.IsSpawning(nEnt)` is true.
     - On clients when `MobSync` is mirroring staff, read the pose from the `"Visuals"` child entity `nVis` (or `MobSync`'s mirrored pose) instead of the local root `nEnt`.
   - Allow `RefreshGuestRoster(_tWorld, _bForce)` to bypass the `2.0 s` cache when `_bForce == true`.
2. **Occupancy & collision handling during sitting (`src/ovl_mod/pz2coop.actions.lua`):**
   - Re-check `Seats.IsSlotOccupied` with `_bForce = true` right before committing `"entering"` -> `"seated"`. If an NPC took the slot mid-approach, automatically re-pick the next free slot on the same bench via `Seats.PickBestFreeSeat` (or gracefully cancel approach with a brief notice if all slots are now full).
   - While `"seated"` on a client, if a mirrored NPC sits directly in the player's exact slot (within tight radius, e.g. `0.35 m`), either shift the player to an adjacent free slot on the same bench or cleanly stand up instead of clipping inside the NPC.

### Edge Cases & Risks
- **Host vs. Client parity:** On Host, `VisitorSync` is not hiding/moving local guest visuals, so `nVis` matches `nEnt`; verify both Host and Client paths in `at_seats.lua`.
- **Re-entrancy (`AGENTS.md` Rule 2):** Ensure `Job_ApplyHire`'s `DestroyEntity` cleanup runs inside `Bridge.BeginApply()` / `EndApply()` so it never emits a spurious `staff fire` packet.

---

## 4. Verification & Exit Criteria

### Automated Tests (Offline + Live)
1. **Offline Tests:**
   - `python tools/run_all_tests.py`
2. **Live Autotests (`tools/verify_gate.py` required plans):**
   - `python tools/build_ovl_mod.py --install`
   - `python tools/test_live_game.py --plan animal_staff`
   - `python tools/test_live_game.py --plan seats`
   - `python tools/test_live_game.py --plan visitor_sync`
   - `python tools/test_live_game.py --plan mob_sync`
   - `python tools/test_live_game.py --plan avatar_ui`
   - Add reproduce-first cases:
     - In `pz2coop.at_animal_staff.lua`: inject `Job_ApplyHire` with (a) valid path pos, (b) off-path pos, (c) `(0,0,0)`, (d) rapid consecutive hires — verify zero crash, valid staff spawns on path, invalid coords are safely rejected/snapped.
     - In `pz2coop.at_seats.lua`: simulate a mirrored NPC whose visual `nVis` sits on slot 1 while root `nEnt` is far away, and a hidden NPC whose root `nEnt` is on slot 2 — verify `IsSlotOccupied` reports slot 1 OCCUPIED and slot 2 FREE.

### 2-PC Manual Verification Required (Flag Explicitly in Reply)
- Client hires multiple staff types (Keeper, Caretaker, Mechanic, Vet) rapidly while Host has Staff Management open -> Host does not crash and staff appear and work normally.
- Guest approaches benches with seated host NPCs -> Guest never sits inside an NPC and can freely use visually empty seats.

### Atomic Commit Boundary
- Commit 3: `fix(npc): harden remote staff hire & use mirrored NPC visuals for seat occupancy (BUG-02, BUG-05)`
