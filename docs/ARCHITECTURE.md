# System Architecture & Synchronization Design (`docs/ARCHITECTURE.md`)

## 0. Status (retail reality)
`docs/HANDOFF.md` → "Current state" is the source of truth; any public feature claim (Nexus page) must match it.

| Tag | Item |
|---|---|
| `[IMPLEMENTED]` | Shared-memory Lua ⇄ DLL bridge (`mem_bridge.*`), Esc-menu Co-op UI, Main-menu Join Friends, Steam lobby host/join, LZ4 packet/save compression (`lz4_codec.hpp`, `kFlagLz4`), building groups (place/move/delete), loose scenery (place/delete), paths (area sync), terrain brush strokes (`0x23`, `pz2coop.terrainsync.lua`), water/lakes (`0x22`, `pz2coop.watersync.lua`), staff hire/fire (`0x30`, `pz2coop.staffsync.lua`), exhibit & habitat animals + waypoints (`0x30`/`0x31`, `pz2coop.animalsync.lua`), research tier unlocks (`0x30`, `pz2coop.researchsync.lua`), career sync (`pz2coop.careersync.lua`), host cash + game speed + time-of-day ledger (`0x11`), baseline save transfer, third-person locomotion & camera polish (`pz2coop.avatar.lua`, `pz2coop.presence.lua`), Radial Emote Wheel + world object interactions + held props (`EmoteWheel.js`, `pz2coop.actions.lua`), 4-seat Research Vehicles (`0x12`/`0x13`, `pz2coop.vehicles.lua`) |
| `[OFF]` | Fence/habitat-wall receiving (`c_bApplyFences`, game hangs), WebSocket `ws://127.0.0.1:27099` + named pipe (compiled out of Release DLL), verbose diagnostic IAT hooks (`PZ2COOP_DEV_DIAG=OFF` in Release), file-polling bridge (file I/O stubbed in retail) |
| `[PLANNED]` | Conservation credits overwrite (no engine setter found), native CPU `IKHeadLook` / `IKFootPlant` prototype on skeletal `.mani` rigs |

Two-PC verification: initial two-PC session passed for host/join, baseline save transfer, groups, loose scenery, and paths; newer modules (water, terrain, staff, animals, research, actions, vehicles) are offline-tested and awaiting live two-PC validation.

## 1. High-Level Data Flow
Network transport (`version.dll`) is kept separate from game logic (`.ovl` Lua + UI) across a local, in-process bridge:

```
[Host PC]                                              [Client PC]
PlanetZoo2.exe                                         PlanetZoo2.exe
 ├─ .ovl Lua (pz2coop.* managers, buildsync,            ├─ same
 │   regionsync, ui, presence, actions, vehicles)       │
 │      ▲▼ shared-memory bridge (Lua table scanned by DLL)
 └─ version.dll (C++20 proxy)                           └─ version.dll
     ├─ SPSC ring buffers, echo guard, LZ4                  │
     └─ steam_api64.dll ISteamNetworkingSockets ── Valve SDR (UDP relay) ──►
```

## 2. Crossing the Cobra Lua Sandbox Boundary
Cobra strips `io`/`os`; in retail, file I/O and HTTP from Lua are also stubbed.
- `[IMPLEMENTED]` **Memory bridge:** Lua keeps an integer table tagged with magic `0x5A32434F4F500000`; the DLL finds it
  in process memory (TValue stride 24) and exchanges JSON lines both ways. Pumped from wrapped `Game.GameScript.OnAdvance`.
- `[IMPLEMENTED]` **UI:** Gameface JS ⇄ Lua via the data store and engine events (`LUA_API_MAP.md` §10). JS never talks
  to the DLL directly.
- `[OFF]` WebSocket `ws://127.0.0.1:27099` / pipe `\\.\pipe\PZ2CoopPipe` (compiled out of Release) and file polling.

## 3. Sync Problems

### A. Initial Session Baseline (Save Handshake) — `[IMPLEMENTED]`
Host lobby → 6-char Base62 room code. On join, host saves; DLL streams the LZ4-compressed save over reliable channel 0 as
`SAVE_CHUNK_DATA`, client writes the fixed file `PZ2Coop/rx_save.bin` and loads it.

