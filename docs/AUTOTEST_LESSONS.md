# PZ2-Coop Autotest Lessons

Persistent failure signatures, root causes, and verified fixes learned from autotest runs.
`tools/test_live_game.py` automatically matches `SIGNATURES:` against this file on FAIL and prints `KNOWN_FIX_HINT:` lines directly in the failure packet.

Add new lessons whenever a new failure signature is diagnosed and fixed:
```bash
python tools/autotest_learn.py record --sig "<error substring or regex>" --cause "<why>" --fix "<verified fix>" [--plan "<plan>"]
```

## [2026-12-03] STALE BUILD in AUTOTEST_META
- **Signature:** `STALE BUILD`
- **Plan:** *
- **Cause:** Installed OVL/DLL in the game folder does not match the current workspace hash (or `PlanetZoo2.exe` locked `version.dll` during install).
- **Fix:** Run `taskkill /IM PlanetZoo2.exe /F`, then `python tools/build_ovl_mod.py --install` (or `python tools/dev_cycle.py --plan <plan>`).

## [2026-12-03] Missing mirror_place path fixture
- **Signature:** `test_path.bin`
- **Plan:** mirror_place
- **Cause:** `<game>\PZ2Coop\test_path.bin` was removed (e.g. by `build_ovl_mod.py --uninstall`) and not restored from `build/fixtures/`.
- **Fix:** Host a zoo, draw one path, wait ~2 s, then run `python tools/test_live_game.py --save-path-fixture`.

## [2026-12-03] Missing local capture for Lua builtin
- **Signature:** `attempt to call global`
- **Plan:** *
- **Cause:** Cobra Engine `module()` hides Lua globals; calling a builtin without `local x = global.x` raises nil at runtime.
- **Fix:** Capture the builtin at the top of the module (`local pairs = global.pairs`, etc.) and run `python tools/run_all_tests.py --quiet`.

## [2026-12-03] Transient Steam early exit during boot
- **Signature:** `exited before AUTOTEST_META`
- **Plan:** *
- **Cause:** Steam bootstrapper occasionally restarts the game process once on cold launch.
- **Fix:** Rerun the plan once cold (the runner auto-retries up to `--retries 2` by default); only investigate if it fails twice in a row.
