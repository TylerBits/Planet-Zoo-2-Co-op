# Staff & animal sync plan (ANI-03, NPC-01)

Goal: a guest sees the host's staff and habitat animals: same individuals, same places, same births and deaths.
Out of scope: park visitors (crowd simulation; thousands of entities, no per-entity lever in Lua).

## Why they diverge today
Each peer runs its own animal and staff AI. Only hires, fires, adds, removes and contraceptives are sent. `0x31`
carries positions but only binds IDs. A guest's own births and deaths are even sent to the host as adds/removes.

## Design: host-authoritative, guest follows
1. **Identity.** Host sends a reliable roster (`0x30 k="roster"`): handle (opaque host number), kind, species/type,
   persistent key (animal GUID / staff ID if the probe shows they survive a save), position. The guest binds each
   handle by key, then SyncUUID, then nearest of the same species/type. Never by raw entity ID (rule 3).
2. **Motion.** Host streams rows `[handle, x, y, z, yaw]` on `0x31 k="mobs"`, about 24 rows every 0.1 s, round robin.
   The DLL keeps only the newest `0x31` per 50 ms, so one packet per tick.
3. **Follow.** Animals: the host pose is laid over the visual entity every frame and `TravelTo` walks the body along, for the
   gait. Staff: the pose is laid over their `Visuals` child, with the walk / stand animation set through `StaffState`.
   Both keep their AI. Rejected after live tests: suspending staff (drawn dangling 2 m up) and `TravelTo` on staff (thrown
   hundreds of metres). Never `AttemptRequestToTransport*` (that boxes the animal, ANI-02).
4. **Life cycle.** Only the host's births and deaths count. The guest stops sending its own; the roster repairs
   the rest (missing = spawn, extra for several rosters = remove), and never from a partial roster.
5. **Safety.** Guest role only, released on disconnect; animals without a loaded visual are skipped; no state is saved
   (SaveGuard already blocks guest saves).

## Steps
- [x] Probe live: GUID / staff ID stability, `TravelTo`, `SetPosition`, `SetStaffMemberSuspended` on real AI animals and staff.
- [x] Write a failing live case (guest-side follow), then implement `pz2coop.mobsync.lua`.
- [x] Offline tests: module test + two-peer E2E (no echo, bad packets, partial roster).
- [x] Live solo PASS; docs; commit. Two-PC check stays with the user.
