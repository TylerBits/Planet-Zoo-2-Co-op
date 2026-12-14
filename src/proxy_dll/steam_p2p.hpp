#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>

namespace pz2 {

// ---------------------------------------------------------------------------------------------
// Wire protocol (docs/NETWORK_PROTOCOL.md)
// ---------------------------------------------------------------------------------------------
#pragma pack(push, 1)
enum class PacketType : std::uint8_t {
    HANDSHAKE_HELLO = 0x01,
    SAVE_CHUNK_DATA = 0x02,
    SAVE_LOAD_COMMIT = 0x03,
    SAVE_BEGIN = 0x05,   // host -> guest: a park save for you follows ({}), or was given up ({"op":"fail"})
    SAVE_LOADING = 0x06, // guest -> host: edits sent from here on are made in the new zoo; not relayed
    PLAYER_LIST = 0x04, // host -> guest JSON: {"self":slot,"list":[{slot,id,name,role}]}
    CURSOR_TRANSFORM_20HZ = 0x10,
    LEDGER_SYNC_1HZ = 0x11,
    PRESENCE_AVATAR = 0x12, // JSON avatar look, actions (k="action"), & reliable vehicle events (k="vehicle")
    VEHICLE_POSE_20HZ = 0x13, // Unreliable 20 Hz JSON vehicle transform, speed, & steering from active driver
    ACTION_PLACE_OBJECT = 0x20,
    ACTION_DELETE_SPATIAL = 0x21,
    ACTION_PATH_STAMP = 0x22,
    ACTION_TERRAIN_STROKE = 0x23,
    ACTION_ANIMAL_EVENT = 0x30,
    ANIMAL_WAYPOINT_10HZ = 0x31,
};

struct PacketHeader {
    std::uint32_t magic;        // kPacketMagic
    std::uint8_t version;       // kProtocolVersion
    PacketType type;
    std::uint16_t flags;        // bit 0: LZ4 compressed
    std::uint32_t sequence;     // unreliable packets: monotonic per connection
    std::uint32_t payload_size; // bytes following the header
    std::uint32_t op;           // edits: place in the host's order (0 = none / not from the host yet)
    std::uint8_t sender;        // player slot, stamped by the host (0 = host); a guest's own value is ignored
    std::uint8_t reserved[3];
};

struct CursorTransformPayload {
    float cam_pos[3];
    float cursor_pos[3];
    float cursor_yaw;
    float mode; // 0 = flying build camera, 1 = walking first person, 2 = walking third person
    float cursor_pitch; // camera pitch in radians (vCameraYPR:Y(); negative = up, positive = down)
};

struct LedgerSyncPayload {
    std::int64_t cash_cents;
    std::int32_t conservation_credits;
    std::uint32_t game_speed_state;
    float time_of_day;
};
#pragma pack(pop)

static_assert(sizeof(PacketHeader) == 24);
static_assert(sizeof(CursorTransformPayload) == 36);
static_assert(sizeof(LedgerSyncPayload) == 20);

inline constexpr std::uint32_t kPacketMagic = 0x505A3243; // 'PZ2C'
// v2: ACTION_DELETE_SPATIAL carries JSON (part name, peer-owned flag) instead of a fixed struct.
// v4: join fence (SAVE_BEGIN, SAVE_LOADING).
// v3: sender slot + edit order in the header, player list; the host relays and checks what guests send.
inline constexpr std::uint8_t kProtocolVersion = 0x04;
inline constexpr std::uint16_t kFlagLz4 = 0x0001;
inline constexpr std::uint32_t kMaxPacketSize = 512 * 1024; // Steam's max reliable message size
inline constexpr std::uint32_t kMaxPayloadSize = kMaxPacketSize - sizeof(PacketHeader);

constexpr bool isKnownPacketType(std::uint8_t t) {
    switch (static_cast<PacketType>(t)) {
    case PacketType::HANDSHAKE_HELLO:
    case PacketType::SAVE_CHUNK_DATA:
    case PacketType::SAVE_LOAD_COMMIT:
    case PacketType::PLAYER_LIST:
    case PacketType::SAVE_BEGIN:
    case PacketType::SAVE_LOADING:
    case PacketType::CURSOR_TRANSFORM_20HZ:
    case PacketType::LEDGER_SYNC_1HZ:
    case PacketType::PRESENCE_AVATAR:
    case PacketType::VEHICLE_POSE_20HZ:
    case PacketType::ACTION_PLACE_OBJECT:
    case PacketType::ACTION_DELETE_SPATIAL:
    case PacketType::ACTION_PATH_STAMP:
    case PacketType::ACTION_TERRAIN_STROKE:
    case PacketType::ACTION_ANIMAL_EVENT:
    case PacketType::ANIMAL_WAYPOINT_10HZ:
        return true;
    }
    return false;
}

// Channel 1 (unreliable, coalesced to 20 Hz). Everything else is Channel 0 (reliable).
constexpr bool isUnreliable(PacketType t) {
    return t == PacketType::CURSOR_TRANSFORM_20HZ || t == PacketType::LEDGER_SYNC_1HZ ||
           t == PacketType::VEHICLE_POSE_20HZ || t == PacketType::ANIMAL_WAYPOINT_10HZ;
}

// Only the host may originate these (host-authoritative save, ledger, player list, animal / staff / visitor poses).
constexpr bool isHostOnly(PacketType t) {
    return t == PacketType::SAVE_CHUNK_DATA || t == PacketType::SAVE_LOAD_COMMIT || t == PacketType::PLAYER_LIST ||
           t == PacketType::SAVE_BEGIN ||
           t == PacketType::LEDGER_SYNC_1HZ || t == PacketType::ANIMAL_WAYPOINT_10HZ;
}

// Player actions: dropped on the way out while g_IsApplyingRemoteAction is set.
// Host-only unreliable pose streams (0x31) never echo back from a guest, so keep streaming while applying guest edits.
constexpr bool isEchoGuarded(PacketType t) {
    return static_cast<std::uint8_t>(t) >= 0x20 && !(isHostOnly(t) && isUnreliable(t));
}

// 0 = variable-size payload.
constexpr std::uint32_t fixedPayloadSize(PacketType t) {
    switch (t) {
    case PacketType::CURSOR_TRANSFORM_20HZ: return sizeof(CursorTransformPayload);
    case PacketType::LEDGER_SYNC_1HZ: return sizeof(LedgerSyncPayload);
    default: return 0;
    }
}

// ---------------------------------------------------------------------------------------------
// Room codes: lobby CSteamID = 0x01860000'xxxxxxxx; the low 32 bits become 6 Base62 chars.
// ---------------------------------------------------------------------------------------------
inline constexpr std::uint64_t kLobbyIdPrefix = 0x0186000000000000ULL;

// Returns "" if the lobby id doesn't carry the expected prefix.
std::string encodeRoomCode(std::uint64_t lobbyId);
// Accepts "abc123" or "PZ-abc123". Case-sensitive (Base62).
std::optional<std::uint64_t> decodeRoomCode(std::string_view code);
// Extracts the Steam lobby ID from a "+connect_lobby <id>" command line or Rich Presence connect string.
std::optional<std::uint64_t> parseConnectLobby(std::string_view text);

// Minimal extractor for "key":"value" string fields in the small control JSON the UI sends.
// ponytail: no escape handling or nesting; swap in a real JSON parser if commands grow complex.
std::string jsonGetString(std::string_view json, std::string_view key);

// JSON string literal (with quotes) for untrusted text such as Steam persona names: escapes '"' and
// '\', blanks control bytes, caps at ~64 bytes, cutting only between UTF-8 characters.
std::string jsonQuote(const char* text);

// Standard base64 (RFC 4648, with '=' padding).
std::string base64Encode(const std::uint8_t* data, std::size_t size);

// SteamNetworkingPOPID (a relay data centre) as text, e.g. "syd"; "-" = none (a direct connection).
std::string popName(std::uint32_t pop);

void debugLog(const char* message);

// Tracks Steam friend lobby liveness via RequestLobbyData / LobbyDataUpdate_t (NET-07).
// Pure logic (no Steam API calls) so selftest verifies stale-lobby pruning deterministically.
class LobbyLivenessTracker {
public:
    enum class State { Pending, Alive, Dead };

