# G4 Physics objects: peer collision and duplicates (GOAL)
Files: `pz2coop.physicssync.lua`, `pz2coop.at_physics_sync.lua`.
Likely causes: mirrored objects lack a collision body; duplicates come from spawn-on-update when the spatial key changes after a hit. Use an identity that survives movement.

/goal Extend `physics_sync` with checks that (1) a synced physics object on the guest blocks a walking avatar, and (2) after the host hits an object exactly one instance exists on each peer. Done when both FAIL first, then PASS cold, and existing physics_sync checks pass.
