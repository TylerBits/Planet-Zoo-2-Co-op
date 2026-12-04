# Step 06 — Physics Object Sync

## 1. Scope & IDs

- **Covered IDs:**
  - `IMP-01`: Physics Object Sync (sync physics objects across players; smooth motion without jittering; concurrent interactions by multiple players stay in sync).
- **In-Scope Files:**
  - New `src/ovl_mod/pz2coop.physicssync.lua` (dedicated physics/enrichment object discovery, spatial-key roster, authority/ownership handoff, quantized pose streaming & client interpolation)
  - `src/ovl_mod/managers.pz2coopmanager.lua` (lifecycle hooks: init, update, packet dispatch, shutdown)
  - `src/ovl_mod/pz2coop.bridge.lua` (allow physics pose/claim packets in bridge routing; enforce viewer vs builder rules)
  - `src/ovl_mod/pz2coop.mobsync.lua` (optional piggyback onto `0x31` Channel 1 packet, mirroring `VisitorSync.TakeRows()`, OR dedicated unreliable `0x31` sub-kind `{k = "phys", ...}`)
  - `src/proxy_dll/peer_hub.hpp` (only if Guests/Builders need to send lightweight physics claim/pose packets — e.g. allow `0x31` sub-kind or route claim/impulse over `0x12` / `0x30`)
  - New live probe & autotest module (e.g., `src/ovl_mod/pz2coop.at_physics_sync.lua` + plan entry in `tools/test_live_game.py` & `tools/verify_gate.py`)
- **Out-of-Scope Files:**
  - `src/ovl_ui/*`
  - `src/ovl_mod/pz2coop.staffsync.lua`, `pz2coop.seats.lua`, `pz2coop.vehicles.lua`

---

## 2. Codebase Findings

### Engine Physics & Transform APIs
- **No existing physics object sync** in `src/ovl_mod/`.
- **`api.physics`** (`docs/LUA_API_MAP.md:100`, `components.cameras.camerautils.lua:220–246`, `walkingcamera.lua:278–331`):
  - **Query-only in Lua:** `RayCast`, `SphereSweep`, `GetFlagValueFromName`, and collision bitflags (`Flag_Prop`, `Flag_Scenery`, `Flag_Animal`, `Flag_Landscape`, etc.).
  - **Zero rigidbody/velocity/impulse methods exposed to Lua** in `decompiled_lua/vanilla/` (no `ApplyForce`, `SetVelocity`, `PhysicsRigidBody` setters).
- **`tWorldAPIs.transform`** (`LUA_API_MAP.md:382–383`): `HasTransform`, `GetTransform`, `CalculateWorldTransform`, `CalculateWorldPosition`, `SetTransform`, `SetPosition`, `GetParent`, `SetParentToRoot`.
- **Enrichment / dynamic prop discovery:**
  - `tWorldAPIs.habitat:GetEnrichmentItemsForHighlight(nHabitatID, sResourceName)` (`animalinfopopup.lua:1012`, `habitatgateinfopopup.lua:1282`) and `api.database.GetPreparedStatementInstance("Animals", "GetEnrichmentItemNameData")` (`sceneryeditmode.lua:155, 450`).
  - `tWorldAPIs.spatial:CylinderQuery(vBottom, vTop, radius, flags, 0, maxCount)` (`LUA_API_MAP.md:204`).

### Proven High-Frequency Sync Architecture to Reuse (`MobSync` / `VisitorSync`)
- **`src/ovl_mod/pz2coop.mobsync.lua`:**
  - Reliable roster over `0x30` (`c_nRosterInterval = 5.0 s`, chunked `60` rows/part).
  - Unreliable 10 Hz poses over `0x31` (`Channel 1`, `UnreliableNoNagle`), distance-tiered budget (`40 m` near / `100 m` mid), quantized integer rows (`pos * 100` cm, `fwd + up * 1000` for full 3D rotation = 11 ints), idle resend every `2.0 s`.
  - Smooth client interpolation (`L783–849`): adaptive duration `clamp(dt, 0.1, 1.0)`, `c_nWakeDur = 0.2 s`, snap threshold (`c_nSnapM`), antipodal vector guard (`len^2 < 0.05`).

### Critical Unknowns (MUST Be Resolved in Phase 0 Live Probe Before Full Implementation)
1. **Does `transform:SetTransform` stick on a simulated Havok/Cobra `PhysicsRigidBody`, or does the physics solver overwrite it every frame?**
   - In PZ2, animal simulation rewrites entity transforms every frame (`LUA_API_MAP.md:280`), which is why `MobSync` moves the `"Visuals"` child entity on clients.
   - A short live probe (spawning a physics ball/toy enrichment in the flat Sandbox zoo and inspecting its entity hierarchy + calling `SetTransform` on root vs. visual child while it rolls/collides) is **mandatory** before locking in the sync strategy:
     - **Case A (`SetTransform` on root sticks cleanly):** Stream authoritative transforms at 10–20 Hz and interpolate smoothly on non-owners.
     - **Case B (Havok overwrites root transform every frame):** Mirror the visual child entity (like `MobSync`/`VisitorSync`) on non-owners, OR investigate whether disabling/sleeping the local rigidbody component or applying a C++ hook is needed so local player/animal collisions still work.
2. **Which entity prefabs in PZ2 are dynamic physics objects?**
   - Enumerate all interactive/physics-simulated props (enrichment balls, barrels, boxes, toys, etc.) from `GetEnrichmentItemNameData` + prefab inspection in the live probe.

---

## 3. Implementation Plan