### B. Echo Loop Prevention — `[IMPLEMENTED]`
- Outgoing: if `g_IsApplyingRemoteAction`, drop. Else serialize and queue.
- Incoming: set the flag, run the apply job, clear it. Lua also absorbs detections near a just-replayed remote key.

### C. Spatial Addressing — `[IMPLEMENTED]` for groups, loose scenery, paths
Never send entity IDs as identity.
- Building groups: blueprint file + AABB centre; drift corrected by preview-measure-shift before commit.
- Loose parts: resource name + position + yaw/pitch/roll, applied via `editMode:RequestUndoOperation`.
- Deletes: position (cm) + radius; group ID only as a lookup hint, verified by position.
- Paths: area replace (`0x22`) with a blueprint of the path chunks in the changed AABB.

### D. Terrain & Water — `[IMPLEMENTED]` (offline-tested)
- Terrain (`0x23`, `pz2coop.terrainsync.lua`): wraps `TerrainEditMode` to batch held brush strokes and replays via `CreateTerrainUndoOperationsHierarchy`.
- Water (`0x22`, `pz2coop.watersync.lua`): diffs `gameterrain:GetAllLakes()` on `LakeUpdate`, replaying lake add/remove via preview/remove operations.

### E. Economy, Research, Animals & Staff — `[IMPLEMENTED]` (offline-tested / partial live-verified)
- Economy: host authoritative; `LEDGER_SYNC_1HZ` (`0x11`) overwrites client cash (float32: $8 steps at $100M), game speed, and apparent time of day. Conservation credits setter `[PLANNED]`.
- Research (`0x30`, `pz2coop.researchsync.lua`): syncs tier unlocks via `research:SetTierForTopic`.
- Staff & Animals (`0x30`/`0x31`, `pz2coop.staffsync.lua`, `pz2coop.animalsync.lua`): macro events and periodic waypoints keyed spatially / by deterministic `SyncUUID`.

### F. Staff, Animal & Visitor Mirror — `[IMPLEMENTED]` (live solo, 2-PC untested)
A guest sees the host's staff, habitat animals and nearby park visitors (`pz2coop.mobsync.lua`, `pz2coop.visitorsync.lua`).

#### Design: host-authoritative, guest follows
1. **Identity.** Host sends a reliable roster (`0x30 k="roster"`): handle (opaque host number), kind, species/type,
   persistent key (animal GUID / staff ID if the probe shows they survive a save), position. The guest binds each
   handle by key, then SyncUUID, then nearest of the same species/type. Never by raw entity ID (rule 3).
2. **Motion.** Host streams rows `[handle, x, y, z, yaw]` on `0x31 k="mobs"`, about 24 rows every 0.1 s, round robin.
   The DLL keeps only the newest `0x31` per 50 ms, so one packet per tick.
3. **Follow.** Animals: the host pose is laid over the visual entity every frame and `TravelTo` walks the body along, for the
   gait. Staff: the pose is laid over their `Visuals` child, with the walk / stand animation set through `StaffState`.
   Both keep their AI. Rejected after live tests: suspending staff (drawn dangling 2 m up) and `TravelTo` on staff (thrown
   hundreds of metres). Never `AttemptRequestToTransport*` (that boxes the animal, ANI-02).
4. **Life cycle.** Only the host's births and deaths count. The guest stops sending its own; the roster repairs
   the rest (missing = spawn, extra for several rosters = remove), and never from a partial roster.
5. **Safety.** Guest role only, released on disconnect; animals without a loaded visual are skipped; no state is saved
   (SaveGuard already blocks guest saves).

#### Park visitors (NPC-02)
Same idea, `pz2coop.visitorsync.lua`: around the friend's camera (120 m, at most 200 people) the guest shows the host's visitors.
- **List:** the Lua component manager `SelectAndEditComponent` knows every visitor entity (count equals `GetNumGuests()`).
- **Identity:** the visitor's name is kept in the save (same name, age and gender after a reload), so everybody who was in the
  park when the friend joined is the same person. Later arrivals are stood in for by a free local visitor of that age and gender.
