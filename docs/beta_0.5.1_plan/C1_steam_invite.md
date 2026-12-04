# C1 Steam invite join flow (CLAUDE, 2-PC)
Bugs: invite from main menu joins but shows no join UI; invite while in a world does nothing.
Files: `pz2coop.ui.lua`, `managers.pz2coopmanager.lua`, `pz2coop.bridge.lua`, `src/ovl_ui/JoinFriends.js`, `pz2coop.at_join_hold.lua`, `src/proxy_dll/ipc_bridge.cpp`.
Plan: trace invite callback -> Lua event. Main menu: show the join-progress UI. In world: confirm, leave via save guard, then join.
Verify: new `at_join_hold` case simulating the invite event (solo). Real invite: 2-PC only.