### Phase 0 — Mandatory Live Engine Probe (First Step of This Session)
1. Write a minimal probe case in `pz2coop.at_physics_sync.lua` (using flat Sandbox zoo `c_sFlatZoo`) that:
   - Places a known dynamic physics enrichment item (e.g., ball/toy from `GetEnrichmentItemNameData`).
   - Logs its entity hierarchy (root + children + `HasTransform` + visual child names).
   - Tests calling `transform:SetTransform` on root vs. child across 10 frames and measures whether the transform holds or snaps back to Havok's position.
2. Record the verified result in `docs/LUA_API_MAP.md` and proceed with the matching apply strategy (Case A or Case B).

### Phase 1 — Discovery & Zero-ID Spatial Roster (`src/ovl_mod/pz2coop.physicssync.lua`)
1. **Dynamic physics object discovery:**
   - Scan placed enrichment/physics items (cached + refreshed on scenery place/delete and every `5.0 s`, time-sliced so frame time stays flat).
   - Filter to known physics-enabled prefabs (or items whose world transform moves by `> 1 cm` without a build edit).
2. **Zero-ID Spatial Addressing (`AGENTS.md` Rule 3):**
   - Host assigns compact integer handles (`1..N`) and broadcasts a reliable roster (`0x30`, `{k = "phys_roster", ...}`) binding each handle to `(ResourceName, InitialQuantizedPosCm, HabitatId/Order)`.
   - Clients bind each handle to their matching local entity by nearest matching `ResourceName` within spatial tolerance (re-binding on scenery sync).

### Phase 2 — Smooth Motion & Concurrent Interaction Authority
1. **Sleep / Delta-Thresholded Streaming (10–20 Hz on Channel 1 `0x31`):**
   - Only stream objects that are **awake** (moved `> 0.5 cm` or rotated `> 1°` since last send), plus a low-rate `2.0 s` idle heartbeat for recently settled objects.
   - Encode full 3D pose with quantized integers (`[handle, x_cm, y_cm, z_cm, fx, fy, fz, ux, uy, uz, ownerSlot, seq]`) to handle rolling/tumbling balls without gimbal lock.
   - Distance-tier budget (prioritize objects within `40 m` of any player's camera/avatar).
2. **Jitter-Free Client Interpolation:**
   - Adaptive interpolation window (`clamp(dt, 0.05, 0.25)` when active, `0.2 s` wake duration), velocity-aware damping / deadband for micro-jitter (`< 0.5 cm`), antipodal quaternion/basis guard (`len^2 < 0.05`), and snap threshold (`> 6.0 m`).
   - Run interpolation in `Update` every frame (and apply inside `Bridge.BeginApply()` / `EndApply()` per Rule 2).
3. **Concurrent Multi-Player Interaction Handling:**
   - **Host-authoritative with temporary proximity/interaction lease (or Host-driven impulse):**
     - Default authority is **Host (`slot = 0`)** (essential because animals are simulated on Host and kick/push enrichment balls).
     - When a non-host player avatar or vehicle interacts with a physics object (detected by proximity + local displacement delta while Host reports the object stationary/slower), the peer requests a short authority lease (`ownerSlot`, `leaseSeq`, e.g., `0.5 s` rolling while moving) via Host arbitration (`0x12` or `0x30` claim):
       - Host grants the lease to the highest-priority/latest valid claimant (Host breaks ties deterministically using monotonic `leaseSeq`), broadcasts `ownerSlot`, and accepts poses from `ownerSlot` until the object settles or another player/animal takes over.
       - Non-owners smoothly blend to the authoritative stream instead of fighting it, preventing rubber-banding or split-brain divergence.
     - *(If Phase 0 shows Case B where only visual mirroring works on clients)*: keep Host 100% authoritative for simulation, and allow clients to send lightweight interaction nudge/claim events when their walking avatar/vehicle collides with a ball so Host applies the displacement and streams the resulting smooth trajectory to everyone.

### Edge Cases & Risks
- **Packet budget:** Cap physics rows per `0x31` tick (e.g., `16–20` awake objects/tick) so a zoo with 50 toys never starves `MobSync` or `VisitorSync`.
- **Destroyed/deleted objects:** When a habitat or toy is deleted via `BuildSync`, immediately prune its handle from the active table and interpolation map to avoid stale entity crashes.
- **Guest role (`IMP-02`):** Decide whether `Viewer` (Guest) walking into a ball should push it; if yes, allow lightweight `phys_nudge` inside `0x12` (`c_tViewerKinds`) while keeping build/placement blocked.

---

## 4. Verification & Exit Criteria

### Automated Tests (Offline + Live)
1. **Offline Tests:**
   - `python tools/run_all_tests.py` (add pure-Lua/selftest checks for quantization, antipodal interpolation guard, and tie-breaking lease logic).
2. **Live Autotests:**
   - `python tools/build_ovl_mod.py --install`
   - Register `physics_sync` plan in `tools/test_live_game.py` (`FLAT_PLANS`) and `tools/verify_gate.py` (`PLAN_RULES`).
   - `python tools/test_live_game.py --plan physics_sync`:
     - Spawns a dynamic physics enrichment item in flat Sandbox zoo.
     - Verifies discovery & spatial roster binding.
     - Feeds a sequence of quantized poses (translation + 3D rotation) and verifies smooth, monotonic interpolation to the target pose with zero snap-back or nil errors.
     - Verifies concurrent lease arbitration resolves deterministically without oscillation.
   - Regression plans: `mob_sync`, `visitor_sync`, `session_ledger`.

### 2-PC Manual Verification Required (Flag Explicitly in Reply)
- Animals pushing/rolling enrichment balls on Host render smoothly on Client with no jitter.
- Two players walking into / interacting with the same physics object concurrently see converged, smooth motion on both screens.

### Atomic Commit Boundary
- Commit 6: `feat(physics): add smooth multi-player physics object sync (IMP-01)`
