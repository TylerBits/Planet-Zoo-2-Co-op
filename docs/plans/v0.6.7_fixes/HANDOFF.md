# v0.6.7 fix pack handoff (2026-12-16)

Plan: `README.md` in this folder (table + per-fix loop). Reports: `python tools/fetch_reports.py <n>`; local copies in `build/reports/{16,17,19,20}/`.

## Done (committed on `main`, nothing pushed)
| Doc | Commit | State |
|---|---|---|
| 01 Career re-seat crash (`PHY-03`) | `64fe56c` | Cap 2 re-seats/object, 60 s apart, hold 10 s after local build (`NoteLocalBuild`). Offline 37/37 + cold live 6 plans ALL PASSED. **2-PC retest pending** (guest, 340 ms ping, places food enrichment in Career zoo). In `docs/PENDING_2PC.md` |
| 02 Feedback UI | `0a68ae2` | Partial. CSS: scroll + white tag icon (offline only). **Open:** Ctrl+C/V/A, Shift+Enter live in the game's own `InputField` JS; unpack game JS first, no guessing |
| 03 Crash report version (`LOG-04`) | `388d674` | `parseCrashHeader` in `bug_report.cpp`; selftest + live `mirror_place` PASS. Ships with next DLL |

## Next
- Doc 04 explore camera (`pz2coop.actions.lua`; read `docs/LUA_API_MAP.md` lines 1-25 first; step height needs engine param, investigate only).
- Doc 05 sync gaps (seasonal aesthetic, edu boards, research kick breadcrumb, $0.01 drift).
- Doc 06 undo/aquarium/resync speed (ID is `BLD-22`; `BLD-21` was already taken).
- Doc 02 remainder (InputField keys).

## Gotchas
- Python text-mode writes on Windows turn LF into CRLF: use `newline=''` or `sed -i 's/\r$//'`. Verify gate blocks CRLF in `.lua`.
- Do not edit files while `dev_cycle` runs (`differs after packing`).
- Boot death with no `AUTOTEST_META`: rerun once, cold, alone.
- Gate needs live PASS for plans tied to touched code (`buildsync` -> 5 plans; `proxy_dll` -> `mirror_place`). Batch: `python tools/build_ovl_mod.py --install && python tools/test_live_game.py --plan <list> --quiet`.
- Root `handoff.md` (laptop move, 2026-12-14) is the user's untracked file (Windows is case-insensitive): not overwritten, this file is separate.
- Untouched user files: `docs/status_site/checks.js`, `latest.json`, `PLAN.md`.
- Unrelated memory/note: no release done; release = build only per memory.

## Update 2026-12-16 (later)
| Doc | Commit | State |
|---|---|---|
| 04 Explore camera `AVA-12` | `33e9546` | Door interact clip removed; donate bins and info boards `noPrompt`. Offline 37/37, cold `avatar_ui,players` PASS. Open: idle walk-in-place (only turn-step code in `Avatar.UpdateAnimation` plays walk at 0 speed; needs live repro), 40 cm step (`FEAT-01`, `Presence.MaxStepUpM`), rubberband `AVA-07/09`. 2-PC pending |
| 05 `SYNC-01` season host->guest | `cc49870` | Not reproduced. "Seasonal Aesthetic" = weather panel season slider (`MainHUD._UpdateApparentSeasonOverride`, hooked in `managers.pz2coopmanager.lua`). Only breadcrumb logs added. 2-PC pending |
| 05 `SYNC-02/03/04` | none | Not started |
| 06 `BLD-22` | none | Measured only (below) |

### Doc 06 measurement (`build/reports/20/diag.log`, host applying the guest's undo, guest ping 340+)
- Undo of 9 changes: fence region + water remove + parts. Each part delete is applied ~0.3 s after the last ("handed to the active editor" -> "remote part delete applied"), so a 13-change aquarium undo takes ~3 s and grows with part count. This is the host's one-part-at-a-time editor hand-off in `pz2coop.buildsync.lua` (~L2335-2400, `c_nRemoteGrace` 0.5 s, `Guard.nAfterMove` 1.0 s), not the network.
- Candidate: batch the part deletes of one undo into one editor request. Not tried (needs live profiling; risk to build sync).
- Not reproduced: paint left after premade undo; aquarium walls not removed. Log shows `removed 63 own pieces` for the aquarium fence region, so the walls report may be guest-side.

