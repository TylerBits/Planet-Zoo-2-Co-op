# Step 6: raise the cap

Read first: [master plan](../FOUR_PLAYER_PLAN.md). Needs steps 0-5 and the user's 3 and 4 PCs.

## Task 6.1: dev builds only
Allow 4 players in development builds, using the project's existing dev/release build switch. Release builds stay at 2. Show
the real maximum in the UI; search for "2-player", "partner" and "friend" texts that are wrong with more players.

Done: `python tools/build_dll.py --players 4`, then `python tools/build_ovl_mod.py --install`. `dev_cycle.py` builds 2 again when
the DLL sources changed. Every PC needs the same build (DLL and pack); the host's DLL sets the limit.

## Task 6.2: three PCs, then four
Install the same build on each PC. Keep every `diag.log`. Run the list with 3 PCs first; repair problems before adding the
fourth.

| # | Check | Pass when |
|---|---|---|
| 1 | All build for 60 min in Sandbox, then in Challenge | No crash; digests match at the end; nothing lost |
| 2 | Two players join at once while others build | Both load; nobody else reloads; no edit is lost |
| 3 | A builder leaves mid-edit and rejoins | Others are undisturbed; the zoo matches |
| 4 | Two builders edit the same path, fence, terrain and object | All zoos match within the agreed delay |
| 5 | All place large blueprints | Delay and frame time stay within the limits from step 5 |
| 6 | Promote, demote, kick and ban with everyone connected | Only the target is affected |
| 7 | One player on a slow connection | Others are not slowed; the slow one catches up or is dropped with a message |
| 8 | All walk, emote, sit and ride | Each shows correctly on every PC |
| 9 | Host leaves; host quits | Every guest returns to the main menu |
| 10 | Undo and redo by each player | Only that player's edits change |
| 11 | Franchise zoo | Sync stays off |

Where step 3 or 4 used a Resync fallback, check 4 passes when the difference is reported and that Resync restores it.

## Task 6.3: release
- Set `kLobbyPlayers = 4` for release builds. `kMaxPlayers` stays 10.
- Run the offline tests, all required live plans cold, and `docs/RELEASE_CHECKLIST.md`.
- Update `docs/HANDOFF.md`, `docs/ARCHITECTURE.md`, `docs/NETWORK_PROTOCOL.md` and the Nexus text. Claim only what the
  table above proved. State that v4 does not connect to older versions.
- Publishing needs the user's explicit approval.

## Exit criteria
Every row passes with 4 PCs on the release candidate. If a row fails, the release stays at 2 or at the highest count proven.
