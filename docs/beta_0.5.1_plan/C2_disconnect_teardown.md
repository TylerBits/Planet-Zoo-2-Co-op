# C2 Disconnect / leave / kick teardown (CLAUDE, 2-PC)
Bugs: "host connection lost" screen cannot be closed, exit button dead; guest leaving co-op stays in host's world; guest kicked during loading screen stays loading. Related: NET-01.
Files: `pz2coop.saveguard.lua`, `pz2coop.ui.lua`, `CoopMenu.js`, `managers.pz2coopmanager.lua`, `pz2coop.bridge.lua`.
Plan: one `Teardown(reason)` for host-lost, self-leave, kick, including loading state; popup exit calls it.
Verify: solo autotest forcing each reason, asserting UI closed and back at start. Network cases: 2-PC only.
