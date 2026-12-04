# Wire Protocol & Steamworks P2P Specification (`docs/NETWORK_PROTOCOL.md`)

## 0. Status
Protocol `kProtocolVersion = 0x04` (not compatible with the released 0x02 or with 0x03; another version is disconnected). v3 and v4 are offline-tested and solo-regressed only, NOT verified between two PCs. Core packets (`0x02`/`0x03`, `0x11`, `0x20`, `0x21`, `0x22` paths) crossed two real PCs on 2026-11-25; newer sync modules are offline-tested / solo-verified. Feature claims: `docs/HANDOFF.md`.

| Tag | Packets |
|---|---|
| `[IMPLEMENTED]` | `0x01` hello (mod version + host game mode `Sandbox`/`Challenge`), `0x02`/`0x03` save transfer (**with LZ4 `kFlagLz4` block compression**), `0x11` ledger (cash + game speed + time of day), `0x20` place (groups, loose parts), `0x21` delete, `0x22` area sync (paths, fences / habitat walls (2-PC untested), water add/remove), **`0x23` terrain strokes** (batched brush dabs: push/pull, flatten, chisel, smooth, roughen, terrace, gradient, attract, curl, sharpen, paint, autopaint), **`0x30` staff hire/fire, exhibit add/remove, habitat animal contraceptive/remove, & research tier unlocks**, **`0x30 k="roster"` + `0x31` staff & animal mirror**, `0x10` presence (camera pose + walk mode), `0x12` presence avatar + **whitelisted player actions (`k = "action"`: emotes, props, sitting, world interactions)** + **4-seat vehicle events (`k = "vehicle"`: seat/swap, headlights, recall, respawn)**, **`0x13` 20 Hz driver vehicle pose (`VEHICLE_POSE_20HZ`)** |
| `[PLANNED]` | Conservation credits setter (no engine API found) |

Security rule: no incoming field (`0x02`, `0x20`, `0x22` or any other) may name a local path. Attachments and saves are
written only to fixed names (`rx_<n>.bin`, `rx_save.bin`) in `<game>\PZ2Coop\`.

## 1. Transport Layer (`ISteamNetworkingSockets`)
`version.dll` resolves `SteamInternal_FindOrCreateUserInterface` from the in-process `steam_api64.dll` (AppID `3219030` from the running game; never Spacewar `480`) and establishes two virtual channels over Valve's Steam Datagram Relay (SDR):

| Virtual Channel | Send Flags | Purpose | Max Frequency |
| :--- | :--- | :--- | :--- |
| **Channel 0 (Reliable)** | `k_nSteamNetworkingSend_Reliable` | Save handshake, group/scenery place+delete, path/water area sync, terrain strokes, animal/staff/research/avatar/action/vehicle events. | Event-driven |
| **Channel 1 (Unreliable)** | `k_nSteamNetworkingSend_UnreliableNoNagle` | 1 Hz host ledger (`0x11`), 20 Hz presence (`0x10`), 20 Hz vehicle pose (`0x13`), 10 Hz staff & animal poses (`0x31`). | 20 Hz |

## 2. Room Code Encoding (Base62 `CSteamID`)
To allow effortless joining without manual IP configuration:
- A 64-bit Steam Lobby ID (`0x01860000...`) has a fixed upper bits prefix (`AccountType = Chat`, `Universe = Public`).
- Strip the constant upper 32 bits and Base62-encode the lower 32-bit Lobby Instance ID into a 6-character alphanumeric Room Code (e.g., `PZ-8K4M`).
- Decoding reconstructs the full 64-bit `CSteamID` and calls `SteamMatchmaking()->JoinLobby(lobbySteamID)`.

## 3. Packet Header Structure (C++20 `pragma pack(1)`)
All packets transmitted across `ISteamNetworkingSockets` begin with a fixed 24-byte binary header:

```cpp
#pragma pack(push, 1)
enum class PacketType : uint8_t {
    HANDSHAKE_HELLO       = 0x01,
    SAVE_CHUNK_DATA       = 0x02,
    SAVE_LOAD_COMMIT      = 0x03,
    PLAYER_LIST           = 0x04,
    SAVE_BEGIN            = 0x05,
    SAVE_LOADING          = 0x06,
    CURSOR_TRANSFORM_20HZ = 0x10,
    LEDGER_SYNC_1HZ       = 0x11,
    PRESENCE_AVATAR       = 0x12,
    VEHICLE_POSE_20HZ     = 0x13,
    ACTION_PLACE_OBJECT   = 0x20,
    ACTION_DELETE_SPATIAL = 0x21,
    ACTION_PATH_STAMP     = 0x22,
    ACTION_TERRAIN_STROKE = 0x23,
    ACTION_ANIMAL_EVENT   = 0x30,
    ANIMAL_WAYPOINT_10HZ  = 0x31
};

