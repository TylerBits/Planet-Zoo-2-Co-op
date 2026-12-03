# Beta 0.5 (Beta 3 Playtest) Multi-Step AI Execution Plan

This folder breaks the Beta 0.5 playtest report (`BUG-01`..`BUG-06` and `IMP-01`..`IMP-06`) into **six self-contained, subsystem-grouped execution steps**. Grouping by shared files keeps each AI session token-efficient, minimizes merge conflicts, and establishes clean atomic commit boundaries.

---

## 1. Master Tracking Table

| Order | Step File | Covered IDs | Subsystem & Summary | Dependencies | Status |
| :---: | :--- | :--- | :--- | :--- | :---: |
| 1 | [`01_join_flow_and_steam.md`](./01_join_flow_and_steam.md) | `BUG-01`, `BUG-03`, `BUG-04`, `IMP-05` | Sandbox join hang fix, Steam invite Rich Presence & join callbacks, Host join progress, join timeouts, Cancel button, and disconnect reason feedback | None | [ ] |
| 2 | [`02_ui_polish_and_name_tags.md`](./02_ui_polish_and_name_tags.md) | `BUG-06`, `IMP-06` | Fix `WidgetType_WidgetLabel` flickering during build mode; remove blue background on `"Playing with (name)"`; concise Co-op UI copy & scannable role badges | Step 01 | [ ] |
| 3 | [`03_staff_hire_and_seats.md`](./03_staff_hire_and_seats.md) | `BUG-02`, `BUG-05` | Fix Host crash on remote staff hire; fix player-guest sitting conflicts with mirrored/hidden NPCs | None (parallelizable with 01–02) | [x] |
| 4 | [`04_guest_role_and_dragging.md`](./04_guest_role_and_dragging.md) | `IMP-02`, `IMP-03` | Strict Guest role (park entrance spawn, Return to Entrance/Unstuck, no free-cam, no local build, live role switch); Host dragging walking Guests | Step 02 | [x] |
| 5 | [`05_unlimited_research_vehicles.md`](./05_unlimited_research_vehicles.md) | `IMP-04` | Remove 1-outpost placement cap (`bMultipleOutposts` C++ patch) & refactor `pz2coop.vehicles.lua` for multi-vehicle spatial keying, seats, and recall | Step 04 (soft) | [x] |
| 6 | [`06_physics_object_sync.md`](./06_physics_object_sync.md) | `IMP-01` | Live Havok/transform probe + smoothed, host-authoritative physics object sync with concurrent interaction handling | Step 01 | [ ] |

### ID-to-Step Quick Map

- **BUG-01** (Sandbox Infinite Loading) -> [Step 01](./01_join_flow_and_steam.md)
- **BUG-02** (Host Crash on Staff Hire) -> [Step 03](./03_staff_hire_and_seats.md)
- **BUG-03** (Steam Invite Missing Join Button) -> [Step 01](./01_join_flow_and_steam.md)
- **BUG-04** (No Join Progress on Host UI) -> [Step 01](./01_join_flow_and_steam.md)
- **BUG-05** (Sitting Conflicts with NPCs) -> [Step 03](./03_staff_hire_and_seats.md)
- **BUG-06** (Name Tag Flickering While Building) -> [Step 02](./02_ui_polish_and_name_tags.md)
- **IMP-01** (Physics Object Sync) -> [Step 06](./06_physics_object_sync.md)
- **IMP-02** (Strict Guest Role Behavior) -> [Step 04](./04_guest_role_and_dragging.md)
- **IMP-03** (Host Dragging Walking Guests) -> [Step 04](./04_guest_role_and_dragging.md)
- **IMP-04** (Unlimited Research Vehicle Posts) -> [Step 05](./05_unlimited_research_vehicles.md)
- **IMP-05** (Join Timeout, Cancel & Clear Feedback) -> [Step 01](./01_join_flow_and_steam.md)
- **IMP-06** (UI Styling & Cleanup) -> [Step 02](./02_ui_polish_and_name_tags.md)

---

## 2. Confirmed Working Regression Checklist (Preserve Across All Steps)

Every step MUST preserve the Beta 0.5 baseline. Do not regress any of the following:

- [ ] Joining a room and joining via room code both work.
- [ ] Roles work properly, including Steam friends automatically receiving the `Builder` role and switching a player from `Guest` to `Builder`.
- [ ] Kick and Teleport work correctly.
- [ ] Jump to Friend and Walk-Beside camera work.
- [ ] Guest mode and Build mode sync properly.
- [ ] All NPCs and animal positions sync accurately.
- [ ] Paths sync accurately.
- [ ] Guests return to the main menu when the Host leaves or crashes.

---

## 3. Global Engineering Guardrails (`AGENTS.md` Reminders)

- **Targeted edits only** on existing files (Lua modules are 70–174 KB); never leave `TODO` placeholders.
- **Echo suppression:** every outgoing hook checks `g_IsApplyingRemoteAction` / `Bridge.IsApplying()`.
- **Zero-ID spatial addressing:** never assume internal engine Entity IDs match across peers.
- **Thread safety:** Steam polling thread never touches Lua/game state; use SPSC queues / IPC bridge.
- **Sandbox & Challenge only:** Franchise disables sync; Steam AppID `3219030` only; zero Frontier files in Git or release zips; incoming packets never choose local file paths.
- **Verification before "fixed":** reproduce first, run offline tests + required live autotest plans (`tools/verify_gate.py`), quote verbatim `AUTOTEST_CHECK ... PASS` lines, and note 2-PC-only checks explicitly.

---

## 4. Independent Session Handoff Prompt Template

Copy and paste the prompt below into a fresh AI session, replacing `<STEP_FILE>` with the target file (e.g., `01_join_flow_and_steam.md`):

```text
Execute `docs/beta_0.5_plan/<STEP_FILE>` in this repository.

1. Run `python tools/agent_status.py` first to orient yourself.
2. Read `docs/beta_0.5_plan/README.md` (regression checklist) and `docs/beta_0.5_plan/<STEP_FILE>` completely.
3. Stay strictly within the step's In-Scope files and follow all rules in `AGENTS.md` (surgical edits, echo suppression, zero-ID spatial addressing, reproduce-first, live verification).
4. Implement every item in the step's Implementation Plan, then run all offline and live autotest plans listed under Verification & Exit Criteria (batching live runs at the end).
5. Quote verbatim `AUTOTEST_CHECK ... PASS` lines for live-verified items, explicitly flag any 2-PC-only checks that still need a two-machine test, update the checkbox in `docs/beta_0.5_plan/README.md`, and make the atomic commit described in the step file.
```