## Update 2026-12-16 (SYNC-04, SYNC-02 look)
- `SYNC-04` done: `3c2f2c8` (guest ledger compares integer cents) + docs `348891a`. Cold live `guest_resync,join_hold,session_ledger` ALL PASSED. 2-PC pending (`docs/PENDING_2PC.md`). The 1-cent case has no test of its own.
- `SYNC-02` looked at, no change. `nEducationRating` already rides the rep overlay (`managers.pz2coopmanager.lua` `c_tRepFields`). `pz2coop.careersync.lua` only syncs narrative objectives, nothing about education boards. Cause of "not updating until teleport" unknown: needs a live Career repro and the boards' API in `decompiled_lua` (do not guess). Next: grep decompiled_lua for the education board / education score UI, then add a breadcrumb or fix.
- `SYNC-03` (research kick) and doc 06 (`BLD-22`) and doc 02 InputField keys still open.

## Update 2026-12-16 (UI-05, SYNC-02/03 research; offline only)
- `UI-05` Shift+Enter: `BugReporter.js` capture-phase `keydown` guard (game `InputFieldBase.onWindowKeyDown` confirms on every Enter). Assertion in `tools/test_ui_js.mjs`; `node tools/test_ui_js.mjs` PASS. Uncommitted, offline only, NOT verified in game. Ctrl+C/V/A: no JS handler exists in `extracted/ui_files/.../InputField*.js`; likely no clipboard in the web view; not fixable offline.
- `SYNC-02`: mod has no education-board sync (no `education` API use in `src/ovl_ui` or `src/ovl_mod`). Setters confirmed in `decompiled_lua`: `SetEducationSourceContentTypeIndex`, `SetEducationSourceSpecies`, `SetMaximiseGuestEducation`, `SetSpeakerRadius`, `SetEducationSourceSelected`; reads `GetEducationSourceData`, `GetSpeciesForEducationSourceUI`, `GetContentTypesForEducationSourceUI`. Next: a live Career probe (set on host, read on guest), then a sync module + Tier-1 wire test.
- `SYNC-03`: `pz2coop.researchsync.lua` already logs; parked until it repeats.
- Remaining all need live work: `BLD-22` (profile undo batching), `AVA-12` idle walk-in-place, `FEAT-01` step height, SYNC-02 sync.

## Update 2026-12-16 (SYNC-02 design; user: do NOT ship 0.6.7 until all open items are fixed)
- Real symptom (report #20 digest): guest edits an education board (species/topic) and the host's board graphics do not update; guest education score lags until teleport.
- Template to copy: `src/ovl_mod/pz2coop.opensync.lua` (205 lines: 1 s poll, diff vs last state, packet 0x30 `{k=...}`, position-addressed, host drops viewer packets, applies update snapshot so no echo).
- Setters (write): `education:SetEducationSourceSpecies(id, sSpecies|nil)`, `SetEducationSourceContentTypeIndex(id, nIndex)`, `UnsetEducationSourceContentType`, `SetSpeakerRadius(id, r)`. Reads: `GetEducationSourceData(id)` (has `.sSpecies`, `.nType`; other fields UNKNOWN), `IsEducationSource(id)`, `GetSpeakerRadius`. Callers: `helpers.educationuiutils.lua:100,163-175`, `modularsceneryinfo_education.lua:94`.
- Missing: no API found to ENUMERATE education sources, nor entity->position getter. Next step: find how `pz2coop.physicssync.lua`/`buildsync` enumerate placed scenery + positions; add a live probe in an autotest that dumps `GetEducationSourceData` fields for a placed `fac_guest_habitateducationboard_02` in a Career zoo. Then new module `pz2coop.educationsync.lua` + register in `managers.pz2coopmanager.lua` + wire test.
- BLD-22 not started. Context was full at this point.
