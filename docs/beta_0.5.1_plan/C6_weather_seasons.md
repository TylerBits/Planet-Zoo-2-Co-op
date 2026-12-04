# C6 Weather, seasons, winter guest NPCs (CLAUDE)
Bugs: weather and seasons not synced; winter guest NPCs differ between peers.
Files: `pz2coop.driftsync.lua`, `pz2coop.visitorsync.lua`, `pz2coop.at_visitor_sync.lua`, `docs/LUA_API_MAP.md` section 7.
Plan: grep updated `decompiled_lua/vanilla` for season/weather managers, record in `LUA_API_MAP.md`, then add host->guest sync like `sl_tod_override`. Winter NPC look likely follows season; confirm before adding more.
Verify: new `sl_season_*` / `sl_weather_*` checks. Host side solo; guest side 2-PC.
