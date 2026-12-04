# G1 Build-sync audit and fix (GOAL)
Covers: many build sync issues; guest builds flicker then vanish; paths flicker and lag.
Files: `pz2coop.buildsync.lua`, `pz2coop.at_mirror_place.lua`, `pz2coop.at_build_queue.lua`, `pz2coop.at_build_water.lua`.
Suspects: undo/ledger echo, replace-on-confirm loop, path retry storm at high latency. Add a 350 ms latency option to the test harness if none exists.

/goal Build one of each category (path, scenery, barrier, habitat, water, terrain) through the existing `mirror_place` and `build_water` plans, extended with a check that each object still exists on the mirrored side N seconds later. Find and fix any that vanish or are re-created repeatedly. Done when every added AUTOTEST_CHECK PASSes on a cold run and path re-placements stay under 1 per object per second.