struct PacketHeader {
    uint32_t   magic;          // Always 0x505A3243 ('PZ2C')
    uint8_t    version;        // Protocol version (0x04)
    PacketType type;           // PacketType enum
    uint16_t   flags;          // Bit 0: LZ4 Compressed
    uint32_t   sequence;       // Unreliable packets: monotonic per connection
    uint32_t   payload_size;   // Uncompressed/compressed byte count following header
    uint32_t   op;             // Edits: place in the host's order (0 = none)
    uint8_t    sender;         // Player slot stamped by the host (0 = host); a guest's own value is ignored
    uint8_t    reserved[3];
};
#pragma pack(pop)

```

### Lobby, relay and roles (`src/proxy_dll/peer_hub.hpp`) `[IMPLEMENTED]` (default: 16 players = 4 builders incl. host + up to 12 guests; `build_dll.py --players --builders`)
- Every guest is connected to the host only. The host stamps `sender` from the connection, checks the sender's role, and
  forwards to the other guests. `0x01` is never forwarded. Host-only types: `0x02 0x03 0x04 0x05 0x11 0x31`.
- `PLAYER_LIST` (`0x04`, host -> guest): `{self, list = [{slot, role = "host" | "builder" | "viewer", id, name}]}`.
- A viewer may send `0x01 0x10 0x12`. Kinds inside JSON that only the host may send (`roster`, `crowd`, `mobs`, session
  `rep` / `host_left_world`) are refused by the receiving Lua (`pz2coop.bridge.lua`).
- A guest joins as `viewer`, unless it is a Steam friend of the host (`HasFriend`) or the host made it `builder` before
  (kept in `coop_prefs.txt`; `set_role viewer` forgets it). A Steam friend made `viewer` is a `builder` again on rejoining.
- Host commands by Steam ID (a slot may change owner meanwhile): `set_role`, `kick`, `ban`, `unban` (section 5). A kicked
  or banned guest's connection is closed with reason 1001 / 1002, which its game shows. A banned Steam ID is refused before
  it is accepted; Steam has no way to remove someone from the lobby itself, so a modified client could keep a lobby slot.
- A guest more than 64 MB behind on edits is disconnected; a park save does not count.
- The game's Lua keeps remote players by slot `0..15` (presence, emotes / props / seats / gates, vehicle seats). Default
  builds support 16 players (`PZ2COOP_LOBBY_PLAYERS=16`) with up to 3 remote builders (`PZ2COOP_MAX_BUILDERS=3`, 4 builders
  total including host, plus up to 12 guests/viewers). `status` emits both `max_players` and `max_builders`.

## 4. Core Payload Schemas

### `CURSOR_TRANSFORM_20HZ` (Channel 1 — 36 Bytes) `[IMPLEMENTED]` presence
Sent by `src/ovl_mod/pz2coop.presence.lua` every 0.05 s (20 Hz) while a role is set and a peer (or solo mirror) exists.
Lua JSON keys `cx,cy,cz,px,py,pz,yaw,m,pitch` (metres / radians; `pitch` optional on send, defaults to `0`). The DLL keeps only the newest per 50 ms tick.
A 32-byte payload from an older DLL fails the size check and is dropped (no other packet is affected).

```cpp
struct CursorTransformPayload {
    float cam_pos[3];      // X, Y, Z camera (eye) world position
    float cursor_pos[3];   // ground point: feet while walking, orbit centre while flying
    float cursor_yaw;      // camera yaw in radians (vCameraYPR:X())
    float mode;            // 0 = flying build camera, 1 = walking first person, 2 = walking third person
    float cursor_pitch;    // camera pitch in radians (vCameraYPR:Y(); negative = up, positive = down)
};

