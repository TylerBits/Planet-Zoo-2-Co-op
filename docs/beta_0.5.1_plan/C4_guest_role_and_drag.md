# C4 Guest role lock and host drag (CLAUDE)
Bugs: Builder->Guest does not teleport to park entrance in third person; all camera modes stay usable; host should drag guests in free cam, not via menu button.
Spec: `docs/beta_0.5_plan/04_guest_role_and_dragging.md`. Reuse `GetParkEntranceFocus`, `DoesScenarioPreventModeChange`, `WalkingCamera.GetStartingPos`.
Files: `pz2coop.presence.lua`, `managers.pz2coopmanager.lua`, `pz2coop.bridge.lua`, `pz2coop.actions.lua`, `CoopMenu.js`.
Plan: (a) on role_changed to viewer: `relocate` to entrance, enter WalkingCamera, block other modes. (b) host free-cam: raycast guest avatar, drag with `$PickedUp_Loop`/`$PickedUp_Out`, send `relocate` on drop; keep menu Move as fallback.
Verify: `players`, `avatar_ui` solo for (a). Drag: 2-PC.
