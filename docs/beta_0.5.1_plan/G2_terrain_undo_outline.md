# G2 Terrain undo and blue outline (GOAL)
Files: `pz2coop.terrainsync.lua`, `pz2coop.at_mirror_place.lua`.

/goal Add live checks that (1) a guest terrain edit followed by undo restores terrain on host and mirror, and (2) after the edit completes no selection/outline entity remains on the other peer. Done when both checks FAIL before the fix and PASS cold after, and existing terrain plans still pass.