    static constexpr std::int64_t kAliveRefreshMs = 4000;
    static constexpr std::int64_t kDeadRetryMs = 15000;
    static constexpr std::int64_t kPendingRetryMs = 2500;
    static constexpr std::int64_t kPendingTimeoutMs = 6000;
    static constexpr std::int64_t kEvictAfterMs = 120000;

    static constexpr bool isValidLobbyId(std::uint64_t lobby) {
        return lobby != 0 && (lobby & 0xFFFFFFFF00000000ULL) == kLobbyIdPrefix;
    }

    bool shouldProbe(std::uint64_t lobby, std::int64_t nowMs) const {
        if (!isValidLobbyId(lobby)) {
            return false;
        }
        const auto it = entries_.find(lobby);
        if (it == entries_.end()) {
            return true;
        }
        const Entry& e = it->second;
        if (e.state == State::Alive) {
            return nowMs - e.lastProbeMs >= kAliveRefreshMs;
        }
        if (e.state == State::Dead) {
            return nowMs - e.lastProbeMs >= kDeadRetryMs;
        }
        return nowMs - e.lastProbeMs >= kPendingRetryMs;
    }

    void noteProbeSent(std::uint64_t lobby, std::int64_t nowMs) {
        if (!isValidLobbyId(lobby)) {
            return;
        }
        auto [it, inserted] = entries_.emplace(lobby, Entry{State::Pending, nowMs, nowMs, nowMs});
        if (!inserted) {
            it->second.lastProbeMs = nowMs;
            it->second.lastTouchMs = nowMs;
            if (it->second.state == State::Dead) {
                // Keep Dead until a positive LobbyDataUpdate proves the lobby came back; only refresh lastProbeMs.
                return;
            }
        }
    }

