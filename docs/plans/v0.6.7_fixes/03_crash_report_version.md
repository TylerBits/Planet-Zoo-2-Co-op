# 03 - Crash reports show "unknown" mod/game version (`LOG-04`, P2, #19/#20)

**Symptom:** Reports #16 #17 #19 show `Mod version: unknown / Game mode: unknown / Co-op role: none` although `crash_*.log` header holds `mod_version`, `game_mode`, `coop_role`. Cause: report is sent from the main menu after the restart.
**Anchors:** grep `Mod version` / `report_submit` in `src/ovl_mod/` and `tools/fetch_reports.py`; crash header format in `src/proxy_dll/` crash writer.
**Tier-1:** parse the 3 saved logs in `build/reports/{16,17,19}/crash_*.log`: assert the filled fields equal the header values.
**Fix:** when a report attaches a `crash_*.log`, read its header lines and use them in place of live state (label "from crash log").
**Done:** offline green. Rebuild needed to ship; no live plan.
