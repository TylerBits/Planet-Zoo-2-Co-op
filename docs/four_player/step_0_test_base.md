# Step 0: test base

Read first: [master plan](../FOUR_PLAYER_PLAN.md). No production changes in this step.

## Task 0.1: four players offline
Extend `tools/test_two_peer_e2e.py` (`make_peer`, `pump_wire`), or add `tools/test_four_peer_e2e.py` reusing its harness.
If added, register it in `tools/run_all_tests.py`.
- One host VM and three guest VMs, each in its own slot.
- Relay as `PeerHub` does: stamp the sender, check the role, skip the sender, do not relay `0x01`.
- Use the full host-only set from `docs/NETWORK_PROTOCOL.md`. The current `HOST_ONLY` lacks `0x04` and `0x31`.
- Allow a delay per guest. Keep order within one connection; allow reordering between guests. Seed any randomness.

## Task 0.2: failing cases
One case per flaw, each seen to fail for the stated reason: A2, A4, A5, A8, A9, B1, B2, B3, B4, B6. Add A3 if the harness
can model ground heights; otherwise leave it to a live probe in step 3. Where the harness cannot show a flaw because it
lives in the DLL (B1), use a selftest case.

Keep failing cases in a separate expected-failure list that does not break `run_all_tests.py`. The list must fail when a
case starts passing, so each later step removes its cases.

## Task 0.3: two-PC baseline (user)
Protocol v3 has never run between two PCs. Ask the user to run the 2-PC part of `docs/RELEASE_CHECKLIST.md`, including
join, role change, kick and ban. Keep both `diag.log` files. Problems found here come before step 1.

## Exit criteria
- `python tools/run_all_tests.py --quiet` passes.
- Each flaw above has a failing case, or a note in the master plan that it did not reproduce.
- The 2-PC result is recorded in `docs/HANDOFF.md`.