    // Returns true if the lobby's visible-in-Join-Friends state changed.
    bool noteDataUpdate(std::uint64_t lobby, bool success, bool closedFlag, bool hasCode, std::int64_t nowMs) {
        if (!isValidLobbyId(lobby)) {
            return false;
        }
        const bool wasVisible = isVisible(lobby, nowMs);
        const bool live = success && !closedFlag && hasCode;
        auto& e = entries_[lobby];
        e.state = live ? State::Alive : State::Dead;
        e.firstPendingMs = nowMs;
        e.lastProbeMs = nowMs;
        e.lastTouchMs = nowMs;
        return wasVisible != live;
    }

    // Marks a lobby immediately dead (e.g. JoinLobby failed or lobby was abandoned/empty).
    bool markDead(std::uint64_t lobby, std::int64_t nowMs) {
        if (!isValidLobbyId(lobby)) {
            return false;
        }
        const bool wasVisible = isVisible(lobby, nowMs);
        auto& e = entries_[lobby];
        e.state = State::Dead;
        e.lastProbeMs = nowMs;
        e.lastTouchMs = nowMs;
        return wasVisible;
    }

    bool isVisible(std::uint64_t lobby, std::int64_t nowMs) const {
        if (!isValidLobbyId(lobby)) {
            return false;
        }
        const auto it = entries_.find(lobby);
        if (it == entries_.end()) {
            return true; // brand-new lobby before first probe reply
        }
        const Entry& e = it->second;
        if (e.state == State::Alive) {
            return true;
        }
        if (e.state == State::Dead) {
            return false;
        }
        return (nowMs - e.firstPendingMs) < kPendingTimeoutMs;
    }

    void pruneOld(std::int64_t nowMs) {
        for (auto it = entries_.begin(); it != entries_.end();) {
            if (nowMs - it->second.lastTouchMs > kEvictAfterMs) {
                it = entries_.erase(it);
            } else {
                ++it;
            }
        }
    }

    std::size_t size() const { return entries_.size(); }

private:
    struct Entry {
        State state = State::Pending;
        std::int64_t firstPendingMs = 0;
        std::int64_t lastProbeMs = 0;
        std::int64_t lastTouchMs = 0;
    };
    std::unordered_map<std::uint64_t, Entry> entries_;
};

// Starts the Steam networking thread (polls steam_api64.dll until SteamAPI is initialised).
void startSteamP2P();

// Lua sent "quitting" or DLL_PROCESS_DETACH fired: no more Steam calls off the main thread, no more scans.
bool gameQuitting();
// True once PlanetZoo2.exe has called SteamAPI_RunCallbacks at least once on its main thread (past SteamAPI_Init).
bool steamMainLoopStarted();
// Pure atomic signal called from DLL_PROCESS_DETACH.
void markProcessDetaching();

} // namespace pz2