- **Show:** pose over the `Visuals` child; clip `<C|T|A><M|F>$WalkBase` / `$StandBaseIdle01` through
  `api.animationcontrol.SetBaseAnimation` with blend time 0 (with a blend, the engine's own clip wins).
- **Extra local visitors** inside the area are hidden (`guests:SetPeepHidden(guest, bHidden)`, the guest entity, not its visual).
- **Crowd size:** `ParkRatingManager:SetGuestCap(host's number)`; the park sheds about one visitor a second. Restored on leaving.
- **Limits:** faces and clothes of people who arrive after joining; sitting, eating, filming (shown standing); people whose local
  copy is inside a shop, toilet or ride; litter; anybody beyond the area; visitor info panels.

## 4. Hard Invariants
- Zero Frontier files in Git or release archives. UI changes ship only as anchor patches (`src/ovl_ui/*_patch.js`)
  applied at build time to the player's own game files.
- Steam AppID `3219030` only, taken from the running game. Never Spacewar `480`, never a `steam_appid.txt` override.
- Sync only in offline/local parks (Sandbox, Challenge, Career); Franchise disables all hooks (`managers.pz2coopmanager.lua`).
- No DLC/content unlocking, no ownership checks bypassed.
- Received data never chooses a local path: incoming files go to fixed names (`rx_save.bin`, `rx_<n>.bin`) in `<game>\PZ2Coop\`.

## 5. Setup-era notes (moved from `AGENTS.md`, historical)

### Repository structure

```

PZ2-Coop/
├── CLAUDE.md                        # Master instructions for Claude Code
├── docs/
│   ├── ARCHITECTURE.md              # IPC, Threading, and Sync Architecture
│   ├── NETWORK_PROTOCOL.md          # Binary packet layouts & Steam P2P channels
│   └── LUA_EXTRACTION_GUIDE.md      # cobra-tools + unluac pipeline spec
├── tools/
│   ├── cobra-tools/                 # OpenNaja .ovl unpacker/repacker
│   ├── unluac.jar                   # Lua bytecode decompiler
│   └── extract_all_lua.py           # Automated .ovl -> readable .lua pipeline
├── decompiled_lua/
│   └── vanilla/                     # Extracted & decompiled PZ2 scripts (post-install)
└── src/
├── proxy_dll/                   # CMake C++20 version.dll + Steamworks P2P + IPC Server
│   ├── CMakeLists.txt
│   ├── version.def
│   ├── dllmain.cpp
│   ├── spsc_queue.hpp
│   ├── steam_p2p.hpp
│   ├── steam_p2p.cpp
│   ├── ipc_bridge.hpp
│   └── ipc_bridge.cpp
└── ovl_mod/                     # ACSE-compatible Lua scripts & UI WebSocket bridge

```

### Two-stage execution workflow (Pre-Install vs. Post-Install)
- **Stage A (Pre-Install Ready — Execute Immediately):**
  1. Build the complete C++20 `src/proxy_dll/` project (CMake, all 17 `version.dll` System32 exports, `steam_api64.dll` dynamic resolver, Lobby Base62 room-code generator, SPSC lock-free queues, and Localhost WebSocket / Named Pipe IPC server).
  2. Build `tools/extract_all_lua.py` that automatically detects the *Planet Zoo 2* Steam installation path, unpacks `.ovl` archives via `cobra-tools`, checks for the `\x1bLua` bytecode header, and decompiles `.luac` files via `unluac.jar`.
- **Stage B (Post-Install — Execute Once Game Files Exist):**
  1. Run `tools/extract_all_lua.py` against `\Win64\ovldata\`.
  2. Audit `./decompiled_lua/vanilla/` and generate `docs/LUA_API_MAP.md` with exact file paths and function signatures.
  3. Generate `src/ovl_mod/` Lua hooks for Save/Load handshakes, Blueprint/Clipboard sync, Path/Terrain tool parameters, and Finance/Animal dispatchers.
