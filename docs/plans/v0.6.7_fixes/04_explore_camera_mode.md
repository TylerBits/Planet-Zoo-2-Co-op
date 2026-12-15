# 04 - Camera mode: Explore (`AVA-12`, P1, #20)

Items: remove door-open animation; no donate popup on donate bins and no read-info popup on signs; idle avatar plays walk animation; steps of ~40 cm (rock stairs) cannot be climbed; sit/stand-up rubberband (`AVA-07/09`, see v0.6.3 doc 06).
**Anchors:** `pz2coop.actions.lua` interaction filters (v0.6.3 doc 05 `AVA-10/11`, reuse), avatar animation state code (grep `idle`, `walk`).
**Rules:** read `docs/LUA_API_MAP.md` lines 1-25 first. Step height / capsule needs an engine param: investigate, do not guess (AGENTS rule 7).
**Tier-1:** filter table test (door, donate bin, info sign blocked). Idle: speed 0 -> idle state test.
**Live:** `avatar_ui`, `players` cold once. Step height and rubberband: 2-PC check.
