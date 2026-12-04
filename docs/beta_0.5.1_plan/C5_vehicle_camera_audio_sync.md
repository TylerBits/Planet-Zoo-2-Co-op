# C5 Vehicle camera, audio, placement, speed multiplier (CLAUDE)
Bugs: camera misaligned at high speed/turns; friend's engine sound silent (VEH-04); sync issues placing research vehicles; host speed multiplier not applied to guests until resync.
Files: `pz2coop.vehicles.lua` (use `agent_status.py --symbols`), `pz2coop.researchsync.lua`, `pz2coop.at_vehicle_coop.lua`.
Plan, 3 commits: (1) camera update after pose smoothing, same tick. (2) audio: find a real speed/RPM input in `decompiled_lua/vanilla`; if none, report and stop (rule 7). (3) speed multiplier in periodic host broadcast and join snapshot; reproduce placement with `at_vehicle_coop`.
Verify: `vehicle_coop`, `vehicle_bounds`.
