# 03 - Crash reports show "unknown" mod/game version (`LOG-04`, P2, #19/#20)

**Symptom:** Reports #16 #17 #19 show `Mod version: unknown / Game mode: unknown / Co-op role: none` although `crash_*.log` header holds `mod_version`, `game_mode`, `coop_role`. Cause: report is sent from the main menu after the restart.
**Anchors:** grep `Mod version` / `report_submit` in `src/ovl_mod/` and `tools/fetch_reports.py`; crash header format in `src/proxy_dll/` crash writer.
**Tier-1:** parse the 3 saved logs in `build/reports/{16,17,19}/crash_*.log`: assert the filled fields equal the header values.
**Fix:** when a report attaches a `crash_*.log`, read its header lines and use them in place of live state (label "from crash log").
**Done:** offline green. Rebuild needed to ship; no live plan.

## Status (2026-12-16): fixed offline
- `src/proxy_dll/bug_report.cpp`: `parseCrashHeader()` reads `mod_version`, `game_mode`, `coop_role (peers=N)` from the attached `crash_*.log` header (stops at the stack trace); `submitReport()` uses them instead of the menu session's values when a crash log is attached.
- Test: `selftest.cpp` ("report: crash header ..."), full suite PASS 37/37. Needs a DLL rebuild to ship; offline only, NOT verified in game.
