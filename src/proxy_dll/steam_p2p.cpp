#include "steam_p2p.hpp"
#include "mem_bridge.hpp"

#include "coop_prefs.hpp"
#include "crash_handler.hpp"
#include "diag.hpp"
#include "file_bridge.hpp"
#include "peer_hub.hpp"
#include "send_rate.hpp"
#include "spsc_queue.hpp"
#include "vehicle_patch.hpp"

#include <windows.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <charconv>
#include <chrono>
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <deque>
#include <fstream>
#include <iterator>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <type_traits>
#include <unordered_set>
#include <vector>

namespace pz2 {

namespace {
constexpr char kBase62[] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
constexpr std::size_t kRoomCodeLength = 6;
} // namespace

std::string encodeRoomCode(std::uint64_t lobbyId) {
    if ((lobbyId & 0xFFFFFFFF00000000ULL) != kLobbyIdPrefix) {
        return {};
    }
    auto value = static_cast<std::uint32_t>(lobbyId);
    std::string code(kRoomCodeLength, '0');
    for (std::size_t i = kRoomCodeLength; i-- > 0;) {
        code[i] = kBase62[value % 62];
        value /= 62;
    }
    return code;
}

std::optional<std::uint64_t> decodeRoomCode(std::string_view code) {
    if (code.size() == kRoomCodeLength + 3 && (code[0] == 'P' || code[0] == 'p') && (code[1] == 'Z' || code[1] == 'z') &&
        code[2] == '-') {
        code.remove_prefix(3);
    }
    if (code.size() != kRoomCodeLength) {
        return std::nullopt;
    }
    const std::string_view alphabet(kBase62, 62);
    std::uint64_t value = 0;
    for (const char c : code) {
        const std::size_t digit = alphabet.find(c);
        if (digit == std::string_view::npos) {
            return std::nullopt;
        }
        value = value * 62 + digit;
    }
    if (value > 0xFFFFFFFFULL) {
        return std::nullopt;
    }
    return kLobbyIdPrefix | value;
}

std::optional<std::uint64_t> parseConnectLobby(std::string_view text) {
    constexpr std::string_view kKey = "+connect_lobby";
    std::size_t pos = text.find(kKey);
    if (pos == std::string_view::npos) {
        return std::nullopt;
    }
    pos += kKey.size();
    while (pos < text.size() && (text[pos] == ' ' || text[pos] == '\t' || text[pos] == '=' || text[pos] == '"')) {
        ++pos;
    }
    std::size_t end = pos;
    while (end < text.size() && text[end] >= '0' && text[end] <= '9') {
        ++end;
    }
    if (end == pos) {
        return std::nullopt;
    }
    std::uint64_t lobby = 0;
    const auto [ptr, ec] = std::from_chars(text.data() + pos, text.data() + end, lobby);
    if (ec != std::errc{} || ptr != text.data() + end || lobby == 0) {
        return std::nullopt;
    }
    return lobby;
}

std::string jsonGetString(std::string_view json, std::string_view key) {
    const std::string needle = "\"" + std::string(key) + "\"";
    std::size_t p = json.find(needle);
    if (p == std::string_view::npos) {
        return {};
    }
    p += needle.size();
    const auto skipSpace = [&] {
        while (p < json.size() && (json[p] == ' ' || json[p] == '\t' || json[p] == '\r' || json[p] == '\n')) {
            ++p;
        }
    };
    skipSpace();
    if (p >= json.size() || json[p] != ':') {
        return {};
    }
    ++p;
    skipSpace();
    if (p >= json.size() || json[p] != '"') {
        return {};
    }
    ++p;
    const std::size_t end = json.find('"', p);
    if (end == std::string_view::npos) {
        return {};
    }
    return std::string(json.substr(p, end - p));
}

void debugLog(const char* message) {
    OutputDebugStringA("[PZ2Coop] ");
    OutputDebugStringA(message);
    OutputDebugStringA("\n");
}

std::string popName(std::uint32_t pop) {
    std::string out;
    for (const int shift : {16, 8, 0, 24}) { // SDK order: the 4th character sits in the top byte
        const auto c = static_cast<char>((pop >> shift) & 0xFF);
        if (c != 0) {
            out += (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ? c : '?';
        }
    }
    return out.empty() ? "-" : out;
}

// Steam persona names are user-controlled: quotes, backslashes and control bytes are escaped so a name
// can't break (or inject fields into) the JSON event. Capped at ~64 bytes, cut only between UTF-8
// characters (a character that starts before the cap is kept whole).
std::string base64Encode(const std::uint8_t* data, std::size_t size) {
    static constexpr char kTable[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    out.reserve((size + 2) / 3 * 4);
    for (std::size_t i = 0; i < size; i += 3) {
        const std::uint32_t b0 = data[i];
        const std::uint32_t b1 = i + 1 < size ? data[i + 1] : 0;
        const std::uint32_t b2 = i + 2 < size ? data[i + 2] : 0;
        const std::uint32_t v = (b0 << 16) | (b1 << 8) | b2;
        out += kTable[(v >> 18) & 63];
        out += kTable[(v >> 12) & 63];
        out += i + 1 < size ? kTable[(v >> 6) & 63] : '=';
        out += i + 2 < size ? kTable[v & 63] : '=';
    }
    return out;
}

std::string jsonQuote(const char* text) {
    std::string out = "\"";
    std::size_t taken = 0;
    for (const char* p = text ? text : ""; *p != '\0'; ++p, ++taken) {
        const auto c = static_cast<unsigned char>(*p);
        if (taken >= 64 && (c & 0xC0) != 0x80) {
            break;
        }
        if (c == '"' || c == '\\') {
            out += '\\';
            out += static_cast<char>(c);
        } else if (c < 0x20) {
            out += ' ';
        } else {
            out += static_cast<char>(c);
        }
    }
    out += '"';
    return out;
}

namespace {

// ---------------------------------------------------------------------------------------------
// Minimal Steamworks flat-API ABI. Matches the steam_api64.dll shipped with Planet Zoo 2
// (exports SteamAPI_SteamMatchmaking_v009 / SteamNetworkingSockets_SteamAPI_v012 / SteamUtils_v010).
// Windows Steamworks structs use 8-byte packing, which is MSVC's default.
// ---------------------------------------------------------------------------------------------
namespace steam {
using HSteamUser = std::int32_t;
using SteamAPICall_t = std::uint64_t;
using HSteamNetConnection = std::uint32_t;
using HSteamListenSocket = std::uint32_t;

constexpr const char* kMatchmakingVersion = "SteamMatchMaking009";
constexpr const char* kSocketsVersion = "SteamNetworkingSockets012";
constexpr const char* kUtilsVersion = "SteamUtils010";

constexpr const char* kFriendsVersion = "SteamFriends018";
constexpr const char* kUserVersion = "SteamUser023";

constexpr std::int32_t kResultOK = 1;
constexpr std::int32_t kResultLimitExceeded = 25;
constexpr std::int32_t kLobbyTypeFriendsOnly = 1;
constexpr std::int32_t kLobbyTypePublic = 2;
constexpr int kFriendFlagImmediate = 4;
constexpr int kPersonaStateOffline = 0;
constexpr int kCallbackGameLobbyJoinRequested = 333;        // k_iSteamFriendsCallbacks + 33
constexpr int kCallbackGameRichPresenceJoinRequested = 337; // k_iSteamFriendsCallbacks + 37
constexpr int kCallbackLobbyEnter = 504;                    // k_iSteamMatchmakingCallbacks + 4
constexpr int kCallbackLobbyDataUpdate = 505;               // k_iSteamMatchmakingCallbacks + 5
constexpr int kCallbackLobbyCreated = 513;                  // k_iSteamMatchmakingCallbacks + 13
constexpr std::uint32_t kChatRoomEnterSuccess = 1;
constexpr std::int32_t kIdentityTypeSteamID = 16;
constexpr std::int32_t kConfigCallbackConnectionStatusChanged = 201;
constexpr std::int32_t kConfigDataTypePtr = 5;
constexpr int kSendUnreliableNoNagle = 1;
constexpr int kSendReliable = 8;
// ESteamNetworkingConfigValue, bytes per second. Steam wants both at the same value.
constexpr int kConfigSendRateMin = 10;
constexpr int kConfigSendRateMax = 11;
constexpr std::int32_t kStateConnecting = 1;
constexpr std::int32_t kStateConnected = 3;
constexpr std::int32_t kStateClosedByPeer = 4;
constexpr std::int32_t kStateProblemDetectedLocally = 5;
constexpr int kEndReasonAppGeneric = 1000;
constexpr int kEndReasonKicked = 1001; // application range: tells the guest why the host closed it
constexpr int kEndReasonBanned = 1002;
constexpr int kEndReasonHostLeft = 1003;
constexpr int kEndReasonSessionFull = 1004;
constexpr int kEndReasonVersionMismatch = 1005;
constexpr int kEndReasonNotLobbyMember = 1006;
constexpr int kVirtualPort = 0;

#pragma pack(push, 1)
struct SteamNetworkingIPAddr {
    std::uint8_t ipv6[16];
    std::uint16_t port;
};
#pragma pack(pop)

struct SteamNetworkingIdentity {
    std::int32_t type;
    std::int32_t size;
    union {
        std::uint64_t steamID64;
        std::uint8_t reserved[128];
    } u;
};

struct SteamNetConnectionInfo {
    SteamNetworkingIdentity identityRemote;
    std::int64_t userData;
    HSteamListenSocket listenSocket;
    SteamNetworkingIPAddr addrRemote;
    std::uint16_t pad1;
    std::uint32_t popRemote;
    std::uint32_t popRelay;
    std::int32_t state;
    std::int32_t endReason;
    char endDebug[128];
    char connectionDescription[128];
    std::int32_t flags;
    std::uint32_t reserved[63];
};

struct SteamNetConnectionStatusChangedCallback {
    HSteamNetConnection conn;
    SteamNetConnectionInfo info;
    std::int32_t oldState;
};

// Leading fields of SteamNetworkingMessage_t; the rest is never touched (Steam owns the memory).
struct SteamNetworkingMessage {
    void* data;
    std::int32_t size;
};

struct SteamNetworkingConfigValue {
    std::int32_t value;
    std::int32_t dataType;
    union {
        std::int32_t i32;
        std::int64_t i64;
        float f;
        const char* s;
        void* p;
    } v;
};

struct LobbyCreated {
    std::int32_t result;
    std::uint64_t lobby;
};

struct LobbyEnter {
    std::uint64_t lobby;
    std::uint32_t chatPermissions;
    bool locked;
    std::uint32_t enterResponse;
};

struct LobbyDataUpdate {
    std::uint64_t lobby;
    std::uint64_t member;
    std::uint8_t success;
};

static_assert(sizeof(SteamNetworkingIPAddr) == 18);
static_assert(sizeof(SteamNetworkingIdentity) == 136);
static_assert(offsetof(SteamNetConnectionInfo, state) == 176);
static_assert(offsetof(SteamNetConnectionStatusChangedCallback, info) == 8);
static_assert(offsetof(SteamNetConnectionStatusChangedCallback, info) + offsetof(SteamNetConnectionInfo, state) == 184);
static_assert(sizeof(SteamNetworkingConfigValue) == 16);
static_assert(sizeof(LobbyCreated) == 16);
static_assert(sizeof(LobbyEnter) == 24);
static_assert(sizeof(LobbyDataUpdate) == 24);

// ISteamFriends::GetFriendGamePlayed output (8-byte packing).
struct FriendGameInfo {
    std::uint64_t gameId; // CGameID: app id in the low 24 bits
    std::uint32_t gameIp;
    std::uint16_t gamePort;
    std::uint16_t queryPort;
    std::uint64_t lobby; // CSteamID of the lobby the friend is in, 0 if none
};
static_assert(sizeof(FriendGameInfo) == 24);
static_assert(offsetof(FriendGameInfo, lobby) == 16);

#pragma pack(push, 8)
struct GameLobbyJoinRequested {
    std::uint64_t lobby;
    std::uint64_t friendId;
};
struct GameRichPresenceJoinRequested {
    std::uint64_t friendId;
    char connect[256];
};
#pragma pack(pop)
static_assert(sizeof(GameLobbyJoinRequested) == 16);
static_assert(sizeof(GameRichPresenceJoinRequested) == 264);

// Binary-compatible with Steamworks SDK CCallbackBase (x64 MSVC, no virtual destructor).
class CallbackBase {
public:
    virtual void Run(void* pvParam) = 0;
    virtual void Run(void* pvParam, bool bIOFailure, SteamAPICall_t hSteamAPICall) = 0;
    virtual int GetCallbackSizeBytes() = 0;

    std::uint8_t m_nCallbackFlags = 0;
    int m_iCallback = 0;
};

// SteamNetConnectionRealTimeStatus_t; the buffer is oversized so a newer struct layout can never overrun it.
struct RealTimeStatus {
    std::int32_t state;
    std::int32_t ping;
    float qualityLocal; // share of packets that arrived here, 0..1 (-1 = unknown)
    float qualityRemote; // the same as the other side measured it
    float outPackets;
    float outBytes;
    float inPackets;
    float inBytes;
    std::int32_t sendRate;
    std::int32_t pendingUnreliable;
    std::int32_t pendingReliable;
    std::int32_t unackedReliable;
    std::int64_t queueUsec;
    std::uint8_t rest[200];
};
static_assert(offsetof(RealTimeStatus, queueUsec) == 48);
static_assert(sizeof(RealTimeStatus) == 256);

using StatusChangedFn = void (*)(SteamNetConnectionStatusChangedCallback*);

struct Api {
    void* matchmaking = nullptr;
    void* sockets = nullptr;
    void* utils = nullptr;
    void* networkingUtils = nullptr;

    void (*InitRelayNetworkAccess)(void*) = nullptr;
    bool (*SetConnectionConfigValueInt32)(void*, HSteamNetConnection, int, std::int32_t) = nullptr;

    SteamAPICall_t (*CreateLobby)(void*, std::int32_t, int) = nullptr;
    SteamAPICall_t (*JoinLobby)(void*, std::uint64_t) = nullptr;
    void (*LeaveLobby)(void*, std::uint64_t) = nullptr;
    std::uint64_t (*GetLobbyOwner)(void*, std::uint64_t) = nullptr;
    int (*GetNumLobbyMembers)(void*, std::uint64_t) = nullptr;
    std::uint64_t (*GetLobbyMemberByIndex)(void*, std::uint64_t, int) = nullptr;

    bool (*IsAPICallCompleted)(void*, SteamAPICall_t, bool*) = nullptr;
    bool (*GetAPICallResult)(void*, SteamAPICall_t, void*, int, int, bool*) = nullptr;

    HSteamListenSocket (*CreateListenSocketP2P)(void*, int, int, const SteamNetworkingConfigValue*) = nullptr;
    HSteamNetConnection (*ConnectP2P)(void*, const SteamNetworkingIdentity*, int, int,
                                      const SteamNetworkingConfigValue*) = nullptr;
    std::int32_t (*AcceptConnection)(void*, HSteamNetConnection) = nullptr;
    bool (*CloseConnection)(void*, HSteamNetConnection, int, const char*, bool) = nullptr;
    bool (*CloseListenSocket)(void*, HSteamListenSocket) = nullptr;
    std::int32_t (*SendMessageToConnection)(void*, HSteamNetConnection, const void*, std::uint32_t, int,
                                            std::int64_t*) = nullptr;
    int (*ReceiveMessagesOnConnection)(void*, HSteamNetConnection, SteamNetworkingMessage**, int) = nullptr;
    void (*RunCallbacks)(void*) = nullptr;
    void (*ReleaseMessage)(SteamNetworkingMessage*) = nullptr;

    // Optional (co-op screen): missing ones only hide features, hosting/joining works without them.
    void* friends = nullptr;
    const char* (*GetPersonaName)(void*) = nullptr;
    int (*GetFriendCount)(void*, int) = nullptr;
    std::uint64_t (*GetFriendByIndex)(void*, int, int) = nullptr;
    const char* (*GetFriendPersonaName)(void*, std::uint64_t) = nullptr;
    bool (*HasFriend)(void*, std::uint64_t, int) = nullptr;
    int (*GetFriendPersonaState)(void*, std::uint64_t) = nullptr;
    bool (*GetFriendGamePlayed)(void*, std::uint64_t, FriendGameInfo*) = nullptr;
    bool (*InviteUserToLobby)(void*, std::uint64_t, std::uint64_t) = nullptr;
    bool (*InviteUserToGame)(void*, std::uint64_t, const char*) = nullptr;
    bool (*SetRichPresence)(void*, const char*, const char*) = nullptr;
    void (*ClearRichPresence)(void*) = nullptr;
    bool (*SetLobbyType)(void*, std::uint64_t, std::int32_t) = nullptr;
    bool (*SetLobbyJoinable)(void*, std::uint64_t, bool) = nullptr;
    bool (*SetLobbyData)(void*, std::uint64_t, const char*, const char*) = nullptr;
    const char* (*GetLobbyData)(void*, std::uint64_t, const char*) = nullptr;
    bool (*DeleteLobbyData)(void*, std::uint64_t, const char*) = nullptr;
    bool (*RequestLobbyData)(void*, std::uint64_t) = nullptr;
    void (*RegisterCallback)(CallbackBase*, int) = nullptr;
    std::int32_t (*GetConnectionRealTimeStatus)(void*, HSteamNetConnection, RealTimeStatus*, int, void*) = nullptr;
    bool (*GetConnectionInfo)(void*, HSteamNetConnection, SteamNetConnectionInfo*) = nullptr;
    std::uint32_t (*GetAppID)(void*) = nullptr;
    void* user = nullptr;
    std::uint64_t (*GetSteamID)(void*) = nullptr;
    int (*GetSmallFriendAvatar)(void*, std::uint64_t) = nullptr;
    bool (*GetImageSize)(void*, int, std::uint32_t*, std::uint32_t*) = nullptr;
    bool (*GetImageRGBA)(void*, int, std::uint8_t*, int) = nullptr;

    bool hasAvatars() const { return friends && GetSmallFriendAvatar && GetImageSize && GetImageRGBA; }

    bool hasFriends() const {
        return friends && GetFriendCount && GetFriendByIndex && GetFriendPersonaName && GetFriendPersonaState &&
               GetFriendGamePlayed && GetAppID;
    }
};

// Returns false until steam_api64.dll is loaded AND the game has called SteamAPI_Init.
bool resolve(Api& api) {
    const HMODULE module = GetModuleHandleW(L"steam_api64.dll");
    if (module == nullptr) {
        return false;
    }
    const auto load = [module](auto& fn, const char* name) {
        fn = reinterpret_cast<std::remove_reference_t<decltype(fn)>>(GetProcAddress(module, name));
        return fn != nullptr;
    };

    HSteamUser (*getHSteamUser)() = nullptr;
    void* (*findOrCreateUserInterface)(HSteamUser, const char*) = nullptr;
    if (!load(getHSteamUser, "SteamAPI_GetHSteamUser") ||
        !load(findOrCreateUserInterface, "SteamInternal_FindOrCreateUserInterface")) {
        return false;
    }
    const HSteamUser user = getHSteamUser();
    if (user == 0) {
        return false;
    }
    api.matchmaking = findOrCreateUserInterface(user, kMatchmakingVersion);
    void* (*getSocketsAccessor)() = nullptr;
    if (load(getSocketsAccessor, "SteamAPI_SteamNetworkingSockets_SteamAPI_v012")) {
        api.sockets = getSocketsAccessor();
    }
    if (api.sockets == nullptr) {
        api.sockets = findOrCreateUserInterface(user, kSocketsVersion);
    }
    void* (*getNetUtilsAccessor)() = nullptr;
    if (load(getNetUtilsAccessor, "SteamAPI_SteamNetworkingUtils_SteamAPI_v004")) {
        api.networkingUtils = getNetUtilsAccessor();
    }
    load(api.InitRelayNetworkAccess, "SteamAPI_ISteamNetworkingUtils_InitRelayNetworkAccess");
    load(api.SetConnectionConfigValueInt32, "SteamAPI_ISteamNetworkingUtils_SetConnectionConfigValueInt32");
    api.utils = findOrCreateUserInterface(user, kUtilsVersion);
    api.friends = findOrCreateUserInterface(user, kFriendsVersion);
    load(api.GetPersonaName, "SteamAPI_ISteamFriends_GetPersonaName");
    load(api.GetFriendCount, "SteamAPI_ISteamFriends_GetFriendCount");
    load(api.GetFriendByIndex, "SteamAPI_ISteamFriends_GetFriendByIndex");
    load(api.GetFriendPersonaName, "SteamAPI_ISteamFriends_GetFriendPersonaName");
    load(api.HasFriend, "SteamAPI_ISteamFriends_HasFriend");
    load(api.GetFriendPersonaState, "SteamAPI_ISteamFriends_GetFriendPersonaState");
    load(api.GetFriendGamePlayed, "SteamAPI_ISteamFriends_GetFriendGamePlayed");
    load(api.InviteUserToLobby, "SteamAPI_ISteamMatchmaking_InviteUserToLobby");
    load(api.InviteUserToGame, "SteamAPI_ISteamFriends_InviteUserToGame");
    load(api.SetRichPresence, "SteamAPI_ISteamFriends_SetRichPresence");
    load(api.ClearRichPresence, "SteamAPI_ISteamFriends_ClearRichPresence");
    load(api.SetLobbyType, "SteamAPI_ISteamMatchmaking_SetLobbyType");
    load(api.SetLobbyJoinable, "SteamAPI_ISteamMatchmaking_SetLobbyJoinable");
    load(api.SetLobbyData, "SteamAPI_ISteamMatchmaking_SetLobbyData");
    load(api.GetLobbyData, "SteamAPI_ISteamMatchmaking_GetLobbyData");
    load(api.DeleteLobbyData, "SteamAPI_ISteamMatchmaking_DeleteLobbyData");
    load(api.RequestLobbyData, "SteamAPI_ISteamMatchmaking_RequestLobbyData");
    load(api.RegisterCallback, "SteamAPI_RegisterCallback");
    load(api.GetConnectionRealTimeStatus, "SteamAPI_ISteamNetworkingSockets_GetConnectionRealTimeStatus");
    load(api.GetConnectionInfo, "SteamAPI_ISteamNetworkingSockets_GetConnectionInfo");
    load(api.GetAppID, "SteamAPI_ISteamUtils_GetAppID");
    api.user = findOrCreateUserInterface(user, kUserVersion);
    load(api.GetSteamID, "SteamAPI_ISteamUser_GetSteamID");
    load(api.GetSmallFriendAvatar, "SteamAPI_ISteamFriends_GetSmallFriendAvatar");
    load(api.GetImageSize, "SteamAPI_ISteamUtils_GetImageSize");
    load(api.GetImageRGBA, "SteamAPI_ISteamUtils_GetImageRGBA");

    return api.matchmaking && api.sockets && api.utils &&
           load(api.CreateLobby, "SteamAPI_ISteamMatchmaking_CreateLobby") &&
           load(api.JoinLobby, "SteamAPI_ISteamMatchmaking_JoinLobby") &&
           load(api.LeaveLobby, "SteamAPI_ISteamMatchmaking_LeaveLobby") &&
           load(api.GetLobbyOwner, "SteamAPI_ISteamMatchmaking_GetLobbyOwner") &&
           load(api.GetNumLobbyMembers, "SteamAPI_ISteamMatchmaking_GetNumLobbyMembers") &&
           load(api.GetLobbyMemberByIndex, "SteamAPI_ISteamMatchmaking_GetLobbyMemberByIndex") &&
           load(api.IsAPICallCompleted, "SteamAPI_ISteamUtils_IsAPICallCompleted") &&
           load(api.GetAPICallResult, "SteamAPI_ISteamUtils_GetAPICallResult") &&
           load(api.CreateListenSocketP2P, "SteamAPI_ISteamNetworkingSockets_CreateListenSocketP2P") &&
           load(api.ConnectP2P, "SteamAPI_ISteamNetworkingSockets_ConnectP2P") &&
           load(api.AcceptConnection, "SteamAPI_ISteamNetworkingSockets_AcceptConnection") &&
           load(api.CloseConnection, "SteamAPI_ISteamNetworkingSockets_CloseConnection") &&
           load(api.CloseListenSocket, "SteamAPI_ISteamNetworkingSockets_CloseListenSocket") &&
           load(api.SendMessageToConnection, "SteamAPI_ISteamNetworkingSockets_SendMessageToConnection") &&
           load(api.ReceiveMessagesOnConnection, "SteamAPI_ISteamNetworkingSockets_ReceiveMessagesOnConnection") &&
           load(api.RunCallbacks, "SteamAPI_ISteamNetworkingSockets_RunCallbacks") &&
           load(api.ReleaseMessage, "SteamAPI_SteamNetworkingMessage_t_Release");
}
} // namespace steam

// Connection-status callbacks may fire on the game thread (SteamAPI_RunCallbacks) or on ours
// (ISteamNetworkingSockets::RunCallbacks), so they only record the event under a lock.
struct StatusEvent {
    steam::HSteamNetConnection conn;
    std::int32_t state;
    std::uint64_t remoteSteamId;
    std::int32_t endReason;
    std::string endDebug;
};
std::mutex g_statusMutex;
std::vector<StatusEvent> g_statusEvents;
std::mutex g_inviteMutex;
std::uint64_t g_pendingInviteLobby = 0;
struct LobbyDataEvent {
    std::uint64_t lobby;
    bool success;
};
std::mutex g_lobbyDataMutex;
std::vector<LobbyDataEvent> g_lobbyDataEvents;

void queueInviteLobby(std::uint64_t lobby, const char* source) {
    if (lobby == 0) {
        return;
    }
    {
        std::lock_guard lock(g_inviteMutex);
        g_pendingInviteLobby = lobby;
    }
    diagLog(std::string("steam: queued invite lobby ") + std::to_string(lobby) + " from " + source);
}

class LobbyJoinCallback final : public steam::CallbackBase {
public:
    void Run(void* pvParam) override {
        if (pvParam == nullptr) {
            return;
        }
        const auto* cb = static_cast<const steam::GameLobbyJoinRequested*>(pvParam);
        queueInviteLobby(cb->lobby, "GameLobbyJoinRequested_t");
    }
    void Run(void* pvParam, bool, steam::SteamAPICall_t) override { Run(pvParam); }
    int GetCallbackSizeBytes() override { return static_cast<int>(sizeof(steam::GameLobbyJoinRequested)); }
};

class RichPresenceJoinCallback final : public steam::CallbackBase {
public:
    void Run(void* pvParam) override {
        if (pvParam == nullptr) {
            return;
        }
        const auto* cb = static_cast<const steam::GameRichPresenceJoinRequested*>(pvParam);
        const std::size_t len = strnlen(cb->connect, sizeof(cb->connect));
        if (const auto lobby = parseConnectLobby(std::string_view(cb->connect, len))) {
            queueInviteLobby(*lobby, "GameRichPresenceJoinRequested_t");
        }
    }
    void Run(void* pvParam, bool, steam::SteamAPICall_t) override { Run(pvParam); }
    int GetCallbackSizeBytes() override { return static_cast<int>(sizeof(steam::GameRichPresenceJoinRequested)); }
};

class LobbyDataUpdateCallback final : public steam::CallbackBase {
public:
    void Run(void* pvParam) override {
        if (pvParam == nullptr) {
            return;
        }
        const auto* cb = static_cast<const steam::LobbyDataUpdate*>(pvParam);
        if (cb->lobby == 0) {
            return;
        }
        std::lock_guard lock(g_lobbyDataMutex);
        g_lobbyDataEvents.push_back({cb->lobby, cb->success != 0});
    }
    void Run(void* pvParam, bool, steam::SteamAPICall_t) override { Run(pvParam); }
    int GetCallbackSizeBytes() override { return static_cast<int>(sizeof(steam::LobbyDataUpdate)); }
};

LobbyJoinCallback g_lobbyJoinCallback;
RichPresenceJoinCallback g_richPresenceJoinCallback;
LobbyDataUpdateCallback g_lobbyDataUpdateCallback;

void checkCommandLineInvite() {
    const wchar_t* cmd = GetCommandLineW();
    if (cmd == nullptr) {
        return;
    }
    std::string narrow;
    for (const wchar_t* p = cmd; *p != L'\0'; ++p) {
        narrow.push_back(*p < 0x80 ? static_cast<char>(*p) : ' ');
    }
    if (const auto lobby = parseConnectLobby(narrow)) {
        queueInviteLobby(*lobby, "command_line");
    }
}

void onConnectionStatusChanged(steam::SteamNetConnectionStatusChangedCallback* cb) {
    const std::uint64_t remote =
        cb->info.identityRemote.type == steam::kIdentityTypeSteamID ? cb->info.identityRemote.u.steamID64 : 0;
    const std::size_t debugLen = strnlen(cb->info.endDebug, sizeof(cb->info.endDebug));
    std::lock_guard lock(g_statusMutex);
    g_statusEvents.push_back({cb->conn, cb->info.state, remote, cb->info.endReason,
                              std::string(cb->info.endDebug, debugLen)});
}

steam::SteamNetworkingConfigValue statusCallbackOption() {
    steam::SteamNetworkingConfigValue option{};
    option.value = steam::kConfigCallbackConnectionStatusChanged;
    option.dataType = steam::kConfigDataTypePtr;
    option.v.p = reinterpret_cast<void*>(static_cast<steam::StatusChangedFn>(&onConnectionStatusChanged));
    return option;
}

NetProducer g_incoming{g_IncomingQueue}; // Steam side only, under g_steamMutex

void emit(const std::string& json) {
    // Session events go to diag.log (routine status/friends polls excepted) so a stuck UI can be traced.
    if (json.find(R"("event":"status")") == std::string::npos && json.find(R"("event":"friends")") == std::string::npos &&
        json.find(R"("event":"avatar")") == std::string::npos && json.find(R"("event":"prefs")") == std::string::npos) {
        diagLog("steam: event " + json);
    }
    NetMessage msg{MsgKind::Json, std::vector<std::uint8_t>(json.begin(), json.end())};
    g_incoming.push(std::move(msg));
}

void emitError(const char* code) { emit(std::string(R"({"event":"error","code":")") + code + "\"}"); }

// Steam's matchmaking/networking/utils interfaces are not thread-safe against PlanetZoo2.exe's own
// main-thread Steam calls (CreateListenSocketP2P crashed inside steamclient64.dll+0xb73244 reading
// 0x300000151 from a corrupted vtable on our background thread even when SteamAPI_RunCallbacks held a
// mutex). Running Session::step() directly inside hkRunCallbacks() on the game's main thread serializes
// 100% of our Steamworks calls with EVERY Steam call the game makes. The background thread only acts as
// a >250 ms fallback before the hook attaches or during blocking loads.
std::recursive_mutex g_steamMutex;
using RunCallbacksFn = void (*)();
using SteamShutdownFn = void (*)();
void* g_gameRunCallbacks = nullptr;
void* g_gameSteamShutdown = nullptr;
std::atomic<bool> g_hookInstalled{false};
std::atomic<bool> g_mainLoopStarted{false};
std::atomic<std::int64_t> g_lastMainTickMs{0};
std::atomic<std::int64_t> g_bootStartMs{0};
// During the quit teardown the game stops calling SteamAPI_RunCallbacks; the fallback pump would then call Steam
// concurrently with the game's own Steam shutdown (a quit dump showed it inside steamclient's crash handler).
std::atomic<bool> g_gameQuitting{false};

class Session;
Session* g_session = nullptr;

std::int64_t steadyNowMs() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

void stepSessionFromMainThread();
void shutdownSessionFromMainThread();

void hkRunCallbacks() {
    std::lock_guard lock(g_steamMutex);
    reinterpret_cast<RunCallbacksFn>(g_gameRunCallbacks)();
    const std::int64_t nowMs = steadyNowMs();
    g_lastMainTickMs.store(nowMs, std::memory_order_release);
    if (!g_mainLoopStarted.exchange(true, std::memory_order_acq_rel)) {
        const std::int64_t bootMs = g_bootStartMs.load(std::memory_order_acquire);
        const std::int64_t delta = bootMs > 0 ? (nowMs - bootMs) : 0;
        diagLog("steam: first main-thread SteamAPI_RunCallbacks tick (+" + std::to_string(delta) + " ms)");
    }
    if (!g_gameQuitting.load(std::memory_order_acquire)) {
        stepSessionFromMainThread();
    }
}

void hkSteamShutdown() {
    {
        std::lock_guard lock(g_steamMutex);
        if (!g_gameQuitting.load(std::memory_order_acquire)) {
            diagLog("steam: SteamAPI_Shutdown intercepted; leaving lobby and stopping Steam pump");
            shutdownSessionFromMainThread();
        }
        flushDiagLog();
    }
    if (g_gameSteamShutdown != nullptr) {
        reinterpret_cast<SteamShutdownFn>(g_gameSteamShutdown)();
    }
}

// Called as soon as steam_api64.dll is loaded so even initial interface resolution & SDR init run on the main thread.
void hookGameRunCallbacks() {
    if (g_hookInstalled.load(std::memory_order_acquire)) {
        return;
    }
    if (GetModuleHandleW(L"steam_api64.dll") == nullptr) {
        return;
    }
    patchExeImport("steam_api64.dll", "SteamAPI_RunCallbacks", reinterpret_cast<void*>(&hkRunCallbacks),
                   g_gameRunCallbacks);
    patchExeImport("steam_api64.dll", "SteamAPI_Shutdown", reinterpret_cast<void*>(&hkSteamShutdown),
                   g_gameSteamShutdown);
    g_hookInstalled.store(true, std::memory_order_release);
    diagLog(g_gameRunCallbacks != nullptr ? "steam: game's SteamAPI_RunCallbacks now shares our Steam lock (main-thread Steam pump)"
                                          : "steam: SteamAPI_RunCallbacks import not found; using fallback thread");
    diagLog(g_gameSteamShutdown != nullptr ? "steam: SteamAPI_Shutdown hooked for clean lobby teardown"
                                           : "steam: SteamAPI_Shutdown import not found");
}

std::optional<std::uint64_t> parseU64(const std::string& text) {
    std::uint64_t value = 0;
    const auto [end, ec] = std::from_chars(text.data(), text.data() + text.size(), value);
    if (ec != std::errc{} || end != text.data() + text.size() || value == 0) {
        return std::nullopt;
    }
    return value;
}

using Clock = std::chrono::steady_clock;

constexpr int kLobbyPlayers = PZ2COOP_LOBBY_PLAYERS;
static_assert(kLobbyPlayers >= 2 && kLobbyPlayers <= static_cast<int>(kMaxPlayers));
constexpr int kMaxBuilders = PZ2COOP_MAX_BUILDERS;
static_assert(kMaxBuilders >= 0 && kMaxBuilders <= static_cast<int>(kMaxPlayers) - 1);

constexpr const char* kWhyKicked = "removed by the host";
constexpr const char* kWhyBanned = "banned by the host";

// Distinct close reason for a connection ended on purpose, else nullptr.
const char* removalOf(int endReason) {
    switch (endReason) {
    case steam::kEndReasonKicked: return "kicked";
    case steam::kEndReasonBanned: return "banned";
    case steam::kEndReasonHostLeft: return "host_left";
    case steam::kEndReasonSessionFull: return "session_full";
    case steam::kEndReasonVersionMismatch: return "version_mismatch";
    case steam::kEndReasonNotLobbyMember: return "not_lobby_member";
    default: return nullptr;
    }
}

class Session {
public:
    Session() {
        std::ifstream in(prefsPath(), std::ios::binary);
        prefs_ = CoopPrefs::parse(std::string(std::istreambuf_iterator<char>(in), {}));
        hub_.viewerDrives = prefs_.guestDrive;
        lobbyType_ = prefs_.defaultPrivacy == "public" ? steam::kLobbyTypePublic : steam::kLobbyTypeFriendsOnly;
        checkCommandLineInvite();
    }

    [[noreturn]] void run() {
        using namespace std::chrono_literals;
        g_bootStartMs.store(steadyNowMs(), std::memory_order_release);
        bool warnedNoMainTick = false;
        for (;;) {
            if (g_gameQuitting.load(std::memory_order_acquire)) {
                std::this_thread::sleep_for(50ms);
                continue;
            }
            if (!g_hookInstalled.load(std::memory_order_acquire)) {
                std::lock_guard lock(g_steamMutex);
                hookGameRunCallbacks();
            }
            const std::int64_t nowMs = steadyNowMs();
            const std::int64_t bootMs = g_bootStartMs.load(std::memory_order_acquire);
            const std::int64_t lastMain = g_lastMainTickMs.load(std::memory_order_acquire);
            // NET-08: When SteamAPI_RunCallbacks is hooked, NEVER touch Steamworks from this background thread
            // before the game's first main-thread SteamAPI_RunCallbacks() tick (otherwise steam::resolve /
            // RegisterCallback races the game's own SteamAPI_Init() at +516 ms and kills startup).
            if (g_gameRunCallbacks != nullptr && lastMain == 0) {
                if (nowMs - bootMs < 60000) {
                    std::this_thread::sleep_for(10ms);
                    continue;
                }
                if (!warnedNoMainTick) {
                    warnedNoMainTick = true;
                    diagLog("steam: warning: no main-thread SteamAPI_RunCallbacks tick after 60 s; enabling fallback");
                }
            } else if (g_gameRunCallbacks == nullptr && nowMs - bootMs < 2000) {
                std::this_thread::sleep_for(25ms);
                continue;
            }
            const bool mainActive = g_gameRunCallbacks != nullptr && lastMain != 0 && (nowMs - lastMain) < 250;
            if (!mainActive && !g_gameQuitting.load(std::memory_order_acquire)) {
                step();
            }
            std::this_thread::sleep_for(mainActive ? 25ms : 5ms);
        }
    }

    void onProcessShutdown() {
        std::lock_guard lock(g_steamMutex);
        leave(false);
        g_gameQuitting.store(true, std::memory_order_release);
        markCleanExit();
    }

    void step() {
        using namespace std::chrono_literals;
        std::lock_guard lock(g_steamMutex);
        const auto now = Clock::now();
        if (!ready_ && now >= nextResolve_) {
            ready_ = steam::resolve(api_);
            nextResolve_ = now + 500ms;
            if (ready_) {
                debugLog("Steam interfaces resolved");
                if (api_.networkingUtils && api_.InitRelayNetworkAccess) {
                    api_.InitRelayNetworkAccess(api_.networkingUtils);
                    diagLog("steam: InitRelayNetworkAccess called");
                }
                if (api_.RegisterCallback && !inviteCallbacksRegistered_) {
                    api_.RegisterCallback(&g_lobbyJoinCallback, steam::kCallbackGameLobbyJoinRequested);
                    api_.RegisterCallback(&g_richPresenceJoinCallback, steam::kCallbackGameRichPresenceJoinRequested);
                    api_.RegisterCallback(&g_lobbyDataUpdateCallback, steam::kCallbackLobbyDataUpdate);
                    inviteCallbacksRegistered_ = true;
                    diagLog("steam: registered invite & lobby callbacks (333, 337, 505)");
                }
                emit(R"({"event":"steam_ready"})");
            }
        }
        if (ready_) {
            api_.RunCallbacks(api_.sockets);
            pollPendingCall();
            processLobbyDataEvents();
            processStatusEvents(now);
            receive();
            std::uint64_t inviteLobby = 0;
            {
                std::lock_guard invLock(g_inviteMutex);
                inviteLobby = g_pendingInviteLobby;
                g_pendingInviteLobby = 0;
            }
            if (inviteLobby != 0) {
                emit(R"({"event":"invite_join","lobby":")" + std::to_string(inviteLobby) + "\"}");
            }
        }
        drainOutgoing();
        if (ready_) {
            hub_.flushReliable();
            closeDropped();
        }
        if (ready_ && now >= nextUnreliableFlush_) {
            hub_.flushUnreliable(); // Channel 1 runs at 40 Hz so 20 Hz presence poses don't alias/stutter.
            nextUnreliableFlush_ = now + 25ms;
        }
        if (now >= nextTraffic_) {
            nextTraffic_ = now + 30s;
            logTraffic();
        }
        if (ready_ && now >= nextRate_) {
            nextRate_ = now + 1s;
            tuneSendRates(now);
        }
        if (ready_ && now >= nextLink_) {
            nextLink_ = now + 10s;
            logLinks();
            // Every minute in a room: two players' logs can then be laid on one timeline (analyze_2pc_logs.py).
            if (lobby_ != 0 && now >= nextClock_) {
                nextClock_ = now + 60s;
                diagLog(sessionClockLine());
            }
        }
    }

private:

    enum class Role { None, Host, Client };
    enum class Pending { None, CreateLobby, JoinLobby };

    // ---- control commands from the UI -------------------------------------------------------
    void handleCommand(std::string_view json) {
        const std::string cmd = jsonGetString(json, "cmd");
        if (cmd != "status" && cmd != "friends" && cmd != "prefs") {
            diagLog("steam: cmd " + std::string(json) + (ready_ ? "" : " (steam not ready)"));
        }
        if (cmd == "status") {
            emitStatus();
        } else if (cmd == "friends") {
            if (jsonGetString(json, "reset") == "1") {
                avatarsSent_.clear(); // a fresh Lua state has no cached pictures
            }
            emitFriends();
        } else if (cmd == "quitting") {
            leave(false); // the friend sees "closed by peer" at once; Steam's shutdown has no socket or lobby left
            g_gameQuitting.store(true, std::memory_order_release);
            markCleanExit();
            diagLog("steam: game is quitting; session closed, background Steam pump stopped");
        } else if (cmd == "leave") {
            leave();
            emit(R"({"event":"left"})");
        } else if (cmd == "privacy") {
            const std::string type = jsonGetString(json, "type");
            if (type != "friends" && type != "public") {
                emitError("invalid_privacy");
                return;
            }
            lobbyType_ = type == "public" ? steam::kLobbyTypePublic : steam::kLobbyTypeFriendsOnly;
            if (ready_ && role_ == Role::Host && lobby_ != 0 && api_.SetLobbyType) {
                api_.SetLobbyType(api_.matchmaking, lobby_, lobbyType_);
            }
            emitStatus();
        } else if (cmd == "invite") {
            const auto friendId = parseU64(jsonGetString(json, "id"));
            if (!friendId || !ready_ || role_ != Role::Host || lobby_ == 0) {
                emitError("invite_failed");
                return;
            }
            updateRichPresence();
            bool sent = api_.InviteUserToLobby && api_.InviteUserToLobby(api_.matchmaking, lobby_, *friendId);
            if (!sent && api_.friends && api_.InviteUserToGame) {
                const std::string connectStr = "+connect_lobby " + std::to_string(lobby_);
                sent = api_.InviteUserToGame(api_.friends, *friendId, connectStr.c_str());
            }
            if (!sent) {
                emitError("invite_failed");
                return;
            }
            emit(R"({"event":"invited","id":")" + std::to_string(*friendId) + "\"}");
        } else if (cmd == "set_role" || cmd == "kick" || cmd == "ban") {
            // By Steam ID: a slot may have a new owner by the time the host confirms.
            const auto id = parseU64(jsonGetString(json, "id"));
            const int slot = role_ == Role::Host && id ? slotOfPlayer(*id) : -1;
            const std::string want = jsonGetString(json, "role");
            if (slot < 0 || (cmd == "set_role" && want != "builder" && want != "viewer")) {
                emitError("invalid_player");
            } else if (cmd == "set_role") {
                const PeerRole targetRole = want == "viewer" ? PeerRole::Viewer : PeerRole::Builder;
                if (!hub_.setRole(static_cast<std::size_t>(slot), targetRole, static_cast<std::size_t>(kMaxBuilders))) {
                    emitError("invalid_player");
                    return;
                }
                sendPlayerList();
                if (prefs_.setBuilder(*id, want == "builder")) {
                    savePrefs();
                }
            } else {
                const bool ban = cmd == "ban";
                const char* name = api_.friends && api_.GetFriendPersonaName ? api_.GetFriendPersonaName(api_.friends, *id) : nullptr;
                const bool added = ban && prefs_.ban(*id, name ? name : "");
                dropped_.push_back({hub_.peer(static_cast<std::size_t>(slot))->conn, ban ? kWhyBanned : kWhyKicked});
                closeDropped();
                if (added) {
                    savePrefs();
                } else if (ban) {
                    emitError("ban_list_full");
                }
            }
        } else if (cmd == "save_begin" || cmd == "save_fail") {
            const std::uint16_t to = saveRecipients(json);
            if (role_ != Role::Host || to == 0) {
                return;
            }
            if (cmd == "save_fail") {
                hub_.saveFail(to);
                return;
            }
            // Both on this thread: the fence splits the edits of the guests at the same place for them and for our game.
            hub_.saveBegin(to);
            emit(R"({"event":"save_fence","n":)" +
                 std::to_string(static_cast<std::uint32_t>(std::clamp(jsonGetNumber(json, "n").value_or(0), 0.0, 4e9))) + "}");
        } else if (cmd == "unban") {
            const auto id = parseU64(jsonGetString(json, "id"));
            if (id && prefs_.unban(*id)) {
                savePrefs();
            }
        } else if (cmd == "prefs") {
            const CoopPrefs before = prefs_;
            if (jsonGetString(json, "reset") == "1") {
                prefs_.resetSettings();
            } else {
                const auto set = [&](const char* key, bool& value) {
                    const std::string text = jsonGetString(json, key);
                    value = text.empty() ? value : text == "1";
                };
                set("streamer", prefs_.streamer);
                set("hud_code", prefs_.hudCode);
                for (const char* optKey : {"veh_speed", "veh_free_roam", "veh_auto_gates", "walk_speed", "step_height", "jump_gravity",
                                           "cam_view", "cam_shoulder", "sprint_fov", "name_tags",
                                           "hud_ping", "notifications", "visitor_cap", "mob_sync",
                                           "host_hide_tags", "guest_drive", "default_privacy", "default_role", "speed_control",
                                           "sky_control"}) {
                    const std::string val = jsonGetString(json, optKey);
                    if (!val.empty()) {
                        prefs_.setOption(optKey, val);
                    }
                }
            }
            if (role_ == Role::None) {
                lobbyType_ = prefs_.defaultPrivacy == "public" ? steam::kLobbyTypePublic : steam::kLobbyTypeFriendsOnly;
            }
            if (before != prefs_) {
                savePrefs();
            } else {
                emitPrefs();
            }
        } else if (cmd == "veh_bounds") {
            const bool remove = jsonGetString(json, "remove") == "1";
            pz2::setVehicleForcedBoundariesRemoved(remove);
        } else if (cmd == "veh_speed") {
            const std::string pctStr = jsonGetString(json, "pct");
            float mult = 1.0f;
            if (!pctStr.empty()) {
                try {
                    mult = static_cast<float>(std::stoi(pctStr)) / 100.0f;
                } catch (...) {
                    mult = 1.0f;
                }
            }
            pz2::setVehicleSpeedMultiplier(mult);
        } else if (cmd == "dismiss_crash") {
            const std::string file = jsonGetString(json, "file");
            if (isSafeCrashLogName(file) && prefs_.setOption("last_seen_crash", file)) {
                savePrefs();
            }
            emitStatus();
        } else if (cmd == "zoo_loading") {
            pz2::setZooLoading(jsonGetString(json, "on") == "1");
        } else if (cmd == "autotest_drive") {
            pz2::setAutotestDriveThrottle(jsonGetString(json, "on") == "1");
        } else if (cmd == "host" || cmd == "join") {
            if (!ready_) {
                emitError("steam_not_ready");
            } else if (role_ != Role::None || pending_ != Pending::None) {
                emitError("already_in_session");
            } else if (cmd == "host") {
                startHost();
            } else if (const auto lobby = parseU64(jsonGetString(json, "lobby"))) {
                startJoinLobby(*lobby);
            } else {
                startJoin(jsonGetString(json, "code"));
            }
        } else {
            emitError("unknown_cmd");
        }
    }

    // Online Steam friends, Planet Zoo 2 players first; "lobby" is set when the friend sits in a live lobby
    // of this game (= a co-op room), which the Join list offers directly.
    // ponytail: capped at 40 entries, no paging; add search if friend lists outgrow it.
    void emitFriends() {
        if (!ready_ || !api_.hasFriends()) {
            emit(R"({"event":"friends","available":false,"list":[]})");
            return;
        }
        const std::uint32_t appId = api_.GetAppID(api_.utils);
        const std::int64_t nowMs = steadyNowMs();
        lobbyLiveness_.pruneOld(nowMs);
        struct Entry {
            std::uint64_t id;
            bool playing;
            std::uint64_t lobby;
            std::string name;
        };
        std::vector<Entry> list;
        const int count = api_.GetFriendCount(api_.friends, steam::kFriendFlagImmediate);
        for (int i = 0; i < count; ++i) {
            const std::uint64_t id = api_.GetFriendByIndex(api_.friends, i, steam::kFriendFlagImmediate);
            if (id == 0 || api_.GetFriendPersonaState(api_.friends, id) == steam::kPersonaStateOffline) {
                continue;
            }
            steam::FriendGameInfo game{};
            const bool inGame = api_.GetFriendGamePlayed(api_.friends, id, &game) &&
                                (game.gameId & 0xFFFFFFu) == appId;
            std::uint64_t liveLobby = 0;
            if (inGame && LobbyLivenessTracker::isValidLobbyId(game.lobby)) {
                if (game.lobby == lobby_) {
                    liveLobby = game.lobby;
                } else {
                    if (api_.RequestLobbyData && lobbyLiveness_.shouldProbe(game.lobby, nowMs)) {
                        api_.RequestLobbyData(api_.matchmaking, game.lobby);
                        lobbyLiveness_.noteProbeSent(game.lobby, nowMs);
                    }
                    if (lobbyLiveness_.isVisible(game.lobby, nowMs)) {
                        liveLobby = game.lobby;
                    }
                }
            }
            list.push_back({id, inGame, liveLobby, jsonQuote(api_.GetFriendPersonaName(api_.friends, id))});
        }
        std::stable_sort(list.begin(), list.end(), [](const Entry& a, const Entry& b) {
            return (a.lobby != 0) > (b.lobby != 0) || ((a.lobby != 0) == (b.lobby != 0) && a.playing > b.playing);
        });
        if (list.size() > 40) {
            list.resize(40);
        }
        std::string json = R"({"event":"friends","available":true,"list":[)";
        for (std::size_t i = 0; i < list.size(); ++i) {
            json += (i ? "," : "") + std::string(R"({"id":")") + std::to_string(list[i].id) + R"(","name":)" +
                    list[i].name + R"(,"playing":)" + (list[i].playing ? "true" : "false") + R"(,"lobby":")" +
                    (list[i].lobby ? std::to_string(list[i].lobby) : std::string()) + "\"}";
        }
        json += "]}";
        emit(json);
        std::vector<std::uint64_t> ids;
        if (api_.user && api_.GetSteamID) {
            ids.push_back(api_.GetSteamID(api_.user));
        }
        if (role_ == Role::Client && hostId_ != 0) {
            ids.push_back(hostId_);
        }
        for (std::size_t i = 1; i < kMaxPlayers; ++i) {
            if (const PeerHub::Peer* p = hub_.peer(i)) {
                ids.push_back(p->steamId);
            }
        }
        for (const Entry& e : list) {
            ids.push_back(e.id);
        }
        emitAvatars(ids);
    }

    // Steam's 32x32 avatars as base64 RGB, each sent once (Lua caches them). Steam loads pictures
    // lazily: handle -1 means "not yet", so those ids are simply retried on the next friends poll.
    // ponytail: 8 per poll keeps one burst under ~40 KB of the 64 KB DLL->Lua ring.
    void emitAvatars(const std::vector<std::uint64_t>& ids) {
        if (!api_.hasAvatars()) {
            return;
        }
        int sent = 0;
        for (const std::uint64_t id : ids) {
            if (id == 0 || sent >= 8 || avatarsSent_.count(id) != 0) {
                continue;
            }
            const int image = api_.GetSmallFriendAvatar(api_.friends, id);
            std::uint32_t w = 0;
            std::uint32_t h = 0;
            if (image <= 0 || !api_.GetImageSize(api_.utils, image, &w, &h) || w == 0 || w != h || w > 64) {
                if (image == 0) {
                    avatarsSent_.insert(id); // no picture set: stop asking
                }
                continue;
            }
            std::vector<std::uint8_t> rgba(static_cast<std::size_t>(w) * h * 4);
            if (!api_.GetImageRGBA(api_.utils, image, rgba.data(), static_cast<int>(rgba.size()))) {
                continue;
            }
            std::vector<std::uint8_t> rgb;
            rgb.reserve(static_cast<std::size_t>(w) * h * 3);
            for (std::size_t p = 0; p < rgba.size(); p += 4) {
                rgb.insert(rgb.end(), {rgba[p], rgba[p + 1], rgba[p + 2]});
            }
            emit(R"({"event":"avatar","id":")" + std::to_string(id) + R"(","size":)" + std::to_string(w) +
                 R"(,"rgb":")" + base64Encode(rgb.data(), rgb.size()) + R"("})");
            avatarsSent_.insert(id);
            ++sent;
        }
    }

    void startHost() {
        lobbyType_ = prefs_.defaultPrivacy == "public" ? steam::kLobbyTypePublic : steam::kLobbyTypeFriendsOnly;
        call_ = api_.CreateLobby(api_.matchmaking, lobbyType_, kLobbyPlayers);
        if (call_ == 0) {
            emitError("create_lobby_failed");
            return;
        }
        role_ = Role::Host;
        pending_ = Pending::CreateLobby;
    }

    void startJoin(const std::string& code) {
        const auto lobby = decodeRoomCode(code);
        if (!lobby) {
            emitError("invalid_room_code");
            return;
        }
        startJoinLobby(*lobby);
    }

    void startJoinLobby(std::uint64_t lobby) {
        call_ = api_.JoinLobby(api_.matchmaking, lobby);
        if (call_ == 0) {
            emitError("join_lobby_failed");
            return;
        }
        pendingJoinLobby_ = lobby;
        role_ = Role::Client;
        pending_ = Pending::JoinLobby;
    }

    void processLobbyDataEvents() {
        std::vector<LobbyDataEvent> batch;
        {
            std::lock_guard lock(g_lobbyDataMutex);
            batch.swap(g_lobbyDataEvents);
        }
        if (batch.empty()) {
            return;
        }
        const std::int64_t nowMs = steadyNowMs();
        bool changed = false;
        for (const LobbyDataEvent& ev : batch) {
            if (ev.lobby == 0 || ev.lobby == lobby_) {
                continue;
            }
            bool closed = false;
            bool hasCode = false;
            if (ev.success && api_.GetLobbyData) {
                const char* closedVal = api_.GetLobbyData(api_.matchmaking, ev.lobby, "pz2coop_closed");
                const char* codeVal = api_.GetLobbyData(api_.matchmaking, ev.lobby, "pz2coop_code");
                closed = closedVal != nullptr && std::strcmp(closedVal, "1") == 0;
                hasCode = codeVal != nullptr && codeVal[0] != '\0';
            }
            if (lobbyLiveness_.noteDataUpdate(ev.lobby, ev.success, closed, hasCode, nowMs)) {
                diagLog("steam: friend lobby " + std::to_string(ev.lobby) +
                        (ev.success && !closed && hasCode ? " verified live" : " pruned as stale/closed"));
                changed = true;
            }
        }
        if (changed) {
            emitFriends();
        }
    }

    void updateRichPresence() {
        if (!ready_ || !api_.friends) {
            return;
        }
        if (role_ == Role::Host && lobby_ != 0) {
            const std::string connectStr = "+connect_lobby " + std::to_string(lobby_);
            const std::string code = encodeRoomCode(lobby_);
            const std::size_t count = hub_.count() + 1;
            diagLog("steam: updateRichPresence host lobby=" + std::to_string(lobby_) + " count=" + std::to_string(count));
            if (api_.SetRichPresence) {
                api_.SetRichPresence(api_.friends, "connect", connectStr.c_str());
                if (!code.empty()) {
                    api_.SetRichPresence(api_.friends, "steam_player_group", code.c_str());
                }
                api_.SetRichPresence(api_.friends, "steam_player_group_size", std::to_string(count).c_str());
            }
            if (api_.SetLobbyJoinable) {
                api_.SetLobbyJoinable(api_.matchmaking, lobby_, count < static_cast<std::size_t>(kLobbyPlayers));
            }
            if (api_.SetLobbyData && !code.empty()) {
                api_.SetLobbyData(api_.matchmaking, lobby_, "pz2coop_code", code.c_str());
                if (api_.DeleteLobbyData) {
                    api_.DeleteLobbyData(api_.matchmaking, lobby_, "pz2coop_closed");
                } else {
                    api_.SetLobbyData(api_.matchmaking, lobby_, "pz2coop_closed", "");
                }
            }
            diagLog("steam: updateRichPresence done");
        } else if (api_.ClearRichPresence) {
            api_.ClearRichPresence(api_.friends);
        }
    }

    // _linger: flush queued reliable data first (normal leave); off when the game quits, so SteamAPI_Shutdown
    // finds nothing open to wait for.
    void leave(bool _linger = true) {
        if (!ready_) {
            return;
        }
        const int closeReason = role_ == Role::Host ? steam::kEndReasonHostLeft : steam::kEndReasonAppGeneric;
        const char* closeDebug = role_ == Role::Host ? "host left session" : "left session";
        for (std::size_t i = 0; i < kMaxPlayers; ++i) {
            if (const PeerHub::Peer* p = hub_.peer(i)) {
                api_.CloseConnection(api_.sockets, p->conn, closeReason, closeDebug, _linger);
            }
        }
        if (hostConn_ != 0 && hub_.slotOf(hostConn_) < 0) {
            api_.CloseConnection(api_.sockets, hostConn_, steam::kEndReasonAppGeneric, "left session", false);
        }
        for (const Joining& j : joining_) {
            api_.CloseConnection(api_.sockets, j.conn, closeReason, closeDebug, false);
        }
        if (listen_ != 0) {
            api_.CloseListenSocket(api_.sockets, listen_);
        }
        if (lobby_ != 0) {
            if (role_ == Role::Host) {
                if (api_.SetLobbyJoinable) {
                    api_.SetLobbyJoinable(api_.matchmaking, lobby_, false);
                }
                if (api_.SetLobbyData) {
                    api_.SetLobbyData(api_.matchmaking, lobby_, "pz2coop_closed", "1");
                    api_.SetLobbyData(api_.matchmaking, lobby_, "pz2coop_code", "");
                }
            }
            api_.LeaveLobby(api_.matchmaking, lobby_);
        }
        // A still-pending CreateLobby/JoinLobby is left running; pollPendingCall() leaves that
        // lobby as soon as it resolves because role_ is None by then.
        role_ = Role::None;
        lobby_ = 0;
        setCrashContextRoom({});
        pendingJoinLobby_ = 0;
        hostId_ = 0;
        listen_ = 0;
        hostConn_ = 0;
        joining_.clear();
        dropped_.clear();
        hub_.reset(false);
        updateRichPresence();
    }

    static std::filesystem::path prefsPath() { return gameDir() / kFileBridgeDirName / L"coop_prefs.txt"; }

    void savePrefs() {
        if (!writeFileAtomic(prefsPath(), prefs_.serialize())) {
            emitError("prefs_not_saved");
        }
        emitPrefs();
    }

    void emitPrefs() {
        hub_.viewerDrives = prefs_.guestDrive;
        std::string json = std::string(R"({"event":"prefs","streamer":)") + (prefs_.streamer ? "true" : "false") +
                           R"(,"hud_code":)" + (prefs_.hudCode ? "true" : "false") +
                           R"(,"veh_speed":)" + std::to_string(prefs_.vehicleSpeedPct) +
                           R"(,"veh_free_roam":)" + (prefs_.vehicleFreeRoam ? "true" : "false") +
                           R"(,"veh_auto_gates":)" + (prefs_.vehicleAutoGates ? "true" : "false") +
                           R"(,"walk_speed":)" + std::to_string(prefs_.walkSpeedPct) +
                           R"(,"step_height":)" + std::to_string(prefs_.stepHeightCm) +
                           R"(,"jump_gravity":)" + std::to_string(prefs_.jumpGravityPct) +
                           R"(,"cam_view":)" + jsonQuote(prefs_.camView.c_str()) +
                           R"(,"cam_shoulder":)" + jsonQuote(prefs_.camShoulder.c_str()) +
                           R"(,"sprint_fov":)" + (prefs_.sprintFov ? "true" : "false") +
                           R"(,"name_tags":)" + jsonQuote(prefs_.nameTags.c_str()) +
                           R"(,"hud_ping":)" + jsonQuote(prefs_.hudPing.c_str()) +
                           R"(,"notifications":)" + jsonQuote(prefs_.notifications.c_str()) +
                           R"(,"visitor_cap":)" + std::to_string(prefs_.visitorCap) +
                           R"(,"mob_sync":)" + (prefs_.mobSync ? "true" : "false") +
                           R"(,"host_hide_tags":)" + (prefs_.hostHideTags ? "true" : "false") +
                           R"(,"guest_drive":)" + (prefs_.guestDrive ? "true" : "false") +
                           R"(,"default_privacy":)" + jsonQuote(prefs_.defaultPrivacy.c_str()) +
                           R"(,"default_role":)" + jsonQuote(prefs_.defaultRole.c_str()) +
                           R"(,"speed_control":)" + jsonQuote(prefs_.speedControl.c_str()) +
                           R"(,"sky_control":)" + jsonQuote(prefs_.skyControl.c_str()) +
                           R"(,"bans":[)";
        for (std::size_t i = 0; i < prefs_.bans.size(); ++i) {
            json += std::string(i ? "," : "") + R"({"id":")" + std::to_string(prefs_.bans[i].id) + R"(","name":)" +
                    jsonQuote(prefs_.bans[i].name.c_str()) + "}";
        }
        emit(json + "]}");
    }

    // Slot of a connected guest, -1 if not here.
    int slotOfPlayer(std::uint64_t steamId) const {
        for (std::size_t i = 1; i < kMaxPlayers; ++i) {
            if (const PeerHub::Peer* p = hub_.peer(i); p != nullptr && p->steamId == steamId) {
                return static_cast<int>(i);
            }
        }
        return -1;
    }

    // Start of a JSON event about one player: slot, Steam ID and name, without the closing brace.
    std::string peerEvent(const char* event, int slot, std::uint64_t steamId) const {
        return std::string(R"({"event":")") + event + R"(","slot":)" + std::to_string(slot) + R"(,"id":")" +
               std::to_string(steamId) + R"(","name":)" +
               jsonQuote(api_.friends && api_.GetFriendPersonaName ? api_.GetFriendPersonaName(api_.friends, steamId) : "");
    }

    // The player shown as the partner: the host for a guest, the first guest for a host.
    std::uint64_t partnerId() const {
        if (role_ != Role::Host) {
            return hostId_;
        }
        for (std::size_t i = 1; i < kMaxPlayers; ++i) {
            if (const PeerHub::Peer* p = hub_.peer(i)) {
                return p->steamId;
            }
        }
        return 0;
    }

    // Host: who is in the room, to every guest (with its own slot) and to our own game.
    void sendPlayerList() {
        if (role_ != Role::Host) {
            return;
        }
        std::string list = R"({"slot":0,"role":"host","id":")" +
                           std::to_string(api_.user && api_.GetSteamID ? api_.GetSteamID(api_.user) : 0) + R"(","name":)" +
                           jsonQuote(api_.friends && api_.GetPersonaName ? api_.GetPersonaName(api_.friends) : "") + "}";
        for (std::size_t i = 1; i < kMaxPlayers; ++i) {
            if (const PeerHub::Peer* p = hub_.peer(i)) {
                list += R"(,{"slot":)" + std::to_string(i) + R"(,"role":")" +
                        (p->role == PeerRole::Viewer ? "viewer" : "builder") + R"(","id":")" + std::to_string(p->steamId) +
                        R"(","name":)" +
                        jsonQuote(api_.friends && api_.GetFriendPersonaName
                                      ? api_.GetFriendPersonaName(api_.friends, p->steamId)
                                      : "") +
                        "}";
            }
        }
        const std::string tail = R"(,"list":[)" + list + "]}";
        for (std::size_t i = 1; i < kMaxPlayers; ++i) {
            if (hub_.peer(i) != nullptr) {
                const std::string json = R"({"self":)" + std::to_string(i) + tail;
                hub_.sendTo(i, PacketType::PLAYER_LIST, reinterpret_cast<const std::uint8_t*>(json.data()),
                            static_cast<std::uint32_t>(json.size()));
            }
        }
        emit(R"({"event":"players","self":0)" + tail);
    }

    void emitStatus() {
        const char* role = role_ == Role::Host ? "host" : role_ == Role::Client ? "client" : "none";
        setCrashContextRole(role, static_cast<int>(hub_.count()));
        setCrashContextRoom(lobby_ != 0 ? std::to_string(lobby_) : std::string());
        std::string json = std::string(R"({"event":"status","steam_ready":)") + (ready_ ? "true" : "false") +
                           R"(,"role":")" + role + R"(","connected":)" + (hub_.count() != 0 ? "true" : "false") +
                           R"(,"pending":)" + (pending_ != Pending::None ? "true" : "false") + R"(,"privacy":")" +
                           (lobbyType_ == steam::kLobbyTypePublic ? "public" : "friends") + R"(","max_players":)" +
                           std::to_string(kLobbyPlayers) + R"(,"max_builders":)" + std::to_string(kMaxBuilders);
        if (lobby_ != 0) {
            json += R"(,"room_code":")" + encodeRoomCode(lobby_) + "\"";
        }
        if (ready_ && api_.friends && api_.GetPersonaName) {
            json += R"(,"self_name":)" + jsonQuote(api_.GetPersonaName(api_.friends));
        }
        if (ready_ && api_.user && api_.GetSteamID) {
            json += R"(,"self_id":")" + std::to_string(api_.GetSteamID(api_.user)) + "\"";
        }
        const std::uint64_t partner = partnerId();
        if (partner != 0) {
            json += R"(,"partner_id":")" + std::to_string(partner) + "\"";
        }
        if (ready_ && partner != 0 && api_.friends && api_.GetFriendPersonaName) {
            json += R"(,"partner_name":)" + jsonQuote(api_.GetFriendPersonaName(api_.friends, partner));
        }
        steam::RealTimeStatus rt{};
        const PeerHub::Peer* shown = nullptr;
        for (std::size_t i = 0; i < kMaxPlayers && shown == nullptr; ++i) {
            shown = hub_.peer(i);
        }
        if (shown != nullptr && api_.GetConnectionRealTimeStatus &&
            api_.GetConnectionRealTimeStatus(api_.sockets, shown->conn, &rt, 0, nullptr) == steam::kResultOK) {
            json += R"(,"ping":)" + std::to_string(rt.ping);
        }
        if (anyWeakLink()) {
            json += R"(,"weak":true)";
        }
        std::string crashFile;
        std::string crashSummary;
        if (findLatestCrashLog(diagLogDir(), crashFile, crashSummary) && crashFile != prefs_.lastSeenCrash) {
            json += R"(,"recent_crash":)" + jsonQuote(crashFile.c_str()) + R"(,"recent_crash_summary":)" +
                    jsonQuote(crashSummary.c_str());
        }
        json += "}";
        emit(json);
    }

    // ---- async Steam calls (polled, so we don't depend on the game's callback dispatch) ------
    void pollPendingCall() {
        if (pending_ == Pending::None) {
            return;
        }
        bool failed = false;
        if (!api_.IsAPICallCompleted(api_.utils, call_, &failed)) {
            return;
        }
        const Pending which = pending_;
        pending_ = Pending::None;

        if (which == Pending::CreateLobby) {
            steam::LobbyCreated result{};
            const bool ok = api_.GetAPICallResult(api_.utils, call_, &result, sizeof(result),
                                                  steam::kCallbackLobbyCreated, &failed) &&
                            !failed && result.result == steam::kResultOK;
            if (role_ != Role::Host) { // "leave" arrived while the call was in flight
                if (ok) {
                    api_.LeaveLobby(api_.matchmaking, result.lobby);
                }
                return;
            }
            const std::string code = ok ? encodeRoomCode(result.lobby) : std::string();
            if (code.empty()) {
                diagLog("steam: CreateLobby failed: io_failure=" + std::to_string(failed) + " result=" +
                        std::to_string(result.result) + " lobby=" + std::to_string(result.lobby));
                if (ok) {
                    api_.LeaveLobby(api_.matchmaking, result.lobby);
                }
                role_ = Role::None;
                emitError("create_lobby_failed");
                return;
            }
            lobby_ = result.lobby;
            setCrashContextRoom(std::to_string(lobby_)); // logs name the room also while the co-op menu is closed (LOG-08)
            hub_.reset(true);
            const auto option = statusCallbackOption();
            listen_ = api_.CreateListenSocketP2P(api_.sockets, steam::kVirtualPort, 1, &option);
            if (listen_ == 0) {
                leave();
                emitError("listen_socket_failed");
                return;
            }
            updateRichPresence();
            emit(R"({"event":"room_code","code":")" + code + "\"}");
            return;
        }

        steam::LobbyEnter result{};
        const bool ok = api_.GetAPICallResult(api_.utils, call_, &result, sizeof(result), steam::kCallbackLobbyEnter,
                                              &failed) &&
                        !failed && result.enterResponse == steam::kChatRoomEnterSuccess;
        if (role_ != Role::Client) {
            if (ok) {
                api_.LeaveLobby(api_.matchmaking, result.lobby);
            }
            return;
        }
        const std::uint64_t attemptedLobby = pendingJoinLobby_;
        pendingJoinLobby_ = 0;
        if (!ok) {
            role_ = Role::None;
            if (attemptedLobby != 0 && lobbyLiveness_.markDead(attemptedLobby, steadyNowMs())) {
                emitFriends();
            }
            emitError("join_lobby_failed");
            return;
        }
        lobby_ = result.lobby;
        setCrashContextRoom(std::to_string(lobby_)); // logs name the room also while the co-op menu is closed (LOG-08)
        hub_.reset(false);
        const std::uint64_t selfId = (api_.user && api_.GetSteamID) ? api_.GetSteamID(api_.user) : 0;
        const std::uint64_t ownerId = api_.GetLobbyOwner(api_.matchmaking, lobby_);
        const int memberCount = api_.GetNumLobbyMembers(api_.matchmaking, lobby_);
        if (ownerId == 0 || (selfId != 0 && ownerId == selfId) || memberCount < 2) {
            diagLog("steam: joined abandoned/empty lobby " + std::to_string(lobby_) + " (members=" +
                    std::to_string(memberCount) + "); leaving and pruning");
            const std::uint64_t deadLobby = lobby_;
            leave(false);
            lobbyLiveness_.markDead(deadLobby, steadyNowMs());
            emitError("join_lobby_failed");
            emitFriends();
            return;
        }
        steam::SteamNetworkingIdentity host{};
        host.type = steam::kIdentityTypeSteamID;
        host.size = sizeof(std::uint64_t);
        host.u.steamID64 = ownerId;
        hostId_ = host.u.steamID64;
        const auto option = statusCallbackOption();
        hostConn_ = api_.ConnectP2P(api_.sockets, &host, steam::kVirtualPort, 1, &option);
        if (hostConn_ == 0) {
            leave();
            emitError("connect_failed");
            return;
        }
        emit(R"({"event":"lobby_joined"})");
    }

    bool isLobbyMember(std::uint64_t steamId) const {
        if (steamId == 0 || lobby_ == 0) {
            return false;
        }
        const int count = api_.GetNumLobbyMembers(api_.matchmaking, lobby_);
        for (int i = 0; i < count; ++i) {
            if (api_.GetLobbyMemberByIndex(api_.matchmaking, lobby_, i) == steamId) {
                return true;
            }
        }
        return false;
    }

    void processStatusEvents(Clock::time_point now) {
        std::vector<StatusEvent> events;
        {
            std::lock_guard lock(g_statusMutex);
            events.swap(g_statusEvents);
        }
        for (const StatusEvent& e : events) {
            switch (e.state) {
            case steam::kStateConnecting:
                // Host side: an incoming connection; its player must be in our lobby.
                if (role_ == Role::Host && hub_.slotOf(e.conn) < 0 && findJoining(e.conn) == joining_.end()) {
                    if (prefs_.isBanned(e.remoteSteamId)) {
                        diagLog("steam: refused a banned player");
                        api_.CloseConnection(api_.sockets, e.conn, steam::kEndReasonBanned, kWhyBanned, false);
                    } else if (hub_.count() + joining_.size() + 1 < static_cast<std::size_t>(kLobbyPlayers)) {
                        joining_.push_back({e.conn, e.remoteSteamId, now + std::chrono::seconds(5), false});
                    } else {
                        api_.CloseConnection(api_.sockets, e.conn, steam::kEndReasonSessionFull, "session full", false);
                    }
                }
                break;
            case steam::kStateConnected:
                onConnected(e.conn);
                break;
            case steam::kStateClosedByPeer:
            case steam::kStateProblemDetectedLocally:
                api_.CloseConnection(api_.sockets, e.conn, steam::kEndReasonAppGeneric, nullptr, false);
                diagLog("steam: connection closed (" +
                        std::string(e.state == steam::kStateClosedByPeer ? "by peer" : "problem detected locally") +
                        ") reason=" + std::to_string(e.endReason) + " " + e.endDebug);
                // Only the host removes players: a guest's own reason means nothing to it.
                onClosed(e.conn, role_ == Role::Client ? removalOf(e.endReason) : nullptr);
                break;
            default:
                break;
            }
        }

        // The joiner's lobby membership can reach us slightly after its connect request,
        // so membership is re-checked for a few seconds before rejecting.
        for (auto j = joining_.begin(); j != joining_.end();) {
            const char* refuse = nullptr;
            if (j->accepted) {
                // waiting for Steam to report it connected
            } else if (isLobbyMember(j->steamId)) {
                j->accepted = api_.AcceptConnection(api_.sockets, j->conn) == steam::kResultOK;
                refuse = j->accepted ? nullptr : "accept failed";
            } else if (now >= j->deadline) {
                refuse = "not a lobby member";
            }
            if (refuse != nullptr) {
                const int endReason = std::strcmp(refuse, "not a lobby member") == 0 ? steam::kEndReasonNotLobbyMember
                                                                                     : steam::kEndReasonAppGeneric;
                api_.CloseConnection(api_.sockets, j->conn, endReason, refuse, false);
                j = joining_.erase(j);
            } else {
                ++j;
            }
        }
    }

    struct Joining {
        steam::HSteamNetConnection conn;
        std::uint64_t steamId;
        Clock::time_point deadline;
        bool accepted;
    };

    std::vector<Joining>::iterator findJoining(steam::HSteamNetConnection conn) {
        return std::find_if(joining_.begin(), joining_.end(), [conn](const Joining& j) { return j.conn == conn; });
    }

    void onConnected(steam::HSteamNetConnection conn) {
        if (hub_.slotOf(conn) >= 0) {
            return;
        }
        std::uint64_t steamId = hostId_;
        if (role_ == Role::Host) {
            const auto j = findJoining(conn);
            if (j == joining_.end()) {
                return;
            }
            steamId = j->steamId;
            joining_.erase(j);
        } else if (conn != hostConn_) {
            return;
        }
        const bool hasBuilderSlot = role_ == Role::Host && hub_.builderCount() < static_cast<std::size_t>(kMaxBuilders);
        const int slot = hub_.addPeer(conn, steamId, static_cast<std::size_t>(kLobbyPlayers));
        if (slot < 0) {
            api_.CloseConnection(api_.sockets, conn, steam::kEndReasonSessionFull, "session full", false);
            return;
        }
        if (role_ == Role::Host) {
            const bool steamFriend =
                api_.friends && api_.HasFriend && api_.HasFriend(api_.friends, steamId, steam::kFriendFlagImmediate);
            const bool builder = hasBuilderSlot && prefs_.joinsAsBuilder(steamId, steamFriend);
            hub_.setRole(static_cast<std::size_t>(slot), builder ? PeerRole::Builder : PeerRole::Viewer,
                         static_cast<std::size_t>(kMaxBuilders));
            diagLog(std::string("steam: player joins as ") + (builder ? "builder" : "guest") +
                    (steamFriend ? " (Steam friend)" : "") + (!hasBuilderSlot ? " (builder slot full)" : ""));
            updateRichPresence();
        }
        hub_.sendTo(static_cast<std::size_t>(slot), PacketType::HANDSHAKE_HELLO, nullptr, 0);
        sendPlayerList();
        emit(peerEvent("peer_connected", slot, steamId) + "}");
    }

    // removal: "kicked" / "banned" when the host ended it on purpose.
    void onClosed(steam::HSteamNetConnection conn, const char* removal = nullptr) {
        if (const auto j = findJoining(conn); j != joining_.end()) {
            joining_.erase(j);
            return;
        }
        const int slot = hub_.slotOf(conn);
        const bool wasPeer = slot >= 0;
        if (!wasPeer && (role_ != Role::Client || conn != hostConn_)) {
            return;
        }
        // A guest's only connection is the host (slot 0), also when it never got as far as the hub.
        std::string event = peerEvent("peer_disconnected", wasPeer ? slot : 0,
                                      wasPeer ? hub_.peer(static_cast<std::size_t>(slot))->steamId : hostId_);
        hub_.removePeer(conn);
        event += std::string(R"(,"connected":)") + (hub_.count() != 0 ? "true" : "false");
        emit(event + (removal ? std::string(R"(,"reason":")") + removal + "\"}" : std::string("}")));
        // A guest has no reconnect: without leaving, its UI would show "Joining..." forever. A host's room stays open.
        if (role_ == Role::Client) {
            const bool mismatch = versionMismatch_;
            versionMismatch_ = false;
            hostConn_ = 0;
            leave();
            emit(R"({"event":"left"})");
            const char* err = removal != nullptr ? removal
                              : mismatch         ? "version_mismatch"
                              : wasPeer          ? "connection_lost"
                                                 : "connect_failed";
            emitError(err);
        } else {
            updateRichPresence();
            sendPlayerList();
        }
    }

    // Connections the hub or the host gave up on; closed here, outside the hub's own loops.
    void closeDropped() {
        while (!dropped_.empty()) {
            const auto [conn, why] = dropped_.back();
            dropped_.pop_back();
            diagLog(std::string("steam: closing a connection: ") + why);
            versionMismatch_ = std::strcmp(why, "mod version mismatch") == 0;
            const int reason = std::strcmp(why, kWhyKicked) == 0              ? steam::kEndReasonKicked
                               : std::strcmp(why, kWhyBanned) == 0            ? steam::kEndReasonBanned
                               : std::strcmp(why, "mod version mismatch") == 0 ? steam::kEndReasonVersionMismatch
                                                                              : steam::kEndReasonAppGeneric;
            api_.CloseConnection(api_.sockets, conn, reason, why, true);
            onClosed(conn, removalOf(reason));
        }
    }

    // ---- packets ----------------------------------------------------------------------------
    void receive() {
        // While the game is not reading, messages are left in Steam's own receive queue.
        if (!g_incoming.flush()) {
            return;
        }
        for (std::size_t slot = 0; slot < kMaxPlayers; ++slot) {
            const PeerHub::Peer* p = hub_.peer(slot);
            if (p == nullptr) {
                continue;
            }
            const steam::HSteamNetConnection conn = p->conn;
            std::array<steam::SteamNetworkingMessage*, 64> msgs{};
            const int count = api_.ReceiveMessagesOnConnection(api_.sockets, conn, msgs.data(), static_cast<int>(msgs.size()));
            for (int i = 0; i < count; ++i) {
                const auto* m = msgs[static_cast<std::size_t>(i)];
                if (m->size > 0) {
                    hub_.receive(conn, static_cast<const std::uint8_t*>(m->data), static_cast<std::size_t>(m->size));
                }
                api_.ReleaseMessage(msgs[static_cast<std::size_t>(i)]);
            }
        }
        closeDropped();
    }

    void drainOutgoing() {
        while (auto msg = g_OutgoingQueue.pop()) {
            if (msg->kind == MsgKind::Json) {
                handleCommand(std::string_view(reinterpret_cast<const char*>(msg->data.data()), msg->data.size()));
            } else if (ready_ && hub_.count() != 0) {
                hub_.sendLocal(std::move(msg->data), msg->to);
            }
            // No peer yet: local actions are simply dropped.
        }
    }

    // Per connection, every 30 s: the numbers docs/four_player/step_5_speed.md asks for.
    void logTraffic() {
        for (std::size_t slot = 0; slot < kMaxPlayers; ++slot) {
            const PeerHub::Peer* p = hub_.peer(slot);
            const std::uint64_t sent = p != nullptr ? p->sentBytes : 0;
            if (p != nullptr) {
                const std::uint64_t from = trafficBase_[slot] <= sent ? trafficBase_[slot] : 0; // a new owner starts at 0
                diagLog("net: slot " + std::to_string(slot) + " sent " + std::to_string((sent - from) / 1024) +
                        " KB in 30 s, waiting " + std::to_string(p->backlogBytes / 1024) + " KB");
            }
            trafficBase_[slot] = sent;
        }
    }

    // True while a connection loses over 30 % of its packets in either direction (NET-09: friends freeze or vanish).
    bool anyWeakLink() {
        if (api_.GetConnectionRealTimeStatus == nullptr) {
            return false;
        }
        const auto weak = [](float quality) { return quality >= 0.0f && quality < 0.7f; }; // -1 = not measured yet
        for (std::size_t slot = 0; slot < kMaxPlayers; ++slot) {
            const PeerHub::Peer* p = hub_.peer(slot);
            steam::RealTimeStatus rt{};
            if (p != nullptr &&
                api_.GetConnectionRealTimeStatus(api_.sockets, p->conn, &rt, 0, nullptr) == steam::kResultOK &&
                (weak(rt.qualityLocal) || weak(rt.qualityRemote))) {
                return true;
            }
        }
        return false;
    }

    // Per connection, every second: lets a waiting zoo save use more than Steam's default 256 KB/s (send_rate.hpp).
    void tuneSendRates(Clock::time_point now) {
        for (std::size_t slot = 0; slot < kMaxPlayers; ++slot) {
            const PeerHub::Peer* p = hub_.peer(slot);
            RateSlot& r = rates_[slot];
            if (p == nullptr) {
                r = {};
                continue;
            }
            if (r.conn != p->conn) {
                r = {};
                r.conn = p->conn;
            }
            steam::RealTimeStatus rt{};
            if (api_.networkingUtils == nullptr || api_.SetConnectionConfigValueInt32 == nullptr ||
                api_.GetConnectionRealTimeStatus == nullptr ||
                api_.GetConnectionRealTimeStatus(api_.sockets, p->conn, &rt, 0, nullptr) != steam::kResultOK) {
                continue;
            }
            const double seconds = std::chrono::duration<double>(now.time_since_epoch()).count();
            const std::int32_t rate = r.control.update(seconds, p->sentBytes, rt.pendingReliable, rt.unackedReliable, rt.ping);
            if (rate == r.applied) {
                continue;
            }
            // The limits must never cross: the upper one goes first on the way up, the lower one on the way down.
            const bool up = rate > r.applied;
            const bool first = api_.SetConnectionConfigValueInt32(
                api_.networkingUtils, p->conn, up ? steam::kConfigSendRateMax : steam::kConfigSendRateMin, rate);
            const bool second = api_.SetConnectionConfigValueInt32(
                api_.networkingUtils, p->conn, up ? steam::kConfigSendRateMin : steam::kConfigSendRateMax, rate);
            diagLog("net: slot " + std::to_string(slot) + " send rate " + std::to_string(r.applied / 1024) + " -> " +
                    std::to_string(rate / 1024) + " KB/s, ping " + std::to_string(rt.ping) + " ms" +
                    (first && second ? "" : " (refused by Steam)"));
            r.applied = rate;
        }
    }

    // Per connection, every 10 s: tells packet loss, a full send queue and a relay change apart when one player stops
    // seeing another (NET-09, report #14: the guest lost the host for ~40 s out of every 76 s).
    void logLinks() {
        for (std::size_t slot = 0; slot < kMaxPlayers; ++slot) {
            const PeerHub::Peer* p = hub_.peer(slot);
            steam::RealTimeStatus rt{};
            if (p == nullptr || api_.GetConnectionRealTimeStatus == nullptr ||
                api_.GetConnectionRealTimeStatus(api_.sockets, p->conn, &rt, 0, nullptr) != steam::kResultOK) {
                continue;
            }
            std::string relay = "?";
            steam::SteamNetConnectionInfo info{};
            if (api_.GetConnectionInfo != nullptr && api_.GetConnectionInfo(api_.sockets, p->conn, &info)) {
                relay = popName(info.popRelay) + ">" + popName(info.popRemote);
            }
            char text[256];
            std::snprintf(text, sizeof(text),
                          "net: slot %zu link ping %d ms, arrives here %.0f%% there %.0f%%, in %.0f out %.0f packets/s, "
                          "unacked %d KB, queued %d KB %lld ms, relay ",
                          slot, rt.ping, rt.qualityLocal * 100.0, rt.qualityRemote * 100.0, rt.inPackets, rt.outPackets,
                          rt.unackedReliable / 1024, (rt.pendingReliable + rt.pendingUnreliable) / 1024,
                          static_cast<long long>(rt.queueUsec / 1000));
            diagLog(text + relay);
        }
    }

    SendResult sendRaw(steam::HSteamNetConnection conn, const std::uint8_t* data, std::uint32_t size, bool reliable) {
        const std::int32_t result = api_.SendMessageToConnection(
            api_.sockets, conn, data, size, reliable ? steam::kSendReliable : steam::kSendUnreliableNoNagle, nullptr);
        if (result == steam::kResultLimitExceeded) {
            return SendResult::Full;
        }
        if (result != steam::kResultOK) {
            debugLog("SendMessageToConnection failed");
        }
        return result == steam::kResultOK ? SendResult::Ok : SendResult::Failed;
    }

    void deliverToGame(PacketType type, std::uint8_t sender, const std::uint8_t* body, std::uint32_t size) {
        NetMessage msg{MsgKind::Packet, std::vector<std::uint8_t>(1 + size), sender};
        msg.data[0] = static_cast<std::uint8_t>(type);
        if (size != 0) {
            std::memcpy(msg.data.data() + 1, body, size);
        }
        g_incoming.push(std::move(msg));
    }

    steam::Api api_;
    bool ready_ = false;
    bool inviteCallbacksRegistered_ = false;
    Clock::time_point nextResolve_{};
    Clock::time_point nextUnreliableFlush_{};
    Clock::time_point nextTraffic_{};
    Clock::time_point nextLink_{};
    Clock::time_point nextClock_{};
    Clock::time_point nextRate_{};
    struct RateSlot {
        steam::HSteamNetConnection conn = 0;
        std::int32_t applied = SendRate::kBase;
        SendRate control;
    };
    std::array<RateSlot, kMaxPlayers> rates_{};
    std::array<std::uint64_t, kMaxPlayers> trafficBase_{};
    Role role_ = Role::None;
    Pending pending_ = Pending::None;
    steam::SteamAPICall_t call_ = 0;
    std::uint64_t lobby_ = 0;
    std::uint64_t pendingJoinLobby_ = 0;
    std::uint64_t hostId_ = 0; // client: the lobby owner
    std::int32_t lobbyType_ = steam::kLobbyTypeFriendsOnly;
    LobbyLivenessTracker lobbyLiveness_;
    std::unordered_set<std::uint64_t> avatarsSent_;
    steam::HSteamListenSocket listen_ = 0;
    steam::HSteamNetConnection hostConn_ = 0; // client: the connection to the host, also before it is up
    std::vector<Joining> joining_;
    std::vector<std::pair<steam::HSteamNetConnection, const char*>> dropped_;
    bool versionMismatch_ = false;
    CoopPrefs prefs_; // the host's bans, builders and streamer mode, loaded once
    PeerHub hub_{{
        [this](PeerHub::Conn conn, const std::uint8_t* data, std::uint32_t size, bool reliable) {
            return sendRaw(conn, data, size, reliable);
        },
        [this](PacketType type, std::uint8_t sender, const std::uint8_t* body, std::uint32_t size) {
            deliverToGame(type, sender, body, size);
        },
        [this](PeerHub::Conn conn, const char* why) { dropped_.push_back({conn, why}); },
    }};
};

void stepSessionFromMainThread() {
    if (g_session != nullptr) {
        g_session->step();
    }
}

void shutdownSessionFromMainThread() {
    if (g_session != nullptr) {
        g_session->onProcessShutdown();
    } else {
        g_gameQuitting.store(true, std::memory_order_release);
        markCleanExit();
    }
}

} // namespace

bool gameQuitting() { return g_gameQuitting.load(std::memory_order_acquire); }
bool steamMainLoopStarted() { return g_mainLoopStarted.load(std::memory_order_acquire); }
void markProcessDetaching() { g_gameQuitting.store(true, std::memory_order_release); }

void startSteamP2P() {
    // Intentionally leaked: the thread lives for the whole process and must never be joined
    // from DllMain (loader lock), nor destroyed while joinable at exit.
    auto* session = new Session();
    g_session = session;
    std::thread([session] { session->run(); }).detach();
}

} // namespace pz2
