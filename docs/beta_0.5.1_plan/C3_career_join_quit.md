# C3 Career join and quit (CLAUDE)
Bugs: cannot join friend's Career zoo (connected, stuck in main menu); friend cannot quit or return to lobby in Career after hosting.
Files: `pz2coop.careersync.lua`, `pz2coop.saveguard.lua`, `managers.pz2coopmanager.lua`, `pz2coop.at_session_ledger.lua`.
Plan: get both `diag.log` files first (investigate-first). Suspect Career load handoff or a stale host flag blocking quit. Fix root cause.
Verify: existing Career plans (`animal_career`, ...) plus a new quit-after-host case.