```

### `PRESENCE_AVATAR` `0x12` (Channel 0 — JSON) `[IMPLEMENTED]` (verified in retail game)
Sent once per connection (and in loopback mirror mode) by `src/ovl_mod/pz2coop.presence.lua`. Carries the player's
sanitized `tAvatar` (`version`, `group`, `actor`, `voice`, `variant`, `skin`, `parts`, `items.Hats`). The receiver
validates every field as a trust boundary (no paths or dots, bounded sizes, JSON `"1".."4"` colour keys normalized
to integer keys) and renders the friend with the vehicle-driver recipe (`StartScreenAvatar:Create(..., "friend", "Static")`)
while walking. Also multiplexes reliable player activity events (`k = "action"`) and 4-seat Research Vehicle state
events (`k = "vehicle"`, `op = "seat" | "seats" | "lights" | "recall" | "respawn"`; `seats` is sent by a guest whose park just started: it sits
nowhere, and every rider answers with its own seat), plus session control (`k = "session"`,
handled by `managers.pz2coopmanager.lua` / `pz2coop.bridge.lua`):
- `op = "speed"`, `speed` 0..3 (guest -> host): the guest paused / changed speed itself; the host applies it through
  `MainHUD:ChangeSimulationSpeedSettings` and its next `0x11` ledger carries it to both.
- `op = "rep"` (host -> guest, every 5th ledger): the host's `ParkRatingManager` reputation table (`nReputation`,
  `nHusbandryRating`, `nSustainabilityRating`, `nEducationRating`, `nSceneryRating`, `nSceneryTotalScore`,
  `nSceneryTotalScoreCap`, `nExperienceRating`, `nWelfareRating`, `nFlourishingBonus`, `nSpeciesDiversity`,
  `nGuestHappiness`, `est`); finite and bounded values only.
- `op = "repair"`, `w` (guest -> host, also from a viewer): this guest could not apply an edit, or could not send one; the
  host marks the player for Resync. Nothing in it is used but the sender.
- `op = "unsent"`, `w` (guest -> host, also from a viewer): an own edit of this guest could not be sent; the host lacks it.
- `op = "base"`, `slot`, `b` (host -> guests, after a save): the edits that save holds; only that player applies it.
- `op = "drift"`, `cx`, `cz` (cell), `w` (`object` | `path` | `fence`), `first` (guest -> host): a compared cell differs.
- `op = "viewer_edit"` (guest -> host): a viewer built something in its own zoo.
- `op = "host_missing"`, `slot`, `w` (host -> guests): the host could not apply an edit of player `slot`; only that player is told.
  `w` is shown only if it is at most 40 letters, digits, spaces or parentheses.
- `0x20 k = "bp"` also carries `ex`, `ez` (cm): the box in which the blueprint's pieces are expected.
- `op = "host_left_world"` (host -> guest): the host went back to the main menu (room stays open; loading a zoo sends
  a new baseline); the guest returns to the main menu.

### `VEHICLE_POSE_20HZ` `0x13` (Channel 1 — Unreliable JSON) `[IMPLEMENTED]` (offline-tested)
Sent by `src/ovl_mod/pz2coop.vehicles.lua` at 20 Hz while the local player occupies Seat 1 (Driver) of the Research
Vehicle: `{k = "vpose", x, y, z, yaw, pitch, roll, spd, steer}`. Non-driving peers validate finite bounds, ignore if
they are currently driving, and smoothly interpolate the vehicle's world transform while locking seated passenger avatars
to their calibrated seat anchors.
Also carries live partner build-intent from `pz2coop.presence.lua` while in build mode (`{k = "bintent", bt = "build"|"bp"|"path"|"fence"|"terrain"|"demolish", bx, by, bz}` or `{k = "bintent"}` to clear); viewers are blocked by `version.dll`.

### Staff & animal mirror `0x30 k="roster"` / `0x31 k="mobs"` (host -> guest) `[IMPLEMENTED]` (solo-verified)
`src/ovl_mod/pz2coop.mobsync.lua`. A host ignores both.
- Roster (Channel 0, about every 5 s): `{k = "roster", n = serial, p = part, c = parts, a = rows}`, at most 60 rows per part;
  row = `[handle, kind (1 animal, 2 staff), key (animal GUID / staff name), species or staff type, animal SyncUUID, x, y, z (cm),
  gender, age (0 juvenile), hx, hy, hz (habitat anchor, cm)]`. `handle` is an opaque label; the guest binds it by key, else to the
  nearest unmatched animal / staff member of that species / type (rule 3). Only a complete roster without bad rows may create
  missing ones (after 8 s) or remove extra ones (after 20 s and 4 rosters).
- Poses (Channel 1, every 0.1 s, at most 24 rows, distance-tiered around guest cameras): `{k = "mobs", a = rows}`; animal row =
  `[handle, x, y, z (cm), forward xyz, up xyz (x1000), 0]`, compact staff row = `[handle, x, y, z (cm), yaw (mrad), inside a staff
  building (0/1)]` (guest accepts both 6- and 11-element rows); unchanged rows are re-sent every 2 s. Not echo-guarded on the host.
- A staff fire (`0x30 k = "staff", op = "fire"`) carries `h` = that handle.
- Park visitors (`pz2coop.visitorsync.lua`, solo-verified; host -> guest, a host ignores both):
  - Roster (Channel 0, about every 5 s): `{k = "crowd", n = serial, p = part, c = parts (max 8), t = visitors in the park, x, z, r =
    area the list is complete for (m), a = rows}`, at most 50 rows per part and 200 visitors; row = `[handle, age (0 child, 1 teen,
    2 adult), gender (0 male, 1 female), name key, x, y, z (cm), yaw (mrad)]`. Bound by key, else by age and gender (rule 3).
  - Poses: field `v` of the `k = "mobs"` packet, at most 40 rows `[handle, x, y, z (cm), yaw (mrad)]`; moved ones only, every one again
    after 2 s.

### `ACTION_DELETE_SPATIAL` (Channel 0 — JSON, protocol v2)
Protocol v1 packed this as a fixed 24-byte struct (asset hash, x/y/z cm, radius mm), which silently dropped
every other field. Since v2 (`kProtocolVersion = 0x02`, 2026-11-12) it is a JSON packet like
`ACTION_PLACE_OBJECT`, so all fields survive the wire:
`{h, x, y, z (cm), r (mm), k = "p" for a loose part, n = part resource name, p = 1 if the object belongs to the
receiver (it was the sender's copy of the receiver's build)}`.
Building-group deletes put the sender's **group part ID** in `h` as a lookup hint: both peers loaded the same
save, so loaded IDs usually match. The receiver only deletes that group if its position lies within `r` of the
sent position (or of the shared position it recorded when it placed the copy); position stays authoritative
(CLAUDE.md rule 3).
Loose-part & group-move extensions (`0x20`/`0x21`, `pz2coop.buildsync.lua`):
- `k = "p"`: single loose part with optional `sc` (scale x1000), `ts`/`tn` (provided custom texture), `st`/`sf` (sign text/font), and `fc` (flat flexicolour array `[tag, r, g, b, ...]`, 0..1000).
- `k = "pb"`: batched loose parts (`parts = [...]`, up to 16 per packet, bounding box `x, y, z, ex, ez`) applied in one editor `RequestUndoOperation` with 1-by-1 fallback on refusal.
- `k = "gmove"` (`0x20` only): transform-only translation move for an existing building group (`{h, x, y, z, nx, ny, nz, ex, ez, r, mv}`), avoiding blueprint delete+re-upload when part count and orientation are unchanged.

### `ACTION_PATH_STAMP` 0x22 — area replace for paths and fences `[IMPLEMENTED]`, fences 2-PC untested (Channel 0 — JSON + optional blueprint)
`{k = "path" | "fence", x0,y0,z0,x1,y1,z1 = changed area (cm)}` plus
- path: `n` = path volume chunks now in the area (every chunk touching the change, plus every chunk lying
  inside the grown area: the receiver replaces all of its own chunks inside the area) (0 = area emptied), `cx,cy,cz` = centre of their AABB (cm),
  `by0` = bottom of their pieces (cm), `wp = 1` = place the blueprint where it was saved (it keeps the sender's
  world position; receivers without `wp` re-target it to `cx,cy,cz`), attachment = blueprint holding those chunks;
- fence: `posts`, `panels` = every connected fence touching the area as `GetAllData()` tables
  `{f = plain fields, v = {name = [x,y,z] metres}, r = {name = post index}}`, local IDs stripped.
The receiver removes its own paths / fences in the area and places / rebuilds the sent content
(`src/ovl_mod/pz2coop.regionsync.lua`). `ox` (cm) appears only on solo-test loopback copies.

### `SAVE_CHUNK_DATA` / `SAVE_LOAD_COMMIT` (Channel 0, host only)
`SAVE_CHUNK_DATA` payload: `uint32 chunk_index, uint32 chunk_count, bytes[≤256 KiB]`, sent in order.
Sent only to the guests that joined or are resynced: Lua's bridge line is `2 <file> {"to":m}` (bit n = slot n, 1-9; the
DLL drops a line with any other `to`). Guests that ask while a save is being written share the next one.

### Join fence: `SAVE_BEGIN` (host only) / `SAVE_LOADING` (guest, not relayed) (Channel 0)
1. Host Lua sends the command `save_begin` (`to`, `n`). On the Steam thread the DLL sends `SAVE_BEGIN` `{}` to those guests and
   puts the event `save_fence` (`n`) into its own game's queue. Both split the guests' edits at the same place.
2. Host Lua applies edits from before the fence and holds later ones. It saves once nothing waits to be applied or sent
   (at most 120 s), holds its own edits from there, sends the save, then goes on with everything held.
3. A recipient holds zoo edits from `SAVE_BEGIN` on. When the save is complete it drops the host's own (they are in the
   save) and anything held for an earlier save, waits up to 3 s until its own last edits are sent, sends `SAVE_LOADING`,
   loads, then replays what it held.
4. From `SAVE_BEGIN` to `SAVE_LOADING` the host's DLL also sends a recipient its own edits back (own slot as sender),
   because the zoo it made them in is replaced.
5. A save that was given up: the command `save_fail` (`to`) sends `SAVE_BEGIN` `{"op":"fail"}`. A guest in the host's zoo keeps
   it and drops its own edits that came back; a joiner leaves with `zoo_transfer_failed`.
A save packet reaches only guests with a `SAVE_BEGIN` of their own, so a new owner of a slot never gets part of a save.
`SAVE_LOAD_COMMIT` payload: `{}` (JSON). The client writes the reassembled file as `PZ2Coop/rx_save.bin`
and only accepts it if every chunk arrived in sequence. Reliable sends that hit Steam's send-buffer
limit (`k_EResultLimitExceeded`) wait in an ordered backlog instead of being dropped.

### Edit counts (`0x20`-`0x23`) `[IMPLEMENTED]`, 2-PC untested
- `q`: the sender's n-th edit of the session. `b`: array, index = slot + 1, the newest `q` of each player that the sender's zoo held when
  the edit was made. Both are integers; anything else is ignored. A count starts again when a slot gets a new owner.
- `mv` on a `0x21` and a `0x20`: the two halves of one move. `0x22 k="ground"` (host only): `x0..z1` and `tg`, heights of open ground.
- `rp = 1` on a `0x22 k="path"` / `k="fence"` (host only): a conflict repair (the host's state of an area), not a player's edit;
  the host's conflict check does not log it, so guest edits made before it arrived are no new conflict (G1 repair storm).
  Receivers apply it like any area replace.
- `0x30 k="digest"` (host only): `x`, `z`, `y`, `b`, `o` = {name, x, y, z, ...}, `f` = fence posts {x, y, z, ...}, `p` = 256 path samples.
- `0x30 k="crowd"` field `m`: further areas {x, z, r} when several players are in the zoo.

### Variable-size action packets (`0x20`, `0x22`, `0x23`, `0x30`, `0x31`)
Payload: UTF-8 JSON object, optionally followed by `0x00` and a binary attachment (e.g. a blueprint
file for `ACTION_PLACE_OBJECT`, whose JSON is `{"x":cm,"y":cm,"z":cm}` = AABB centre of the group).

`ACTION_PLACE_OBJECT` loose part (`k = "p"`, no attachment) `[IMPLEMENTED]`:
`{k = "p", n = resource name, x, y, z (cm), yaw, pitch, roll (mrad), sc = scale x1000 (omitted at 1.0),
ts + tn = custom texture source + name, st = sign text, sf = sign font}`. Re-scaling, re-texturing or re-texting a
placed part re-sends it (delete + place). Only the game's own images are applied (`tn` must be
`[CustomTexture:TEX=|<file>|:DIR=|/run/ProvidedCustomTextures/<set>/|]`); a texture from the player's own image
folder is skipped by the receiver (rule 8).

`ACTION_PATH_STAMP` plumbing (`k = "plumb"`, no attachment) `[IMPLEMENTED]` (solo-verified): water treatment
junctions and pipes, `{op = "junction" | "unjunction", px, py, pz (cm)}` or `{op = "pipe" | "unpipe", ax, ay, az,
bx, by, bz (cm)}`. Each pipe end is the plumbing node at that position (within 0.5 m); a pipe whose end (a pump
or filter still being placed) does not exist yet is retried for 30 s, in order.

`ACTION_PLACE_OBJECT` premade blueprint (`k = "bp"`, no attachment) `[IMPLEMENTED]` (offline-tested):
`{k = "bp", id = game database blueprintID, x, y, z (cm), yaw, pitch, roll (rad)}` = the transform the
blueprint tool committed. The receiver resolves `id` through its own `Blueprints` database
(`BlueprintPlacementMode._GetBlueprintFileFromDatabase`) and places that file, so the copy keeps habitat, roof
net, decoration, water and the premade's terrain edits. For a few seconds around the commit, its pieces are not
also sent as groups, fence/path regions or lakes (`BuildSync.IsPremadeQuiet`). An unknown `id` (partner lacks
the DLC) places nothing.

### `LEDGER_SYNC_1HZ` (Channel 1 — 20 Bytes) `[IMPLEMENTED]` cash + game speed + time of day; CC `[PLANNED]`

```cpp
struct LedgerSyncPayload {
    int64_t  cash_cents;           // Authoritative Host cash
    int32_t  conservation_credits; // Authoritative Host CC
    uint32_t game_speed_state;     // 0 = Paused, 1 = 1x, 2 = 2x, 3 = 5x
    float    time_of_day;          // Normalized [0.0, 24.0]
};

