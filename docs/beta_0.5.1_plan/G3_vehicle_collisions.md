# G3 Vehicle world border and NPC collision (GOAL)
Files: `pz2coop.at_vehicle_bounds.lua`, `pz2coop.vehicles.lua` (collision part only), maybe `src/proxy_dll/vehicle_patch.cpp` (selftests only).

/goal Extend `vehicle_bounds` so a research vehicle driven into the world border is stopped, and a vehicle driven through a guest, staff member and animal neither pushes nor collides with them. Done when both new checks FAIL before and PASS cold after, and existing vehicle_bounds and vehicle_coop checks still pass.