```

## 5. Session control (Lua ⇄ version.dll, local only — never sent over the network)
JSON lines on the memory bridge (`src/proxy_dll/file_bridge.hpp`). Sent by `src/ovl_mod/pz2coop.ui.lua`
for the Esc-menu Co-op screen. There are no hotkeys any more.

| Command `{"cmd":...}` | Fields | Result |
| :--- | :--- | :--- |
| `host` | – | Creates a 2-player lobby (type from `privacy`, default Friends only) → `room_code` event |
| `join` | `code` (`PZ-xxxxxx`) **or** `lobby` (decimal lobby SteamID from the friends list) | → `lobby_joined`, later `peer_connected` |
| `leave` | – | → `left` |
| `privacy` | `type`: `friends` \| `public` | Sets the type for the next lobby, and live via `SetLobbyType` while hosting → `status` |
| `invite` | `id` (decimal friend SteamID) | `InviteUserToLobby` → `invited` or `error invite_failed` |
| `set_role` | `id` (decimal SteamID), `role`: `builder` \| `viewer` | Host only; `builder` is remembered for later sessions → `players` (and `prefs` if the saved list changed), or `error invalid_player` |
| `kick` / `ban` | `id` | Host only: closes that guest's connection; `ban` also adds it to the ban list → `peer_disconnected`, `prefs` |
| `save_begin` / `save_fail` | `to` (mask, bit n = slot n), `n` | Host only, see Join fence → `save_fence` |
| `unban` | `id` | → `prefs` |
| `prefs` | `streamer?`, `hud_code?` (`"1"` / `"0"`) | Streamer mode; saved with the ban list in `<game>\PZ2Coop\coop_prefs.txt` → `prefs`. Without fields: only asks |
| `status` | – | → `status` |
| `friends` | `reset?` (`"1"`: resend all pictures, used once per Lua state) | → `friends`, then up to 8 `avatar` events for ids not sent yet |
| `clipboard` | `text` (room-code characters only, ≤16) | Copies to the Windows clipboard (handled in `ipc_bridge.cpp`) |

| Event `{"event":...}` | Fields |
| :--- | :--- |
| `status` | `steam_ready`, `role` (`none`/`host`/`client`), `connected`, `pending`, `privacy`, `room_code?`, `self_name?`, `self_id?`, `partner_name?`, `partner_id?`, `ping?` (ms), `max_players` |
| `prefs` | `streamer`, `hud_code`, `bans`: up to 200 `{id, name}` |
| `players` | Host only: same fields as `PLAYER_LIST` |
| `friends` | `available` (ISteamFriends resolved), `list`: up to 40 online friends, each `{id, name, playing, lobby}`. `lobby` is non-empty when the friend is in a lobby of this game (= hosting/in a co-op room); those come first, then PZ2 players |
| `room_code`, `lobby_joined`, `peer_connected`, `peer_disconnected`, `left` | `peer_connected` / `peer_disconnected` name the player: `slot`, `id`, `name` (a guest only ever gets them for the host, slot 0). `peer_disconnected` also has `connected`: whether anybody is still connected; while true, Lua clears only that slot. It has `reason` (`kicked` / `banned`) when the host removed the player; a removed guest then gets that as its `error`. A guest whose connection closes also gets `left` + `error` (`connect_failed` before it was connected, `connection_lost` after): it has no reconnect |
| `save_fence` | Host only: answer to `save_begin`, same `n` (see Join fence) |
| `save_progress` | Guest only, one per received park-save chunk: `got`, `total` (chunks), `bytes` so far. Written by `file_bridge.cpp`; shown as "Step 3 of 3" on the Co-op screen |
| `avatar` | `id`, `size` (32), `rgb`: base64 of size×size×3 bytes (Steam small avatar, alpha dropped). Lua stores it in data-store key `ui.pz2coopAv_<id>` as `"<size>:<rgb>"`; JS paints it on a canvas |
| `invited` | `id` |
| `error` | `code`: `steam_not_ready`, `already_in_session`, `invalid_room_code`, `create_lobby_failed`, `join_lobby_failed`, `listen_socket_failed`, `connect_failed`, `connection_lost`, `zoo_transfer_failed` (load commit without all chunks), `invite_failed`, `invalid_privacy`, `invalid_player`, `ban_list_full`, `prefs_not_saved`, `kicked`, `banned`, `unknown_cmd` |

Persona names are user-controlled and pass through `jsonQuote` (escaped, ~64-byte cap); the UI shows them
as plain text, never inside a localisation tag.
