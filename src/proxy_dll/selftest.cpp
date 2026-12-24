// Runtime checks for the pure logic in the proxy (run via `ctest` or directly).
#include "bug_report.hpp"
#include "coop_prefs.hpp"
#include "crash_handler.hpp"
#include "diag_rotate.hpp"
#include "file_bridge.hpp"
#include "peer_hub.hpp"
#include "send_rate.hpp"
#include "ipc_bridge.hpp"
#include "lz4_codec.hpp"
#include "mem_bridge.hpp"
#include "spsc_queue.hpp"
#include "steam_p2p.hpp"
#include "update_check.hpp"
#include "ui_overlay.hpp"
#include "vehicle_patch.hpp"

#include <windows.h>
#include <wincodec.h>
#include <wrl/client.h>
#undef small // rpcndr.h (via wincodec.h) defines it as char; the queue tests use it as a name

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <limits>
#include <memory>
#include <thread>

namespace {
int g_failures = 0;

void check(bool ok, const char* what) {
    if (!ok) {
        std::printf("FAIL: %s\n", what);
        ++g_failures;
    }
}
} // namespace

int main(int argc, char** argv) {
    // Offline run of the in-game UI overlay build (tools/test_ui_overlay.py compares it with the Python reference):
    //   pz2coop_selftest --ui-overlay <game dir> <pack UI dir>
    //   pz2coop_selftest --ui-overlay-cached <game dir> <pack UI dir>
    if (argc == 4 &&
        (std::strcmp(argv[1], "--ui-overlay") == 0 || std::strcmp(argv[1], "--ui-overlay-cached") == 0)) {
        const bool useCache = std::strcmp(argv[1], "--ui-overlay-cached") == 0;
        std::string error;
        const bool ok = pz2::buildUiOverlay(argv[2], argv[3], useCache, error);
        std::printf("ui overlay: %s %s\n", ok ? "ok" : "FAILED", error.c_str());
        return ok ? 0 : 1;
    }
    // Room codes round-trip and reject garbage.
    for (const std::uint64_t id : {0x0186000000000000ULL, 0x0186000012345678ULL, 0x01860000FFFFFFFFULL}) {
        const std::string code = pz2::encodeRoomCode(id);
        check(code.size() == 6, "room code is 6 chars");
        check(pz2::decodeRoomCode(code) == id, "room code round-trips");
        check(pz2::decodeRoomCode("PZ-" + code) == id, "PZ- prefix accepted");
    }
    check(pz2::encodeRoomCode(0x0110000100000001ULL).empty(), "non-lobby SteamID rejected");
    check(!pz2::decodeRoomCode("zzzzzz"), "value above 32 bits rejected");
    check(!pz2::decodeRoomCode("abc"), "short code rejected");
    check(!pz2::decodeRoomCode("ab$def"), "non-Base62 char rejected");

    // Send rate of a joining player's zoo transfer, against a simulated line of `line` bytes per second.
    {
        struct Result {
            int seconds;
            std::int32_t top;
            std::int32_t last;
        };
        const auto transfer = [](double line, double bytes, bool pingClimbs) {
            pz2::SendRate control;
            control.update(0.0, 0, 0, 0, 300);
            double confirmed = 0.0;
            std::int32_t rate = pz2::SendRate::kBase;
            Result r{0, rate, rate};
            while (confirmed < bytes && r.seconds < 600) {
                ++r.seconds;
                confirmed = std::min(bytes, confirmed + std::min<double>(rate, line));
                const double left = bytes - confirmed;
                const int ping = pingClimbs && rate > line ? 900 : 300;
                rate = control.update(r.seconds, static_cast<std::uint64_t>(confirmed + std::min(left, 500000.0)),
                                      static_cast<std::int64_t>(std::min(left, 500000.0)), 0, ping);
                r.top = std::max(r.top, rate);
            }
            r.last = control.update(r.seconds + 1, static_cast<std::uint64_t>(bytes), 0, 0, 300);
            return r;
        };
        const Result fast = transfer(5e6, 15e6, false);
        check(fast.top == pz2::SendRate::kMax && fast.seconds < 25, "a good line sends a 15 MB zoo in under 25 s (was 57)");
        check(fast.last == pz2::SendRate::kBase, "Steam's default rate returns after the transfer");
        const Result slow = transfer(150e3, 3e6, false);
        check(slow.top == pz2::SendRate::kBase, "a line slower than the default is never pushed");
        const Result middle = transfer(500e3, 15e6, true);
        check(middle.top < 900 * 1024 && middle.seconds < 57, "a climbing ping stops the growth, still faster than before");
        pz2::SendRate live;
        std::int32_t rate = 0;
        for (int i = 0; i < 100; ++i) {
            rate = std::max(rate, live.update(i, static_cast<std::uint64_t>(i) * 40000, 5000, 3000, 300));
        }
        check(rate == pz2::SendRate::kBase, "normal play keeps Steam's default rate");
    }

    // Ban list and streamer mode: survive a save, odd lines never become a ban.
    {
        pz2::CoopPrefs prefs;
        check(prefs.ban(76561197960265728ULL, "Sam the\nban 5 builder") && prefs.ban(7, "") && prefs.ban(7, "again"), "ban");
        check(!prefs.ban(0, "nobody") && prefs.bans.size() == 2, "no id or a repeat adds no ban");
        prefs.streamer = prefs.hudCode = true;
        pz2::CoopPrefs back = pz2::CoopPrefs::parse(prefs.serialize());
        check(back.bans.size() == 2 && back.isBanned(76561197960265728ULL) && back.bans[0].name == "Sam the ban 5 builder" &&
                  back.isBanned(7) && !back.isBanned(5) && back.streamer && back.hudCode,
              "prefs round-trip; a name cannot add a ban");
        check(back.unban(7) && !back.unban(7) && !back.isBanned(7), "unban");
        back = pz2::CoopPrefs::parse("ban\nban \nban x y\nban 12x y\nban 99999999999999999999 z\nnope\r\nstreamer\r\nban 8 Z\r\n");
        check(back.bans.size() == 1 && back.bans[0].id == 8 && back.bans[0].name == "Z" && back.streamer && !back.hudCode,
              "bad prefs lines ignored, CRLF accepted");
        for (std::uint64_t i = 100; back.bans.size() < pz2::CoopPrefs::kMaxBans; ++i) {
            back.ban(i, "n");
        }
        check(!back.ban(5, "late") && back.ban(8, "known"), "full ban list refuses new bans");

        // P2-2: the host's "hide name tags for everyone" switch survives a save; off by default.
        pz2::CoopPrefs tags;
        check(!tags.hostHideTags && tags.setOption("host_hide_tags", "1") && pz2::CoopPrefs::parse(tags.serialize()).hostHideTags &&
                  !pz2::CoopPrefs::parse(pz2::CoopPrefs().serialize()).hostHideTags,
              "host_hide_tags round-trip");
        check(!tags.guestDrive && tags.setOption("guest_drive", "1") && pz2::CoopPrefs::parse(tags.serialize()).guestDrive &&
                  !pz2::CoopPrefs::parse(pz2::CoopPrefs().serialize()).guestDrive,
              "guest_drive round-trip");
        using pz2::PacketType;
        check(!pz2::mayGuestSend(pz2::PeerRole::Viewer, PacketType::VEHICLE_POSE_20HZ) &&
                  pz2::mayGuestSend(pz2::PeerRole::Viewer, PacketType::VEHICLE_POSE_20HZ, true) &&
                  !pz2::mayGuestSend(pz2::PeerRole::Viewer, PacketType::ACTION_PLACE_OBJECT, true),
              "VEH-14: a driving guest may send its car pose, still no edits");

        // FEAT-01: host-controlled on-foot step height (20..100 cm, default 32 cm) persists, clamps, and resets cleanly.
        pz2::CoopPrefs step;
        check(step.stepHeightCm == 32 && step.serialize().find("step_height") == std::string::npos, "step_height defaults to 32 cm");
        check(step.setOption("step_height", "64") && step.stepHeightCm == 64, "step_height accepts valid cm");
        check(pz2::CoopPrefs::parse(step.serialize()).stepHeightCm == 64, "step_height round-trips through prefs");
        check(step.setOption("step_height", "5") && step.stepHeightCm == 20, "step_height clamps low to 20 cm");
        check(step.setOption("step_height", "999") && step.stepHeightCm == 100, "step_height clamps high to 100 cm");
        check(!step.setOption("step_height", "abc") && step.stepHeightCm == 100, "step_height rejects non-integer");
        step.resetSettings();
        check(step.stepHeightCm == 32, "resetSettings restores step_height to 32 cm");

        // FEAT-03: host-controlled jump gravity (25..200 %, default 100 %).
        pz2::CoopPrefs jump;
        check(jump.jumpGravityPct == 100 && jump.serialize().find("jump_gravity") == std::string::npos, "jump_gravity defaults to 100 %");
        check(jump.setOption("jump_gravity", "50") && jump.jumpGravityPct == 50, "jump_gravity accepts valid percent");
        check(pz2::CoopPrefs::parse(jump.serialize()).jumpGravityPct == 50, "jump_gravity round-trips through prefs");
        check(jump.setOption("jump_gravity", "0") && jump.jumpGravityPct == 25, "jump_gravity clamps low to 25 %");
        check(jump.setOption("jump_gravity", "999") && jump.jumpGravityPct == 200, "jump_gravity clamps high to 200 %");
        check(!jump.setOption("jump_gravity", "abc") && jump.jumpGravityPct == 200, "jump_gravity rejects non-integer");
        jump.resetSettings();
        check(jump.jumpGravityPct == 100, "resetSettings restores jump_gravity to 100 %");

        // Role on joining: explicit builder/viewer overrides persist across reload and override defaultRole (NET-04).
        pz2::CoopPrefs roles;
        check(!roles.joinsAsBuilder(5, false) && roles.joinsAsBuilder(5, true), "strangers join as guests, friends as builders");
        check(roles.setBuilder(5, true) && !roles.setBuilder(5, true) && !roles.setBuilder(0, true) && !roles.setBuilder(0, false),
              "only a new choice changes the builders");
        check(roles.setBuilder(6, false) && !roles.setBuilder(6, false), "demoting records an explicit viewer override once");
        roles.ban(5, "x");
        roles = pz2::CoopPrefs::parse(roles.serialize());
        check(roles.joinsAsBuilder(5, false) && !roles.joinsAsBuilder(6, false) && !roles.joinsAsBuilder(6, true) && roles.isBanned(5),
              "builders and demoted viewers survive a save");
        // NET-04 lifecycle: promote -> demote -> reload prefs -> Steam friend rejoin stays viewer -> re-promote returns to builder.
        check(roles.setBuilder(5, false), "demoting a promoted player changes prefs");
        roles = pz2::CoopPrefs::parse(roles.serialize());
        check(!roles.joinsAsBuilder(5, false) && !roles.joinsAsBuilder(5, true),
              "NET-04: demoted Steam friend stays viewer after prefs reload under friends_builder");
        roles.setOption("default_role", "all_builder");
        check(!roles.joinsAsBuilder(5, true) && roles.joinsAsBuilder(99, false),
              "NET-04: explicit viewer override also beats all_builder");
        roles.setOption("default_role", "friends_builder");
        check(roles.setBuilder(5, true), "NET-04: re-promoting demoted player changes prefs");
        roles = pz2::CoopPrefs::parse(roles.serialize());
        check(roles.joinsAsBuilder(5, true) && roles.joinsAsBuilder(5, false) && !roles.isDemoted(5),
              "NET-04: re-promoted player rejoins as builder and clears viewer override");
        roles = pz2::CoopPrefs::parse(
            "builder\nbuilder \nbuilder 0\nbuilder 7x\nbuilder 7 x\nban 8 builder 9\nbuilder 10\r\n"
            "viewer\nviewer \nviewer 0\nviewer 11x\nviewer 11 x\nviewer 12\r\n");
        check(roles.builders == std::vector<std::uint64_t>{10} && roles.viewers == std::vector<std::uint64_t>{12} && roles.bans.size() == 1,
              "bad builder and viewer lines ignored");
    }

    // RFC 6455 section 1.3 example.
    check(pz2::websocketAcceptKey("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "websocket accept key");

    check(pz2::jsonGetString(R"({"cmd" : "join", "code":"PZ-abc123"})", "code") == "PZ-abc123", "json string field");
    check(pz2::jsonGetString(R"({"cmd":"host"})", "code").empty(), "json missing field");
    check(pz2::parseLatestVersion(R"({"version": "0.5.2-beta.1"})") == "0.5.2-beta.1", "update manifest version");
    check(pz2::parseLatestVersion(R"({"version":"0.5<script>"})").empty(), "update manifest rejects odd chars");
    check(pz2::parseLatestVersion("<html>404</html>").empty(), "update manifest rejects non-json");
    check(pz2::jsonQuote("Sam") == "\"Sam\"", "jsonQuote plain");
    check(pz2::jsonQuote("a\"b\\c\n") == "\"a\\\"b\\\\c \"", "jsonQuote escapes quote, backslash, control");
    check(pz2::jsonQuote(nullptr) == "\"\"", "jsonQuote null");
    {
        const auto b64 = [](const char* text) {
            return pz2::base64Encode(reinterpret_cast<const std::uint8_t*>(text), std::strlen(text));
        };
        check(b64("") == "" && b64("f") == "Zg==" && b64("fo") == "Zm8=" && b64("foo") == "Zm9v" &&
                  b64("foobar") == "Zm9vYmFy",
              "base64 RFC 4648 vectors");
        const std::uint8_t high[3] = {0xFF, 0xFE, 0xFD};
        check(pz2::base64Encode(high, 3) == "//79", "base64 high bytes");
    }
    {
        const std::string eAcute = "\xC3\xA9";
        const std::string straddle = std::string(63, 'x') + eAcute + "y"; // 2-byte char starts at byte 63
        check(pz2::jsonQuote(straddle.c_str()) == "\"" + std::string(63, 'x') + eAcute + "\"",
              "jsonQuote keeps a character that starts before the cap");
        const std::string after = std::string(64, 'x') + eAcute;
        check(pz2::jsonQuote(after.c_str()) == "\"" + std::string(64, 'x') + "\"", "jsonQuote cuts at the cap");
    }

    // A whole lobby in memory: one host, three guests, each guest connected to the host only.
    {
        struct Got {
            pz2::PacketType type;
            int sender;
            std::string body;
        };
        struct Node {
            std::vector<Got> got;
            std::vector<std::pair<std::uint32_t, std::string>> dropped;
            std::vector<std::vector<std::uint8_t>> wire; // frames sent by this node, for op/sender checks
            bool full = false;
            std::unique_ptr<pz2::PeerHub> hub;
        };
        Node host;
        std::array<Node, 3> guests;
        const auto deliverTo = [](Node& n) {
            return [&n](pz2::PacketType t, std::uint8_t s, const std::uint8_t* b, std::uint32_t size) {
                n.got.push_back({t, s, std::string(reinterpret_cast<const char*>(b), size)});
            };
        };
        const auto dropFrom = [](Node& n) {
            return [&n](std::uint32_t c, const char* why) { n.dropped.push_back({c, why}); };
        };
        // Connection 100 + i is guest i seen from the host; every guest sees the host as connection 1.
        host.hub = std::make_unique<pz2::PeerHub>(pz2::PeerHub::Callbacks{
            [&](std::uint32_t c, const std::uint8_t* d, std::uint32_t size, bool) {
                Node& g = guests[c - 100];
                if (g.full) {
                    return pz2::SendResult::Full;
                }
                host.wire.emplace_back(d, d + size);
                if (g.hub) {
                    g.hub->receive(1, d, size);
                }
                return pz2::SendResult::Ok;
            },
            deliverTo(host), dropFrom(host)});
        host.hub->reset(true);
        for (std::size_t i = 0; i < guests.size(); ++i) {
            Node& g = guests[i];
            g.hub = std::make_unique<pz2::PeerHub>(pz2::PeerHub::Callbacks{
                [&host, i](std::uint32_t, const std::uint8_t* d, std::uint32_t size, bool) {
                    host.hub->receive(100 + static_cast<std::uint32_t>(i), d, size);
                    return pz2::SendResult::Ok;
                },
                deliverTo(g), dropFrom(g)});
            g.hub->reset(false);
            check(g.hub->addPeer(1, 900) == 0, "a guest's only peer is the host in slot 0");
            check(host.hub->addPeer(100 + static_cast<std::uint32_t>(i), 1000 + i) == static_cast<int>(i) + 1, "guest slot");
        }
        check(host.hub->addPeer(200, 1, 4) == -1, "lobby limit refuses a fifth player");
        const auto bytes = [](pz2::PacketType t, std::string_view body) {
            std::vector<std::uint8_t> v{static_cast<std::uint8_t>(t)};
            v.insert(v.end(), body.begin(), body.end());
            return v;
        };
        const auto clear = [&] {
            host.got.clear();
            host.wire.clear();
            host.dropped.clear();
            for (Node& g : guests) {
                g.got.clear();
                g.dropped.clear();
            }
        };
        const auto headerOf = [](const std::vector<std::uint8_t>& f) {
            pz2::PacketHeader h{};
            std::memcpy(&h, f.data(), sizeof(h));
            return h;
        };
        using T = pz2::PacketType;

        // A builder's edit reaches the host and the other guests, stamped with its slot, not the sender itself.
        guests[0].hub->sendLocal(bytes(T::ACTION_PLACE_OBJECT, "{\"a\":1}"));
        check(host.got.size() == 1 && host.got[0].sender == 1 && host.got[0].body == "{\"a\":1}", "host gets the edit");
        check(guests[0].got.empty() && guests[1].got.size() == 1 && guests[2].got.size() == 1 && guests[1].got[0].sender == 1 &&
                  guests[2].got[0].body == "{\"a\":1}",
              "edit relayed to the other guests only");
        check(headerOf(host.wire[0]).op == 1 && headerOf(host.wire[1]).op == 1, "one edit has one place in the order");
        host.hub->sendLocal(bytes(T::ACTION_DELETE_SPATIAL, "{}"));
        check(headerOf(host.wire.back()).op == 2 && headerOf(host.wire.back()).sender == 0, "host edit is next in the order");
        clear();

        // A big edit survives relaying (compressed once on each hop).
        const std::string big(100 * 1024, 'B');
        guests[1].hub->sendLocal(bytes(T::ACTION_PATH_STAMP, big));
        check(host.got.size() == 1 && guests[0].got.size() == 1 && guests[0].got[0].body == big, "compressed edit relayed intact");
        clear();

        // Forged frames: a guest claiming to be the host, and host-only types from a guest.
        const auto forge = [](T type, std::uint8_t sender, std::uint8_t version, std::uint32_t seq) {
            pz2::PacketHeader h{};
            h.magic = pz2::kPacketMagic;
            h.version = version;
            h.type = type;
            h.sequence = seq;
            h.payload_size = 2;
            h.op = 77;
            h.sender = sender;
            std::vector<std::uint8_t> f(sizeof(h) + 2);
            std::memcpy(f.data(), &h, sizeof(h));
            f[sizeof(h)] = '{';
            f[sizeof(h) + 1] = '}';
            return f;
        };
        auto f = forge(T::PRESENCE_AVATAR, 0, pz2::kProtocolVersion, 1);
        host.hub->receive(100, f.data(), f.size());
        check(host.got.size() == 1 && host.got[0].sender == 1 && guests[1].got.size() == 1 && guests[1].got[0].sender == 1,
              "a guest cannot pose as the host");
        clear();
        for (const T t : {T::SAVE_CHUNK_DATA, T::SAVE_LOAD_COMMIT, T::SAVE_BEGIN, T::PLAYER_LIST, T::LEDGER_SYNC_1HZ, T::ANIMAL_WAYPOINT_10HZ}) {
            f = forge(t, 0, pz2::kProtocolVersion, 1);
            host.hub->receive(100, f.data(), f.size());
            guests[0].hub->sendLocal(bytes(t, "{}"));
        }
        check(host.got.empty() && guests[1].got.empty(), "host-only types from a guest are refused");
        f = forge(T::PLAYER_LIST, 2, pz2::kProtocolVersion, 1);
        guests[0].hub->receive(1, f.data(), f.size());
        f = forge(T::PRESENCE_AVATAR, 200, pz2::kProtocolVersion, 1);
        guests[0].hub->receive(1, f.data(), f.size());
        check(guests[0].got.empty(), "a guest refuses host-only types of another player and slots out of range");
        host.hub->receive(555, f.data(), f.size());
        check(host.got.empty(), "unknown connection ignored");
        for (std::size_t n = 0; n < f.size(); ++n) {
            host.hub->receive(100, f.data(), n);
        }
        check(host.got.empty(), "truncated frames ignored");

        // Viewer: may be seen and emote, may not build; takes effect at once and is per guest.
        check(host.hub->setRole(2, pz2::PeerRole::Viewer) && !host.hub->setRole(0, pz2::PeerRole::Viewer) &&
                  !host.hub->setRole(9, pz2::PeerRole::Viewer) && !guests[0].hub->setRole(0, pz2::PeerRole::Viewer),
              "only the host sets roles of connected guests");
        for (const T t : {T::ACTION_PLACE_OBJECT, T::ACTION_DELETE_SPATIAL, T::ACTION_PATH_STAMP, T::ACTION_TERRAIN_STROKE,
                          T::ACTION_ANIMAL_EVENT, T::VEHICLE_POSE_20HZ}) {
            guests[1].hub->sendLocal(bytes(t, "{}"));
        }
        guests[1].hub->flushUnreliable();
        check(host.got.empty() && guests[0].got.empty() && guests[2].got.empty(), "a viewer cannot edit or drive");
        guests[1].hub->sendLocal(bytes(T::PRESENCE_AVATAR, "{}"));
        check(host.got.size() == 1 && guests[0].got.size() == 1, "a viewer is still seen");
        guests[0].hub->sendLocal(bytes(T::ACTION_PLACE_OBJECT, "{}"));
        check(host.got.size() == 2 && guests[1].got.size() == 1, "builders still build, viewers still receive");
        host.hub->setRole(2, pz2::PeerRole::Builder);
        clear();

        // Builder cap: promoting past maxBuilders swaps out the lowest-slot builder; maxBuilders=0 refuses promotion.
        check(host.hub->builderCount() == 3, "all three guests start as builders");
        check(!host.hub->setRole(2, pz2::PeerRole::Builder, 0), "maxBuilders=0 refuses promotion");
        check(host.hub->setRole(1, pz2::PeerRole::Viewer) && host.hub->setRole(2, pz2::PeerRole::Viewer) &&
                  host.hub->setRole(3, pz2::PeerRole::Viewer) && host.hub->builderCount() == 0,
              "demoting all guests leaves zero remote builders");
        check(host.hub->setRole(1, pz2::PeerRole::Builder, 1) && host.hub->builderCount() == 1 &&
                  host.hub->peer(1)->role == pz2::PeerRole::Builder,
              "first promotion fills single builder slot");
        check(host.hub->setRole(2, pz2::PeerRole::Builder, 1) && host.hub->builderCount() == 1 &&
                  host.hub->peer(1)->role == pz2::PeerRole::Viewer && host.hub->peer(2)->role == pz2::PeerRole::Builder,
              "promoting second guest with maxBuilders=1 demotes first builder");
        host.hub->setRole(1, pz2::PeerRole::Builder);
        host.hub->setRole(3, pz2::PeerRole::Builder);
        clear();

        // 16-player lobby (host + 3 remote builders = 4 builders + 12 guests): verifies full capacity,
        // builder cap swap at maxBuilders=3, guest edit blocking, and high-slot (slot 15) save masks.
        {
            std::vector<Node> remotes(15);
            Node bigHost;
            bigHost.hub = std::make_unique<pz2::PeerHub>(pz2::PeerHub::Callbacks{
                [&](pz2::PeerHub::Conn c, const std::uint8_t* d, std::uint32_t size, bool) {
                    remotes[c - 200].hub->receive(1, d, size);
                    return pz2::SendResult::Ok;
                },
                [&](T t, std::uint8_t sender, const std::uint8_t* body, std::uint32_t size) {
                    bigHost.got.push_back({t, sender, std::string(reinterpret_cast<const char*>(body), size)});
                },
                [&](pz2::PeerHub::Conn c, const char* why) { bigHost.dropped.push_back({c, why}); },
            });
            bigHost.hub->reset(true);
            for (std::size_t i = 0; i < 15; ++i) {
                remotes[i].hub = std::make_unique<pz2::PeerHub>(pz2::PeerHub::Callbacks{
                    [&, i](pz2::PeerHub::Conn, const std::uint8_t* d, std::uint32_t size, bool) {
                        bigHost.hub->receive(200 + static_cast<std::uint32_t>(i), d, size);
                        return pz2::SendResult::Ok;
                    },
                    [&, i](T t, std::uint8_t sender, const std::uint8_t* body, std::uint32_t size) {
                        remotes[i].got.push_back({t, sender, std::string(reinterpret_cast<const char*>(body), size)});
                    },
                    [&, i](pz2::PeerHub::Conn c, const char* why) { remotes[i].dropped.push_back({c, why}); },
                });
                remotes[i].hub->reset(false);
                check(bigHost.hub->addPeer(200 + static_cast<std::uint32_t>(i), 2000 + i, 16) == static_cast<int>(i) + 1,
                      "16p: remote peer gets slot 1..15");
                check(remotes[i].hub->addPeer(1, 2999) == 0, "16p: remote sees host in slot 0");
                // First 3 remote peers (slots 1..3) are builders; slots 4..15 (12 players) are guests/viewers.
                const auto role = i < 3 ? pz2::PeerRole::Builder : pz2::PeerRole::Viewer;
                check(bigHost.hub->setRole(i + 1, role, 3), "16p: assign 3 builders + 12 guests");
            }
            check(bigHost.hub->addPeer(299, 2999, 16) == -1, "16p: 17th player rejected as full");
            check(bigHost.hub->count() == 15 && bigHost.hub->builderCount() == 3, "16p: 15 remotes, 3 remote builders");

            // All 3 remote builders place objects; host + all 14 other remotes (including all 12 guests) receive them.
            for (std::size_t b = 0; b < 3; ++b) {
                remotes[b].hub->sendLocal(bytes(T::ACTION_PLACE_OBJECT, R"({"b":)" + std::to_string(b + 1) + "}"));
            }
            check(bigHost.got.size() == 3, "16p: host received all 3 builder edits");
            check(remotes[14].got.size() == 3 && remotes[14].got[2].sender == 3,
                  "16p: slot 15 guest received all 3 builder edits");
            check(remotes[0].got.size() == 2, "16p: builder 1 received the other 2 builders' edits");

            // Slot 15 guest tries to build (refused) and sends avatar presence (relayed to everyone).
            bigHost.got.clear();
            for (auto& r : remotes) r.got.clear();
            remotes[14].hub->sendLocal(bytes(T::ACTION_PLACE_OBJECT, "{}"));
            check(bigHost.got.empty() && remotes[0].got.empty(), "16p: slot 15 guest cannot build");
            remotes[14].hub->sendLocal(bytes(T::PRESENCE_AVATAR, R"({"k":"action"})"));
            check(bigHost.got.size() == 1 && bigHost.got[0].sender == 15 && remotes[0].got.size() == 1 &&
                      remotes[0].got[0].sender == 15,
                  "16p: slot 15 guest presence relays to host and other peers");

            // Promoting slot 15 guest with maxBuilders=3 swaps out slot 1 (lowest builder).
            check(bigHost.hub->setRole(15, pz2::PeerRole::Builder, 3) && bigHost.hub->builderCount() == 3 &&
                      bigHost.hub->peer(1)->role == pz2::PeerRole::Viewer &&
                      bigHost.hub->peer(15)->role == pz2::PeerRole::Builder,
                  "16p: promoting 4th remote builder swaps lowest-slot builder");

            // Targeted save to slot 15 only (bit 15 = 32768).
            for (auto& r : remotes) r.got.clear();
            bigHost.hub->saveBegin(static_cast<std::uint16_t>(1u << 15));
            bigHost.hub->sendLocal(bytes(T::SAVE_LOAD_COMMIT, "{}"), static_cast<std::uint16_t>(1u << 15));
            check(remotes[14].got.size() == 2 && remotes[13].got.empty() && remotes[0].got.empty(),
                  "16p: targeted save mask reaches slot 15 only");
        }

        // Hello is between two games; poses of two players never hide each other; an old pose is dropped.
        guests[0].hub->sendLocal(bytes(T::HANDSHAKE_HELLO, "{}"));
        check(host.got.size() == 1 && guests[1].got.empty(), "hello is not relayed");
        clear();
        const std::string pose(sizeof(pz2::CursorTransformPayload), 'p');
        guests[0].hub->sendLocal(bytes(T::CURSOR_TRANSFORM_20HZ, "short"));
        guests[0].hub->sendLocal(bytes(T::CURSOR_TRANSFORM_20HZ, pose));
        guests[1].hub->sendLocal(bytes(T::CURSOR_TRANSFORM_20HZ, pose));
        guests[0].hub->flushUnreliable();
        guests[1].hub->flushUnreliable();
        check(host.got.size() == 2 && guests[2].got.size() == 2 && guests[2].got[0].sender == 1 && guests[2].got[1].sender == 2,
              "poses of two guests both arrive");
        const auto stale = host.wire.front();
        guests[1].got.clear();
        guests[1].hub->receive(1, stale.data(), stale.size());
        check(guests[1].got.empty(), "a repeated pose is dropped");
        clear();

        // A guest that stops reading: the others go on, its edits wait in order, its poses are skipped.
        guests[2].full = true;
        for (int i = 0; i < 50; ++i) {
            host.hub->sendLocal(bytes(T::ACTION_PLACE_OBJECT, "{\"n\":" + std::to_string(i) + "}"));
        }
        host.hub->sendLocal(bytes(T::CURSOR_TRANSFORM_20HZ, pose));
        host.hub->flushUnreliable();
        check(guests[0].got.size() == 51 && guests[2].got.empty(), "a slow guest does not hold up the others");
        guests[2].full = false;
        host.hub->flushReliable();
        check(guests[2].got.size() == 50 && guests[2].got[0].body == "{\"n\":0}" && guests[2].got[49].body == "{\"n\":49}",
              "a slow guest catches up in order");
        guests[2].full = true;
        std::string noise(400 * 1024, '\0');
        std::uint32_t rng = 1;
        for (char& c : noise) {
            rng = rng * 1664525u + 1013904223u;
            c = static_cast<char>(rng >> 24);
        }
        clear();
        for (int i = 0; i < 400 && host.dropped.empty(); ++i) {
            host.hub->sendLocal(bytes(T::ACTION_PLACE_OBJECT, noise));
        }
        check(host.dropped.size() == 1 && host.dropped[0].first == 102 && host.dropped[0].second == "too far behind",
              "a guest hopelessly behind is dropped, once");
        host.hub->removePeer(102);
        check(host.hub->count() == 2 && host.hub->addPeer(102, 1002) == 3, "its slot is free again");
        guests[2].full = false;
        clear();

        // A park save alone never counts as being behind.
        host.hub->saveBegin(8);
        guests[2].full = true;
        for (int i = 0; i < 400; ++i) {
            host.hub->sendLocal(bytes(T::SAVE_CHUNK_DATA, noise));
        }
        check(host.dropped.empty(), "a long park save does not drop the guest");
        guests[2].full = false;
        host.hub->flushReliable();
        check(std::count_if(guests[2].got.begin(), guests[2].got.end(),
                            [](const Got& m) { return m.type == T::SAVE_CHUNK_DATA; }) == 400,
              "the whole long save arrives");
        host.hub->sendLocal(bytes(T::SAVE_LOAD_COMMIT, "{}"));
        guests[2].hub->sendLocal(bytes(T::SAVE_LOADING, "{}"));
        clear();

        // B1: a park save meant for one guest, from Lua's line to the wire as drainOutgoing sends it.
        {
            namespace fs = std::filesystem;
            const fs::path dir = fs::temp_directory_path() / "pz2coop_selftest_b1";
            std::error_code ec;
            fs::remove_all(dir, ec);
            pz2::FileBridge bridge;
            check(bridge.open(dir), "b1: bridge opens");
            host.hub->saveBegin(4);
            std::ofstream(dir / "save.bin", std::ios::binary) << "PARK";
            bridge.ingestFromLua("{\"cmd\":\"hello\",\"sid\":\"b1\"}\n2 save.bin {\"to\":4}\n",
                                 [&](bool text, std::string_view d, std::uint16_t to) {
                                     if (!text) {
                                         host.hub->sendLocal(std::vector<std::uint8_t>(d.begin(), d.end()), to);
                                     }
                                 },
                                 pz2::FileBridge::Clock::now());
            host.hub->flushReliable();
            const auto saves = [](const Node& g) {
                return std::count_if(g.got.begin(), g.got.end(), [](const Got& m) { return m.type == T::SAVE_LOAD_COMMIT; });
            };
            check(saves(guests[1]) == 1, "b1: the chosen guest gets the save");
            check(saves(guests[0]) == 0 && saves(guests[2]) == 0, "b1: a save for one guest reaches nobody else");
            for (const char* bad : {R"({})", R"({"to":0})", R"({"to":1})", R"({"to":3})", R"({"to":-2})", R"({"to":2.5})",
                                    R"({"to":65536})", R"({"to":65535})", R"({"to":1e300})", R"({"to":[2]})", R"({"to":"2"})"}) {
                check(pz2::saveRecipients(bad) == 0, "b1: invalid recipients refused");
            }
            check(pz2::saveRecipients(R"({"to":2})") == 2 && pz2::saveRecipients(R"({"to":1024})") == 1024 &&
                      pz2::saveRecipients(R"({"to":32768})") == 32768 && pz2::saveRecipients(R"({"to":65534.0})") == 65534,
                  "b1: valid recipients (slots 1..15)");
            host.hub->saveBegin(2 | 8);
            host.hub->sendLocal(bytes(T::SAVE_LOAD_COMMIT, "{}"), 2 | 8);
            check(saves(guests[0]) == 1 && saves(guests[1]) == 1 && saves(guests[2]) == 1, "b1: one save for two guests");
            for (Node& g : guests) {
                g.hub->sendLocal(bytes(T::SAVE_LOADING, "{}"));
            }
            check(std::count_if(host.got.begin(), host.got.end(), [](const Got& m) { return m.type == T::SAVE_LOADING; }) == 3 &&
                      std::all_of(guests.begin(), guests.end(),
                                  [](const Node& g) {
                                      return std::none_of(g.got.begin(), g.got.end(),
                                                          [](const Got& m) { return m.type == T::SAVE_LOADING; });
                                  }),
                  "fence: SAVE_LOADING forwards to host Lua and is never relayed to guests");
            fs::remove_all(dir, ec);
        }
        clear();

        // Join fence for guest 2 (index 1).
        {
            const auto edit = [&](Node& n, const char* body) { n.hub->sendLocal(bytes(T::ACTION_PLACE_OBJECT, body)); };
            const auto texts = [](const Node& n) {
                std::string out;
                for (const Got& m : n.got) {
                    out += (m.type == T::SAVE_BEGIN ? "B" : m.type == T::SAVE_LOAD_COMMIT ? "C" : "") + m.body + " ";
                }
                return out;
            };
            edit(guests[0], "{1}");
            edit(guests[1], "{2}");
            host.hub->saveBegin(4);
            edit(guests[0], "{3}");
            edit(guests[1], "{4}");
            guests[1].hub->sendLocal(bytes(T::PRESENCE_AVATAR, "{look}"));
            check(texts(host) == "{1} {2} {3} {4} {look} ", "fence: the host's game gets every edit once");
            check(texts(guests[0]) == "{2} {4} {look} " && texts(guests[2]) == "{1} {2} {3} {4} {look} ",
                  "fence: the other guests notice nothing");
            check(texts(guests[1]) == "{1} B{} {3} {4} ", "fence: splits the stream, own edits after it come back, looks do not");
            check(guests[1].got.back().sender == 2, "fence: an own edit that comes back carries the own slot");
            host.hub->sendLocal(bytes(T::SAVE_LOAD_COMMIT, "{}"), 4);
            host.hub->sendLocal(bytes(T::SAVE_LOAD_COMMIT, "{}"), 4);
            check(texts(guests[1]) == "{1} B{} {3} {4} C{} ", "fence: no save packet without a fence of its own");
            edit(guests[1], "{5}");
            guests[1].hub->sendLocal(bytes(T::SAVE_LOADING, "{}"));
            edit(guests[1], "{6}");
            check(texts(guests[1]) == "{1} B{} {3} {4} C{} {5} ", "fence: own edits come back until the guest loads");
            clear();

            // A second save begins before the guest says that it loads the first one.
            host.hub->saveBegin(4);
            host.hub->sendLocal(bytes(T::SAVE_LOAD_COMMIT, "{}"), 4);
            host.hub->saveBegin(4);
            guests[1].hub->sendLocal(bytes(T::SAVE_LOADING, "{}"));
            edit(guests[1], "{7}");
            check(texts(guests[1]) == "B{} C{} B{} {7} ", "fence: still on for the second save");
            host.hub->saveFail(4);
            host.hub->saveFail(4);
            edit(guests[1], "{8}");
            check(texts(guests[1]) == "B{} C{} B{} {7} B{\"op\":\"fail\"} ", "fence: a failed save is told once and ends it");
            clear();

            // The recipient leaves during the transfer; whoever takes its slot gets no part of that save.
            host.hub->saveBegin(8);
            host.hub->sendLocal(bytes(T::SAVE_CHUNK_DATA, "12345678x"), 8);
            host.hub->removePeer(102);
            check(host.hub->addPeer(102, 1002) == 3, "fence: the slot has a new owner");
            clear();
            host.hub->sendLocal(bytes(T::SAVE_CHUNK_DATA, "12345678x"), 8);
            host.hub->sendLocal(bytes(T::SAVE_LOAD_COMMIT, "{}"), 8);
            host.hub->saveFail(8);
            edit(guests[2], "{9}");
            check(guests[2].got.empty(), "fence: nothing of it reaches the new owner of the slot");
            clear();
            guests[1].hub->saveBegin(0xFFFF);
            check(host.got.empty(), "fence: a guest cannot begin one");
        }
        clear();

        // Another protocol version is told apart from garbage and dropped.
        f = forge(T::HANDSHAKE_HELLO, 0, 0x02, 1);
        host.hub->receive(100, f.data(), f.size());
        host.hub->receive(100, f.data(), f.size());
        check(host.dropped.size() == 1 && host.dropped[0].second == "mod version mismatch" && host.got.empty(),
              "another mod version is dropped once");

        // SAVE_LOADING from a guest is forwarded to host Lua (not relayed to other guests).
        clear();
        guests[1].hub->sendLocal(bytes(T::SAVE_LOADING, ""));
        check(host.got.size() == 1 && host.got[0].type == T::SAVE_LOADING && host.got[0].sender == 2,
              "SAVE_LOADING delivered to host with guest slot");
        check(guests[0].got.empty() && guests[2].got.empty(), "SAVE_LOADING is not relayed to other guests");

        // A non-limit reliable send failure drops the peer cleanly instead of silently discarding a chunk.
        {
            std::vector<std::pair<pz2::PeerHub::Conn, std::string>> failDrops;
            pz2::PeerHub failHub{{
                [](pz2::PeerHub::Conn, const std::uint8_t*, std::uint32_t, bool) { return pz2::SendResult::Failed; },
                [](T, std::uint8_t, const std::uint8_t*, std::uint32_t) {},
                [&](pz2::PeerHub::Conn c, const char* why) { failDrops.push_back({c, why}); },
            }};
            failHub.reset(true);
            failHub.addPeer(77, 777);
            failHub.saveBegin(2);
            failHub.sendLocal(bytes(T::SAVE_CHUNK_DATA, "12345678payload"), 2);
            check(failDrops.size() == 1 && failDrops[0].first == 77 && failDrops[0].second == "reliable send failed",
                  "reliable send failure drops peer cleanly instead of dropping chunk");
        }
    }

    // A full queue keeps the rest in order instead of losing it.
    {
        pz2::SPSCQueue<std::unique_ptr<int>, 4> small;
        pz2::HeldProducer<decltype(small), std::unique_ptr<int>> producer(small);
        for (int i = 0; i < 10; ++i) {
            producer.push(std::make_unique<int>(i));
        }
        check(!producer.flush(), "held producer reports a backlog");
        int expected = 0;
        for (int round = 0; round < 10; ++round) {
            while (auto value = small.pop()) {
                check(*value != nullptr && **value == expected, "held producer keeps order");
                ++expected;
            }
            producer.flush();
        }
        check(expected == 10 && producer.flush(), "held producer loses nothing");
    }

    // SPSC: one producer, one consumer, strict FIFO, no loss.
    auto queue = std::make_unique<pz2::SPSCQueue<std::uint32_t, 1024>>();
    constexpr std::uint32_t kCount = 2'000'000;
    std::thread producer([&] {
        for (std::uint32_t i = 1; i <= kCount; ++i) {
            std::uint32_t v = i;
            while (!queue->push(std::move(v))) {
                std::this_thread::yield();
            }
        }
    });
    std::uint32_t expected = 1;
    bool ordered = true;
    while (expected <= kCount) {
        if (auto v = queue->pop()) {
            ordered = ordered && *v == expected;
            ++expected;
        }
    }
    producer.join();
    check(ordered, "spsc preserves order across threads");
    check(!queue->pop(), "spsc empty after drain");

    {
        pz2::RemoteApplyScope scope;
        check(pz2::g_IsApplyingRemoteAction.load(), "guard set inside scope");
    }
    check(!pz2::g_IsApplyingRemoteAction.load(), "guard cleared after scope");

    // File-bridge codec.
    check(pz2::jsonGetNumber(R"({"a": -1.5e2})", "a") == -150.0, "json number");
    check(!pz2::jsonGetNumber(R"({"a":"x"})", "a"), "json number rejects string");
    check(pz2::isSafeFileName("clip_3.bin") && !pz2::isSafeFileName("../x") && !pz2::isSafeFileName("a\\b") &&
              !pz2::isSafeFileName(".hidden"),
          "safe file names");
    {
        const auto line = pz2::parseLuaLine(R"(32 clip_1.bin {"k":1})");
        check(line && line->type == 32 && line->file == "clip_1.bin" && line->json == R"({"k":1})", "lua line parse");
        check(!pz2::parseLuaLine(R"(32 ..\evil {"k":1})"), "lua line rejects path");
        check(!pz2::parseLuaLine(R"(99 - {})"), "lua line rejects unknown type");
        const auto vpose = pz2::parseLuaLine(R"(19 - {"k":"vpose","x":1,"y":2,"z":3,"yaw":0.5,"pitch":0,"roll":0,"spd":4,"steer":0})");
        check(vpose && vpose->type == 0x13 && vpose->file.empty(), "lua line parses 0x13 vehicle pose");
        check(pz2::isKnownPacketType(0x13) && pz2::isUnreliable(pz2::PacketType::VEHICLE_POSE_20HZ) &&
                  pz2::fixedPayloadSize(pz2::PacketType::VEHICLE_POSE_20HZ) == 0 &&
                  !pz2::isEchoGuarded(pz2::PacketType::VEHICLE_POSE_20HZ),
              "0x13 VEHICLE_POSE_20HZ is known, unreliable, variable-size JSON, and not echo-guarded");
        check(pz2::isKnownPacketType(0x31) && pz2::isUnreliable(pz2::PacketType::ANIMAL_WAYPOINT_10HZ) &&
                  pz2::isHostOnly(pz2::PacketType::ANIMAL_WAYPOINT_10HZ) &&
                  !pz2::isEchoGuarded(pz2::PacketType::ANIMAL_WAYPOINT_10HZ),
              "0x31 ANIMAL_WAYPOINT_10HZ is host-only, unreliable, and not echo-guarded");
    }
    {
        const auto ledger = pz2::packFixed(pz2::PacketType::LEDGER_SYNC_1HZ, R"({"cash":123456,"cc":42,"speed":1,"tod":12.5})");
        check(ledger && ledger->size() == 1 + sizeof(pz2::LedgerSyncPayload), "ledger packs");
        if (ledger) {
            check(pz2::unpackFixed(pz2::PacketType::LEDGER_SYNC_1HZ, ledger->data() + 1, ledger->size() - 1) ==
                      R"({"cash":123456,"cc":42,"speed":1,"tod":12.5})",
                  "ledger round-trips");
        }
        check(!pz2::packFixed(pz2::PacketType::LEDGER_SYNC_1HZ, R"({"cash":1,"cc":1,"speed":9,"tod":1})"),
              "ledger rejects bad speed");
        check(pz2::fixedPayloadSize(pz2::PacketType::ACTION_DELETE_SPATIAL) == 0,
              "delete is a JSON packet (part name and peer flag survive the wire)");
        check(!pz2::packFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ, R"({"cx":1})"), "cursor needs all fields");
        const char* presence = R"({"cx":1.5,"cy":2,"cz":-3,"px":4,"py":5,"pz":6,"yaw":0.25,"m":2,"pitch":-0.375})";
        const auto cursor = pz2::packFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ, presence);
        check(cursor && cursor->size() == 1 + sizeof(pz2::CursorTransformPayload), "presence packs");
        if (cursor) {
            check(pz2::unpackFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ, cursor->data() + 1, cursor->size() - 1) ==
                      presence,
                  "presence round-trips with mode and pitch");
        }
        const auto cursorNoPitch = pz2::packFixed(
            pz2::PacketType::CURSOR_TRANSFORM_20HZ,
            R"({"cx":1.5,"cy":2,"cz":-3,"px":4,"py":5,"pz":6,"yaw":0.25,"m":2})");
        check(cursorNoPitch &&
                  pz2::unpackFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ, cursorNoPitch->data() + 1,
                                   cursorNoPitch->size() - 1) ==
                      R"({"cx":1.5,"cy":2,"cz":-3,"px":4,"py":5,"pz":6,"yaw":0.25,"m":2,"pitch":0})",
              "presence without pitch defaults to 0");
        check(!pz2::packFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ,
                              R"({"cx":1,"cy":2,"cz":3,"px":4,"py":5,"pz":6,"yaw":0,"m":7})"),
              "presence rejects bad mode");
        check(!pz2::packFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ,
                              R"({"cx":1,"cy":2,"cz":3,"px":4,"py":5,"pz":6,"yaw":0,"m":2,"pitch":9})"),
              "presence rejects out-of-range pitch");
    }

    // File bridge end to end in a temp folder: Lua hello + packet out, peer packet + save back in.
    {
        namespace fs = std::filesystem;
        const fs::path dir = fs::temp_directory_path() / "pz2coop_selftest";
        std::error_code ec;
        fs::remove_all(dir, ec);
        pz2::FileBridge bridge;
        check(bridge.open(dir) && fs::exists(dir / "bridge.txt"), "bridge opens");
        const auto writeText = [](const fs::path& p, std::string_view s) {
            std::ofstream(p, std::ios::binary).write(s.data(), static_cast<std::streamsize>(s.size()));
        };
        const auto readText = [](const fs::path& p) {
            std::ifstream in(p, std::ios::binary);
            return std::string(std::istreambuf_iterator<char>(in), {});
        };
        writeText(dir / "save.bin", std::string(600 * 1024, 'S'));
        writeText(dir / "out_1.txt", "{\"cmd\":\"hello\",\"sid\":\"t1\"}\n"
                                     "17 - {\"cash\":5,\"cc\":1,\"speed\":1,\"tod\":0}\n"
                                     "33 - {\"h\":0,\"x\":1,\"y\":2,\"z\":3,\"r\":250,\"k\":\"p\",\"n\":\"Rock_A\"}\n"
                                     "2 save.bin {\"to\":2}\n#end\n");
        const std::string deleteJson = "{\"h\":0,\"x\":1,\"y\":2,\"z\":3,\"r\":250,\"k\":\"p\",\"n\":\"Rock_A\"}";
        std::vector<std::string> sent;
        const auto t0 = pz2::FileBridge::Clock::now();
        bridge.poll([&](bool, std::string_view d, std::uint16_t) { sent.emplace_back(d); }, t0);
        check(bridge.alive() && !fs::exists(dir / "out_1.txt"), "hello accepted, out file consumed");
        check(sent.size() == 1 + 1 + 3 + 1 && sent[0].size() == 1 + sizeof(pz2::LedgerSyncPayload) &&
                  sent[1] == "\x21" + deleteJson && sent[2][0] == 2 && sent[5] == std::string_view("\x03{}", 3),
              "ledger + JSON delete (all fields kept) + 3 save chunks + commit");

        // Loop the host's packets back in as if they came from the peer.
        for (std::size_t i = 1; i < sent.size(); ++i) {
            pz2::NetMessage m{pz2::MsgKind::Packet, std::vector<std::uint8_t>(sent[i].begin(), sent[i].end())};
            bridge.forward(m);
        }
        const std::string place = std::string("\x20{\"g\":1}") + '\0' + "BLUEPRINT";
        bridge.forward({pz2::MsgKind::Packet, std::vector<std::uint8_t>(place.begin(), place.end())});
        bridge.forward({pz2::MsgKind::Json, std::vector<std::uint8_t>{'{', '}'}});
        bridge.forward({pz2::MsgKind::Packet, std::vector<std::uint8_t>{0x21, '{', '}'}, 3});
        bridge.poll([](bool, std::string_view, std::uint16_t) {}, t0 + std::chrono::milliseconds(50));
        // 100 attachments waiting while the player holds a blueprint: none may take another one's file.
        {
            const fs::path rxDir = fs::temp_directory_path() / "pz2coop_selftest_rx";
            fs::remove_all(rxDir, ec);
            pz2::FileBridge rx;
            check(rx.open(rxDir), "rx bridge opens");
            for (int i = 0; i < 100; ++i) {
                const std::string packet = std::string("\x20{}") + '\0' + "B" + std::to_string(i);
                rx.forward({pz2::MsgKind::Packet, std::vector<std::uint8_t>(packet.begin(), packet.end())});
            }
            check(readText(rxDir / "rx_0.bin") == "B0" && readText(rxDir / "rx_99.bin") == "B99",
                  "a waiting attachment is not overwritten");
            fs::remove_all(rxDir, ec);
        }
        const std::string in1 = readText(dir / "in_1.txt");
        check(in1 == "sid t1"
                         "\n{\"event\":\"send_progress\",\"to\":2,\"sent\":1,\"total\":3,\"bytes\":262144}"
                         "\n{\"event\":\"send_progress\",\"to\":2,\"sent\":2,\"total\":3,\"bytes\":524288}"
                         "\n{\"event\":\"send_progress\",\"to\":2,\"sent\":3,\"total\":3,\"bytes\":614400}"
                         "\n#end\n",
              "sendSave emits outbound send_progress per chunk");
        const std::string in2 = readText(dir / "in_2.txt");
        check(in2 == "sid t1\n33 - " + deleteJson +
                         "\n{\"event\":\"save_progress\",\"got\":1,\"total\":3,\"bytes\":262144}"
                         "\n{\"event\":\"save_progress\",\"got\":2,\"total\":3,\"bytes\":524288}"
                         "\n{\"event\":\"save_progress\",\"got\":3,\"total\":3,\"bytes\":614400}"
                         "\n3 rx_save.bin {}\n32 rx_0.bin {\"g\":1}\n{}\n33@3 - {}\n#end\n",
              "in file contents (delete arrives with its part name, save progress per chunk)");
        check(fs::file_size(dir / "rx_save.bin", ec) == 600 * 1024 && readText(dir / "rx_0.bin") == "BLUEPRINT",
              "save + attachment written");
        writeText(dir / "out_2.txt", "{\"cmd\":\"ack\",\"n\":\"2\"}\n#end\n");
        bridge.poll([](bool, std::string_view, std::uint16_t) {}, t0 + std::chrono::milliseconds(100));
        check(!fs::exists(dir / "in_1.txt") && !fs::exists(dir / "in_2.txt"), "ack deletes in files");
        // A commit without its chunks tells the guest's UI instead of leaving it waiting.
        bridge.forward({pz2::MsgKind::Packet, std::vector<std::uint8_t>{0x03, '{', '}'}});
        bridge.poll([](bool, std::string_view, std::uint16_t) {}, t0 + std::chrono::milliseconds(150));
        check(readText(dir / "in_3.txt") == "sid t1\n{\"event\":\"error\",\"code\":\"zoo_transfer_failed\"}\n#end\n",
              "incomplete save reports zoo_transfer_failed");

        // 0x01 HANDSHAKE_HELLO forwards JSON metadata (mode, scenario, diff, wild, ver) and keeps empty hello.
        writeText(dir / "out_3.txt", "{\"cmd\":\"ack\",\"n\":\"3\"}\n#end\n");
        bridge.poll([](bool, std::string_view, std::uint16_t) {}, t0 + std::chrono::milliseconds(160));
        const std::string helloJson = R"({"mode":"ScenarioCareer","scenario":"Scenario_01","diff":"Default","wild":false,"ver":"0.4.0"})";
        std::vector<std::uint8_t> helloPkt{0x01};
        helloPkt.insert(helloPkt.end(), helloJson.begin(), helloJson.end());
        bridge.forward({pz2::MsgKind::Packet, std::vector<std::uint8_t>{0x01}});
        bridge.forward({pz2::MsgKind::Packet, helloPkt});
        // Malformed / control-char / oversize hello payloads must be dropped silently.
        bridge.forward({pz2::MsgKind::Packet, std::vector<std::uint8_t>{0x01, '{', '\n', '}'}});
        bridge.forward({pz2::MsgKind::Packet, std::vector<std::uint8_t>{0x01, 'b', 'a', 'd'}});
        std::vector<std::uint8_t> bigHello(2100, 'a');
        bigHello[0] = 0x01;
        bigHello[1] = '{';
        bigHello.back() = '}';
        bridge.forward({pz2::MsgKind::Packet, bigHello});
        bridge.poll([](bool, std::string_view, std::uint16_t) {}, t0 + std::chrono::milliseconds(200));
        check(readText(dir / "in_4.txt") == "sid t1\n1 - {}\n1 - " + helloJson + "\n#end\n",
              "HANDSHAKE_HELLO forwards valid JSON and rejects malformed/oversize payloads");

        // Missing save file emits save_fail command and save_send_failed event instead of hanging silently.
        writeText(dir / "out_4.txt", "{\"cmd\":\"ack\",\"n\":\"4\"}\n2 missing_save.bin {\"to\":2}\n#end\n");
        std::vector<std::pair<bool, std::string>> saveDeliveries;
        bridge.poll([&](bool isText, std::string_view d, std::uint16_t) { saveDeliveries.push_back({isText, std::string(d)}); },
                    t0 + std::chrono::milliseconds(250));
        check(saveDeliveries.size() == 1 && saveDeliveries[0].first &&
                  saveDeliveries[0].second == R"({"cmd":"save_fail","to":2})",
              "missing save file emits save_fail command");
        check(readText(dir / "in_5.txt") == "sid t1\n{\"event\":\"save_send_failed\",\"to\":2}\n#end\n",
              "missing save file notifies host Lua");

        // SAVE_LOADING packet forwards as guest_loading event with sender slot.
        writeText(dir / "out_5.txt", "{\"cmd\":\"ack\",\"n\":\"5\"}\n#end\n");
        bridge.poll([](bool, std::string_view, std::uint16_t) {}, t0 + std::chrono::milliseconds(260));
        bridge.forward({pz2::MsgKind::Packet, std::vector<std::uint8_t>{0x06}, 2});
        bridge.poll([](bool, std::string_view, std::uint16_t) {}, t0 + std::chrono::milliseconds(300));
        check(readText(dir / "in_6.txt") == "sid t1\n{\"event\":\"guest_loading\",\"slot\":2}\n#end\n",
              "SAVE_LOADING forwards guest_loading event to host Lua");

        bridge.poll([](bool, std::string_view, std::uint16_t) {}, t0 + std::chrono::seconds(30));
        check(!bridge.alive(), "silent Lua times out");
        fs::remove_all(dir, ec);
    }

    // Steam +connect_lobby command-line / Rich Presence parsing.
    check(pz2::parseConnectLobby("+connect_lobby 109775241012345678") == 109775241012345678ULL,
          "parseConnectLobby parses standard connect string");
    check(pz2::parseConnectLobby(R"("PlanetZoo2.exe" -foo +connect_lobby "109775241012345678" -bar)") == 109775241012345678ULL,
          "parseConnectLobby parses quoted command line");
    check(!pz2::parseConnectLobby("PlanetZoo2.exe -solo"), "parseConnectLobby returns nullopt when absent");
    check(!pz2::parseConnectLobby("+connect_lobby abc"), "parseConnectLobby rejects non-numeric id");

    // Shared-table bridge: a fake Lua array (16-byte TValues, integer tag 0x13) in this process.
    {
        constexpr std::size_t kStride = 16;
        auto table = std::make_unique<std::uint8_t[]>(pz2::kMemTotalSlots * kStride + 64);
        std::uint8_t* base = table.get() + 16;
        const auto slot = [&](std::size_t i) -> std::int64_t* {
            return reinterpret_cast<std::int64_t*>(base + (i - 1) * kStride);
        };
        for (std::size_t i = 1; i <= pz2::kMemTotalSlots; ++i) {
            *slot(i) = 0;
            base[(i - 1) * kStride + 8] = 0x13;
        }
        for (std::int64_t i = 1; i <= 4; ++i) {
            *slot(static_cast<std::size_t>(i)) = pz2::kMemMagic + i;
        }
        *slot(7) = pz2::kMemVersion;
        const auto hit = pz2::findMemMagic(base, 4 * kStride + 8);
        check(hit.offset == 0 && hit.stride == kStride, "magic run + stride detected");
        check(pz2::popName(0x737964) == "syd" && pz2::popName(0x34737964) == "syd4" && pz2::popName(0) == "-",
              "relay data centre names");
        check(pz2::discoveryInterval(false, std::chrono::seconds(0)) == pz2::kFastDiscoveryInterval &&
                  pz2::discoveryInterval(false, std::chrono::seconds(43)) == pz2::kFastDiscoveryInterval &&
                  pz2::discoveryInterval(false, std::chrono::minutes(5)) == pz2::kDiscoveryInterval &&
                  pz2::discoveryInterval(true, std::chrono::seconds(1)) == pz2::kDiscoveryInterval,
              "UI-01: fast initial mem_bridge discovery during boot, 5 s after adoption or window");
        check(pz2::isLuaStall(true, false, std::chrono::seconds(60)) &&
                  !pz2::isLuaStall(true, false, std::chrono::seconds(59)) &&
                  !pz2::isLuaStall(false, false, std::chrono::seconds(120)) &&
                  !pz2::isLuaStall(true, true, std::chrono::seconds(120)),
              "BLD-freeze watchdog: one report per stall, only on a verified table, not during short loads");
        check(!pz2::isLuaStall(true, false, std::chrono::seconds(114), true) &&
                  pz2::isLuaStall(true, false, std::chrono::seconds(300), true),
              "CRS-02: a zoo that loads for two minutes is not a freeze");

        namespace fs = std::filesystem;
        const fs::path dir = fs::temp_directory_path() / "pz2coop_selftest_mem";
        std::error_code ec;
        fs::remove_all(dir, ec);
        pz2::FileBridge protocol;
        protocol.open(dir);
        pz2::MemBridge mem;
        std::vector<std::string> delivered;
        const auto deliver = [&](bool, std::string_view d, std::uint16_t) { delivered.emplace_back(d); };
        auto now = pz2::MemBridge::Clock::now();
        for (int i = 0; i < 400 && !mem.connected(); ++i) {
            ++*slot(6);
            mem.poll(protocol, deliver, now);
            std::this_thread::sleep_for(std::chrono::milliseconds(25));
            now = pz2::MemBridge::Clock::now();
        }
        check(mem.connected() && *slot(5) != 0, "DLL discovers and claims the table");

        // Lua writes "hello" + a status command into its ring (padded to 8 bytes with '\n').
        std::string out = "{\"cmd\":\"hello\",\"sid\":\"m1\"}\n{\"cmd\":\"status\"}\n";
        out.append((8 - out.size() % 8) % 8, '\n');
        for (std::size_t i = 0; i < out.size() / 8; ++i) {
            std::memcpy(slot(17 + i), out.data() + i * 8, 8);
        }
        *slot(9) = static_cast<std::int64_t>(out.size() / 8);
        ++*slot(6);
        mem.poll(protocol, deliver, now);
        check(*slot(10) == *slot(9), "DLL consumed Lua ring");
        check(delivered.size() == 1 && delivered[0] == "{\"cmd\":\"status\"}", "hello handled, status delivered");

        protocol.forward({pz2::MsgKind::Json, std::vector<std::uint8_t>{'{', '"', 'e', '"', ':', '1', '}'}});
        ++*slot(6);
        mem.poll(protocol, deliver, now);
        std::string in;
        for (std::int64_t s = 0; s < *slot(11); ++s) {
            in.append(reinterpret_cast<const char*>(slot(17 + pz2::kMemRingSlots + static_cast<std::size_t>(s))), 8);
        }
        check(in == "{\"e\":1}\n", "DLL wrote event into Lua ring");
        check(base[8] == 0x13 && base[(17 + pz2::kMemRingSlots - 1) * kStride + 8] == 0x13, "type tags preserved");
        fs::remove_all(dir, ec);
    }

    // UI overlay pieces (the full build is checked against the game by tools/test_ui_overlay.py).
    {
        const char* wiki = "Wikipedia";
        check(pz2::adler32(reinterpret_cast<const std::uint8_t*>(wiki), 9) == 0x11E60398, "adler32 known value");
        check(pz2::stripSourceMap("a;\n//# sourceMappingURL=data:x\n") == "a;\n", "source map line stripped");
        check(pz2::stripSourceMap("a;\n//# sourceMappingURL=x\nb;") == "a;\n//# sourceMappingURL=x\nb;",
              "non-trailing source map kept");
        const std::string vanilla = "import x;\nfoo(1);\n    bar(2);\nbaz(3);\n";
        const std::string patch = "// comment\nimport { y } from 'y';\n@@ after foo(1);\nA();\n@@ before bar(2);\n"
                                  "B();\n\n@@ replace baz(3)\nqux(4)\n";
        std::string out, error;
        check(pz2::applyAnchorPatch(vanilla, patch, out, error), "anchor patch applies");
        check(out == "import { y } from 'y';\nimport x;\nfoo(1);\nA();\n    B();\n    bar(2);\nqux(4);\n",
              "anchor patch result matches build_ovl_mod.apply_patch");
        check(!pz2::applyAnchorPatch(vanilla, "@@ after nothere\nX\n", out, error), "missing anchor fails");
        check(!pz2::applyAnchorPatch("a a", "@@ replace a\nX\n", out, error), "duplicate anchor fails");
        check(!pz2::applyAnchorPatch(vanilla, "@@ sideways foo\nX\n", out, error), "bad mode fails");
    }

    // Security & fuzz checks (docs/RELEASE_CHECKLIST.md): malformed, out-of-range, oversize, path traversal.
    {
        check(!pz2::isSafeFileName(""), "empty filename rejected");
        check(!pz2::isSafeFileName(std::string(65, 'a')), "oversize filename rejected");
        check(!pz2::isSafeFileName("sub/clip.bin"), "forward slash rejected");
        check(!pz2::isSafeFileName("C:\\Windows\\win.ini"), "drive path rejected");
        check(!pz2::parseLuaLine("32 - not_json"), "non-object JSON rejected");
        check(!pz2::parseLuaLine("32"), "truncated lua line rejected");
        check(!pz2::packFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ,
                              R"({"cx":0,"cy":0,"cz":0,"px":0,"py":0,"pz":0,"yaw":0,"m":9})"),
              "cursor mode out of range rejected");
        check(!pz2::packFixed(pz2::PacketType::LEDGER_SYNC_1HZ,
                              R"({"cash":0,"cc":0,"speed":5,"tod":12})"),
              "ledger speed out of range rejected");
        check(!pz2::packFixed(pz2::PacketType::LEDGER_SYNC_1HZ,
                              R"({"cash":0,"cc":0,"speed":1,"tod":25})"),
              "ledger tod out of range rejected");
        const std::uint8_t badPayload[4] = {1, 2, 3, 4};
        check(pz2::unpackFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ, badPayload, sizeof(badPayload)).empty(),
              "truncated cursor payload rejected");
        check(pz2::unpackFixed(pz2::PacketType::LEDGER_SYNC_1HZ, badPayload, sizeof(badPayload)).empty(),
              "truncated ledger payload rejected");
        pz2::CursorTransformPayload nanCursor{};
        nanCursor.cam_pos[0] = std::numeric_limits<float>::quiet_NaN();
        check(pz2::unpackFixed(pz2::PacketType::CURSOR_TRANSFORM_20HZ,
                               reinterpret_cast<const std::uint8_t*>(&nanCursor), sizeof(nanCursor))
                  .empty(),
              "NaN cursor payload rejected");
    }

    // LZ4 compression & fuzz checks (docs/NETWORK_PROTOCOL.md kFlagLz4).
    {
        // Repetitive 256 KiB save-like chunk compresses strongly and round-trips bit-identically.
        std::vector<std::uint8_t> saveChunk(256 * 1024);
        for (std::size_t i = 0; i < saveChunk.size(); ++i) {
            saveChunk[i] = static_cast<std::uint8_t>((i / 17) ^ ((i % 64) * 3));
        }
        const auto compressed = pz2::lz4CompressPayload(saveChunk.data(), saveChunk.size());
        check(compressed.has_value() && compressed->size() < saveChunk.size() / 2, "lz4 compresses save chunk >2x");
        if (compressed) {
            const auto plain = pz2::lz4DecompressPayload(compressed->data(), compressed->size(), pz2::kMaxPayloadSize);
            check(plain.has_value() && *plain == saveChunk, "lz4 save chunk round-trips bit-identically");
        }
        // Short literal-only block + overlapping RLE run.
        const std::vector<std::uint8_t> shortData = {'P', 'Z', '2', 'C', 'o', 'o', 'p'};
        const auto shortBlock = pz2::lz4CompressBlock(shortData.data(), shortData.size());
        const auto shortOut = pz2::lz4DecompressBlock(shortBlock.data(), shortBlock.size(), shortData.size());
        check(shortOut.has_value() && *shortOut == shortData, "lz4 short literal block round-trips");

        const std::vector<std::uint8_t> rle(4096, 0x5A);
        const auto rleComp = pz2::lz4CompressPayload(rle.data(), rle.size());
        check(rleComp.has_value() && rleComp->size() < 64, "lz4 RLE run compresses tightly");
        if (rleComp) {
            const auto rleOut = pz2::lz4DecompressPayload(rleComp->data(), rleComp->size(), pz2::kMaxPayloadSize);
            check(rleOut.has_value() && *rleOut == rle, "lz4 overlapping RLE round-trips");
        }
        // Fuzz malformed / malicious LZ4 payloads: truncated, oversize header (zip bomb), zero offset, overrun.
        const std::uint8_t tiny[2] = {1, 2};
        check(!pz2::lz4DecompressPayload(tiny, sizeof(tiny), pz2::kMaxPayloadSize).has_value(),
              "lz4 rejects <4-byte header");
        const std::uint8_t bomb[8] = {0xFF, 0xFF, 0xFF, 0x7F, 0x10, 'A', 0x01, 0x00};
        check(!pz2::lz4DecompressPayload(bomb, sizeof(bomb), pz2::kMaxPayloadSize).has_value(),
              "lz4 rejects oversize uncompressed length");
        const std::uint8_t zeroOff[8] = {16, 0, 0, 0, 0x10, 'A', 0x00, 0x00};
        check(!pz2::lz4DecompressPayload(zeroOff, sizeof(zeroOff), pz2::kMaxPayloadSize).has_value(),
              "lz4 rejects zero match offset");
        const std::uint8_t badOff[8] = {16, 0, 0, 0, 0x10, 'A', 0x05, 0x00};
        check(!pz2::lz4DecompressPayload(badOff, sizeof(badOff), pz2::kMaxPayloadSize).has_value(),
              "lz4 rejects out-of-bounds match offset");
        const std::uint8_t truncLit[6] = {10, 0, 0, 0, 0x50, 'A'};
        check(!pz2::lz4DecompressPayload(truncLit, sizeof(truncLit), pz2::kMaxPayloadSize).has_value(),
              "lz4 rejects truncated literals");
    }

    // Vehicle forced-boundary AOB patcher checks (unique match, patch, restore, ambiguity rejection).
    {
        std::vector<std::uint8_t> buf(64, 0x90);
        const std::uint8_t sig[13] = {0x45, 0x38, 0x81, 0xF1, 0x00, 0x00, 0x00, 0x0F, 0x85, 0x3F, 0x06, 0x00, 0x00};
        std::memcpy(buf.data() + 16, sig, sizeof(sig));
        check(pz2::patchVehicleBoundsInBuffer(buf.data(), buf.size(), true), "vehicle patch applies to unique sig");
        check(buf[23] == 0x90 && buf[24] == 0xE9 && buf[25] == 0x3F && buf[26] == 0x06, "vehicle patch writes nop+jmp");
        check(pz2::patchVehicleBoundsInBuffer(buf.data(), buf.size(), false), "vehicle patch restores jne");
        check(buf[23] == 0x0F && buf[24] == 0x85 && buf[25] == 0x3F && buf[26] == 0x06, "vehicle patch restores bytes");
        // Duplicate signature must be rejected cleanly.
        std::memcpy(buf.data() + 40, sig, sizeof(sig));
        check(!pz2::patchVehicleBoundsInBuffer(buf.data(), buf.size(), true), "vehicle patch rejects ambiguous sig");
        // Missing signature must be rejected cleanly.
        std::vector<std::uint8_t> empty(64, 0xCC);
        check(!pz2::patchVehicleBoundsInBuffer(empty.data(), empty.size(), true), "vehicle patch rejects missing sig");
        // Updated game build with shifted rel32 displacement (+0x630) must preserve its own displacement.
        std::vector<std::uint8_t> buf2(64, 0x90);
        const std::uint8_t sig2[13] = {0x45, 0x38, 0x81, 0xF1, 0x00, 0x00, 0x00, 0x0F, 0x85, 0x30, 0x06, 0x00, 0x00};
        std::memcpy(buf2.data() + 10, sig2, sizeof(sig2));
        check(pz2::patchVehicleBoundsInBuffer(buf2.data(), buf2.size(), true), "vehicle patch applies to shifted rel32");
        check(buf2[17] == 0x90 && buf2[18] == 0xE9 && buf2[19] == 0x30 && buf2[20] == 0x06,
              "vehicle patch preserves shifted rel32 bytes");
        check(pz2::patchVehicleBoundsInBuffer(buf2.data(), buf2.size(), false), "vehicle patch restores shifted rel32");
        check(buf2[17] == 0x0F && buf2[18] == 0x85 && buf2[19] == 0x30 && buf2[20] == 0x06,
              "vehicle patch restores shifted rel32 jne");
    }

    // Native CarPhysics drivetrain call-site AOB scanner checks.
    {
        std::vector<std::uint8_t> buf(96, 0x90);
        const std::uint8_t sig[22] = {
            0x48, 0x8D, 0x95, 0x10, 0x01, 0x00, 0x00,
            0x44, 0x88, 0xA7, 0xB4, 0x01, 0x00, 0x00,
            0x49, 0x8B, 0xCD,
            0xE8, 0xCB, 0xDD, 0xFF, 0xFF,
        };
        std::memcpy(buf.data() + 12, sig, sizeof(sig));
        check(pz2::findVehicleDrivetrainCallInBuffer(buf.data(), buf.size()) == 12 + 17,
              "drivetrain call scanner finds unique call opcode");
        std::memcpy(buf.data() + 50, sig, sizeof(sig));
        check(pz2::findVehicleDrivetrainCallInBuffer(buf.data(), buf.size()) == static_cast<std::size_t>(-1),
              "drivetrain call scanner rejects ambiguous sig");
        std::vector<std::uint8_t> empty(64, 0xCC);
        check(pz2::findVehicleDrivetrainCallInBuffer(empty.data(), empty.size()) == static_cast<std::size_t>(-1),
              "drivetrain call scanner rejects missing sig");
    }

    // Multiple Research Outposts (`bMultipleOutposts`) AOB patcher checks.
    {
        std::vector<std::uint8_t> buf(80, 0x90);
        const std::uint8_t sig[15] = {
            0x48, 0xB8, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00,
            0xE9, 0x04, 0xFF, 0xFF, 0xFF,
        };
        std::memcpy(buf.data() + 16, sig, sizeof(sig));
        check(pz2::patchMultipleOutpostsInBuffer(buf.data(), buf.size(), true),
              "outpost patch applies to unique sig");
        check(buf[26] == 0xE9 && buf[27] == 0x7D && buf[28] == 0x05 && buf[29] == 0x00 && buf[30] == 0x00,
              "outpost patch redirects jmp to valid epilogue");
        // Idempotent re-apply on already-patched buffer must succeed without corrupting bytes.
        check(pz2::patchMultipleOutpostsInBuffer(buf.data(), buf.size(), true),
              "outpost patch is idempotent");
        check(buf[26] == 0xE9 && buf[27] == 0x7D && buf[28] == 0x05 && buf[29] == 0x00 && buf[30] == 0x00,
              "outpost patch preserves patched bytes on re-apply");
        check(pz2::patchMultipleOutpostsInBuffer(buf.data(), buf.size(), false),
              "outpost patch restores original jmp");
        check(buf[26] == 0xE9 && buf[27] == 0x04 && buf[28] == 0xFF && buf[29] == 0xFF && buf[30] == 0xFF,
              "outpost patch restores original bytes");
        // Duplicate signature must be rejected cleanly.
        std::memcpy(buf.data() + 48, sig, sizeof(sig));
        check(!pz2::patchMultipleOutpostsInBuffer(buf.data(), buf.size(), true),
              "outpost patch rejects ambiguous sig");
        // Missing signature must be rejected cleanly.
        std::vector<std::uint8_t> empty(64, 0xCC);
        check(!pz2::patchMultipleOutpostsInBuffer(empty.data(), empty.size(), true),
              "outpost patch rejects missing sig");
    }

    // diag.log rotation: the last run becomes diag.prev.log plus a timestamped archive; only the newest 10 stay.
    {
        namespace fs = std::filesystem;
        const fs::path dir = fs::temp_directory_path() / "pz2coop_selftest_diag";
        std::error_code ec;
        fs::remove_all(dir, ec);
        fs::create_directories(dir, ec);
        const auto put = [&](const char* name, const char* text) { std::ofstream(dir / name, std::ios::binary) << text; };
        const auto read = [](const fs::path& p) {
            std::ifstream in(p, std::ios::binary);
            return std::string(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
        };
        const auto archives = [&] {
            std::vector<std::string> texts;
            for (const auto& e : fs::directory_iterator(dir)) {
                const std::string name = e.path().filename().string();
                if (name.rfind("diag_", 0) == 0) {
                    texts.push_back(read(e.path()));
                }
            }
            return texts;
        };
        for (int i = 0; i < 12; ++i) {
            char name[40];
            std::snprintf(name, sizeof(name), "diag_20200101_0000%02d.log", i);
            put(name, "old");
        }
        put("diag.prev.log", "older run");
        put("diag.log", "run 1");
        pz2::rotateDiagLog(dir);
        check(!fs::exists(dir / "diag.log") && read(dir / "diag.prev.log") == "run 1", "diag.log moved to diag.prev.log");
        std::vector<std::string> texts = archives();
        check(texts.size() == pz2::kDiagArchives, "diag archives capped at 10");
        check(!fs::exists(dir / "diag_20200101_000002.log") && fs::exists(dir / "diag_20200101_000003.log"),
              "oldest diag archives removed first");
        check(std::count(texts.begin(), texts.end(), "run 1") == 1, "last run archived");
        // Two runs whose logs end in the same second both stay.
        const auto t0 = fs::file_time_type::clock::now();
        put("diag.log", "run 2");
        fs::last_write_time(dir / "diag.log", t0, ec);
        pz2::rotateDiagLog(dir);
        put("diag.log", "run 3");
        fs::last_write_time(dir / "diag.log", t0, ec);
        pz2::rotateDiagLog(dir);
        pz2::rotateDiagLog(dir); // no diag.log: nothing changes
        texts = archives();
        put("diag_20200101_000001.log", "archived by the test runner");
        pz2::rotateDiagLog(dir); // no diag.log, one archive too many: pruned anyway
        check(archives().size() == pz2::kDiagArchives && !fs::exists(dir / "diag_20200101_000001.log"),
              "archives pruned without a diag.log");
        check(texts.size() == pz2::kDiagArchives && std::count(texts.begin(), texts.end(), "run 2") == 1 &&
                  std::count(texts.begin(), texts.end(), "run 3") == 1 && std::count(texts.begin(), texts.end(), "run 1") == 1,
              "same-second runs archived side by side");
        check(read(dir / "diag.prev.log") == "run 3", "diag.prev.log is the latest run");
        // Total size cap and crash log pruning.
        const std::string big(4096, 'x');
        for (int i = 0; i < 12; ++i) {
            char name[40];
            std::snprintf(name, sizeof(name), "crash_20261208_0000%02d.log", i);
            put(name, big.c_str());
        }
        pz2::rotateDiagLog(dir, pz2::kDiagArchives, 20000);
        std::size_t crashCount = 0;
        std::uint64_t totalBytes = 0;
        for (const auto& entry : fs::directory_iterator(dir, ec)) {
            const std::string n = entry.path().filename().string();
            if (n.starts_with("crash_") && n.ends_with(".log")) {
                ++crashCount;
            }
            if ((n.starts_with("diag_") || n.starts_with("crash_")) && n.ends_with(".log")) {
                totalBytes += entry.file_size(ec);
            }
        }
        check(crashCount <= pz2::kCrashArchives && totalBytes <= 20000, "crash logs pruned and total dir size capped");
        fs::remove_all(dir, ec);
    }

    // In-game issue reporter: UI payload parsing, screenshot names (never paths), multipart body, size budget.
    {
        check(pz2::isSafeScreenshotName("20261209123456_1.jpg"), "report: Steam screenshot name accepted");
        check(!pz2::isSafeScreenshotName("..\\20261209123456_1.jpg") && !pz2::isSafeScreenshotName("2026120912345_1.jpg") &&
                  !pz2::isSafeScreenshotName("20261209123456_1.png") && !pz2::isSafeScreenshotName("2026120912345a_1.jpg") &&
                  !pz2::isSafeScreenshotName("20261209123456_/.jpg"),
              "report: path-like or malformed screenshot names rejected");
        check(pz2::screenshotTimeLabel("20261209123456_1.jpg") == "2026-12-09 12:34", "report: screenshot time label");
        check(pz2::urlDecode("a%20b%7C%22%E2%9C%93%") == "a b|\"\xE2\x9C\x93%", "report: urlDecode utf-8 and stray %");
        check(pz2::percentEncode("a b|\"\\\n\xE2\x9C\x93-_.~") == "a%20b%7C%22%5C%0A%E2%9C%93-_.~" &&
                  pz2::urlDecode(pz2::percentEncode("line1\r\nline2 %41")) == "line1\r\nline2 %41",
              "report: percentEncode is ASCII-only and round-trips (clipboard, UI-05)");

        const auto req = pz2::parseReportRequest("Co-op%20Sync%20%2F%20Multiplayer|Path%20%22vanished%22|line1%0Aline2|"
                                                 "20261209123456_1.jpg,20261209123500_2.jpg|1|0");
        check(req && req->category == "Co-op Sync / Multiplayer" && req->title == "Path \"vanished\"" &&
                  req->description == "line1\nline2" && req->shots.size() == 2 && req->includeCrash && !req->includeLogs,
              "report: UI payload parsed");
        check(pz2::parseReportRequest("Bug%20Report|Title|d||0|1") && !pz2::parseReportRequest("Cheat|Title|d||0|1") &&
                  !pz2::parseReportRequest("Bug%20Report|ab|d||0|1") &&
                  !pz2::parseReportRequest("Bug%20Report|Title|d|..%5Cx.jpg|0|1") &&
                  !pz2::parseReportRequest("Bug%20Report|Title|d||2|1") &&
                  !pz2::parseReportRequest("Bug%20Report|Title|d||0|2") &&
                  !pz2::parseReportRequest("Bug%20Report|Title|d|") &&
                  !pz2::parseReportRequest("Bug%20Report|Title|d|20261209123456_1.jpg,20261209123456_2.jpg,"
                                           "20261209123456_3.jpg,20261209123456_4.jpg,20261209123456_5.jpg,"
                                           "20261209123456_6.jpg|0|1"),
              "report: bad category, short title, path, flag, field count and too many shots rejected");

        const std::string meta = pz2::buildReportMeta(*req, "0.6.3", "Sandbox", "host", 1, 0);
        check(meta.find(R"("title":"Path \"vanished\"")") != std::string::npos &&
                  meta.find(R"("description":"line1\nline2")") != std::string::npos &&
                  meta.find(R"("peers":1)") != std::string::npos,
              "report: meta JSON escapes quotes and newlines");

        {
            const pz2::CrashHeader ch = pz2::parseCrashHeader(
                "=== PZ2-Coop Crash Report ===\nmod_version: 0.6.6\ngame_mode: ScenarioCareer scenario=Career_Zoo_02_01\n"
                "coop_role: client (peers=1)\nactive_tool: Select\n\n--- Stack Trace (module+RVA) ---\nmod_version: 9.9.9\n");
            check(ch.modVersion == "0.6.6" && ch.gameMode == "ScenarioCareer" && ch.role == "client" && ch.peers == 1,
                  "report: crash header gives mod version, game mode, role and peers (not lines after the header)");
            const pz2::CrashHeader none = pz2::parseCrashHeader("nothing here\n");
            check(none.modVersion.empty() && none.peers == -1, "report: missing crash header lines stay empty");
        }

        std::vector<pz2::ReportAttachment> atts = {{"log_0", "diag.log", "text/plain", std::string(100, 'L')},
                                                   {"shot_1", "a.jpg", "image/jpeg", std::string(500, 'A')},
                                                   {"shot_2", "b.jpg", "image/jpeg", std::string(300, 'B')}};
        check(pz2::fitReportBudget(atts, 450) == 1 && atts.size() == 2 && atts[1].field == "shot_2",
              "report: largest screenshot dropped first to fit budget");
        check(pz2::fitReportBudget(atts, 50) == 1 && atts.size() == 1 && atts[0].field == "log_0",
              "report: logs are never dropped by the budget");

        const std::string body = pz2::buildMultipart(R"({"x":1})", atts, "BND");
        check(body == "--BND\r\nContent-Disposition: form-data; name=\"meta\"\r\n\r\n{\"x\":1}\r\n"
                      "--BND\r\nContent-Disposition: form-data; name=\"log_0\"; filename=\"diag.log\"\r\n"
                      "Content-Type: text/plain\r\n\r\n" + std::string(100, 'L') + "\r\n--BND--\r\n",
              "report: multipart body format");

        const auto okRes = pz2::parseReportResponse(200, R"({"ok":true,"issue_url":"https://github.com/x/y/issues/7"})");
        const auto badUrl = pz2::parseReportResponse(200, R"({"ok":true,"issue_url":"https://evil.test/"})");
        const auto rate = pz2::parseReportResponse(429, R"({"ok":false,"error":"rate limited, try again later"})");
        const auto offline = pz2::parseReportResponse(0, "");
        check(okRes.ok && okRes.issueUrl == "https://github.com/x/y/issues/7" && badUrl.ok && badUrl.issueUrl.empty() &&
                  !rate.ok && rate.error == "rate limited, try again later" && !offline.ok &&
                  offline.error == "could not reach the report server",
              "report: worker responses parsed, non-GitHub links dropped");
        check(pz2::reportResultEvent({false, "", "a\"b"}) ==
                  R"({"event":"report_result","ok":false,"url":"","error":"a\"b"})",
              "report: result event JSON");

        // Thumbnail: a 160x90 JPEG (left half red, right half blue) written with WIC becomes a 64x36 RGB thumbnail.
        namespace fs = std::filesystem;
        std::error_code tec;
        const fs::path dir = fs::temp_directory_path(tec) / "pz2coop_selftest_thumb";
        fs::create_directories(dir, tec);
        const fs::path jpg = dir / "20261209123456_1.jpg";
        bool wrote = false;
        CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        {
            Microsoft::WRL::ComPtr<IWICImagingFactory> f;
            Microsoft::WRL::ComPtr<IWICStream> stream;
            Microsoft::WRL::ComPtr<IWICBitmapEncoder> enc;
            Microsoft::WRL::ComPtr<IWICBitmapFrameEncode> frame;
            std::vector<BYTE> px(160 * 90 * 3);
            for (UINT y = 0; y < 90; ++y) {
                for (UINT x = 0; x < 160; ++x) {
                    BYTE* p = &px[(y * 160 + x) * 3]; // BGR
                    p[0] = x < 80 ? 0 : 255;
                    p[2] = x < 80 ? 255 : 0;
                }
            }
            WICPixelFormatGUID fmt = GUID_WICPixelFormat24bppBGR;
            wrote = SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&f))) &&
                    SUCCEEDED(f->CreateStream(&stream)) &&
                    SUCCEEDED(stream->InitializeFromFilename(jpg.c_str(), GENERIC_WRITE)) &&
                    SUCCEEDED(f->CreateEncoder(GUID_ContainerFormatJpeg, nullptr, &enc)) &&
                    SUCCEEDED(enc->Initialize(stream.Get(), WICBitmapEncoderNoCache)) &&
                    SUCCEEDED(enc->CreateNewFrame(&frame, nullptr)) && SUCCEEDED(frame->Initialize(nullptr)) &&
                    SUCCEEDED(frame->SetSize(160, 90)) && SUCCEEDED(frame->SetPixelFormat(&fmt)) &&
                    SUCCEEDED(frame->WritePixels(90, 160 * 3, static_cast<UINT>(px.size()), px.data())) &&
                    SUCCEEDED(frame->Commit()) && SUCCEEDED(enc->Commit());
        }
        CoUninitialize();
        unsigned tw = 0;
        unsigned th = 0;
        const std::string b64 = pz2::screenshotThumbnail(jpg, tw, th);
        const auto rgbAt = [&](unsigned x, unsigned y) {
            // Decode just the 3 bytes of one pixel: base64 4-char groups map to 3 bytes.
            const std::size_t byte = (static_cast<std::size_t>(y) * tw + x) * 3;
            static constexpr char kB64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
            std::array<int, 3> out{};
            for (int c = 0; c < 3; ++c) {
                const std::size_t b = byte + c;
                const std::size_t group = b / 3 * 4;
                std::uint32_t v = 0;
                for (int k = 0; k < 4; ++k) {
                    v = (v << 6) | static_cast<std::uint32_t>(std::strchr(kB64, b64[group + k]) - kB64);
                }
                out[c] = static_cast<int>((v >> (16 - 8 * (b % 3))) & 0xFF);
            }
            return out;
        };
        const bool sized = wrote && tw == 64 && th == 36 && b64.size() == 64 * 36 * 3 / 3 * 4;
        const auto left = sized ? rgbAt(4, 18) : std::array<int, 3>{};
        const auto right = sized ? rgbAt(60, 18) : std::array<int, 3>{};
        check(sized && left[0] > 200 && left[2] < 60 && right[2] > 200 && right[0] < 60,
              "report: WIC thumbnail is 64x36 RGB with colours in place");
        unsigned bw = 1;
        unsigned bh = 1;
        check(pz2::screenshotThumbnail(dir / "missing.jpg", bw, bh).empty() && bw == 0 && bh == 0,
              "report: missing image gives no thumbnail");
        fs::remove_all(dir, tec);
    }

    // Crash handler pure helpers: privacy scrubbing, crash report formatting, GitHub URL builder, crash discovery.
    {
        const std::string scrubbed = pz2::scrubSensitiveText(
            R"(C:\Users\AliceSmith\AppData\Local\PZ2Coop on DESKTOP-ABC123 peer 76561198299268369 /Users/AliceSmith/log)",
            "AliceSmith", "DESKTOP-ABC123", true);
        check(scrubbed.find("AliceSmith") == std::string::npos, "scrub strips Windows username");
        check(scrubbed.find("DESKTOP-ABC123") == std::string::npos, "scrub strips computer name");
        check(scrubbed.find("76561198299268369") == std::string::npos, "scrub masks Steam64 ID when requested");
        check(scrubbed.find("<USER>") != std::string::npos && scrubbed.find("<PC>") != std::string::npos &&
                  scrubbed.find("<STEAM_ID>") != std::string::npos,
              "scrub inserts safe placeholders");
        // SAF-01: a folder name with a space, the USERNAME or another, is scrubbed whole; text after a bare name stays.
        const auto scrub = [](std::string_view text, std::string_view user) {
            return pz2::scrubSensitiveText(text, user, "PC1", false);
        };
        check(scrub(R"(C:\Users\John Smith\AppData\x)", "John Smith") == R"(C:\Users\<USER>\AppData\x)" &&
                  scrub(R"(C:\Users\Jane Doe\AppData)", "John Smith") == R"(C:\Users\<USER>\AppData)" &&
                  scrub(R"(C:\Users\John Smith\x)", "John") == R"(C:\Users\<USER>\x)" &&
                  scrub(R"({"p":"C:\\Users\\Jane Doe\\x"})", "") == R"({"p":"C:\\Users\\<USER>\\x"})" &&
                  scrub(R"(C:\Users\<USER> Smith\x)", "") == R"(C:\Users\<USER>\x)",
              "SAF-01: spaced profile folder names scrubbed whole");
        check(scrub("open C:\\Users\\John Smith failed\nnext", "John Smith") == "open C:\\Users\\<USER> failed\nnext" &&
                  scrub("C:\\Users\\Public\\Documents", "John") == "C:\\Users\\Public\\Documents",
              "SAF-01: text after a path that ends at the name is kept");

        check(pz2::isActionLine("LOG  lua: build sync: local place group 7 at 1,2,3") &&
                  pz2::isActionLine("LOG  lua: tool: Select") &&
                  pz2::isActionLine("LOG  lua: [PhysicsSync] re-seat h=3 done 1 -> 2") &&
                  pz2::isActionLine("LOG  lua: vehicles: friend exited vehicle"),
              "actions: local, friend, tool and re-seat lines count as actions");
        check(!pz2::isActionLine("LOG  net: slot 0 link ping 349 ms") && !pz2::isActionLine("LOG  lua: alive: role=host") &&
                  !pz2::isActionLine("LOG  lua: presence: friend pose lost (no update for 5 s)") &&
                  !pz2::isActionLine("LOG  lua: undo: Ctrl+Z/Ctrl+Y hook installed") && !pz2::isActionLine(""),
              "actions: routine lines do not");
        {
            namespace fs = std::filesystem;
            std::error_code aec;
            const fs::path dir = fs::temp_directory_path() / "pz2coop_selftest_actions";
            fs::remove_all(dir, aec);
            fs::create_directories(dir, aec);
            pz2::setCrashContextLogDir(dir);
            for (int i = 0; i < 12; ++i) {
                pz2::recordDiagLineForCrash("LOG  lua: tool: Tool" + std::string(1, static_cast<char>('A' + i)));
            }
            for (int i = 1; i <= 3; ++i) {
                pz2::recordDiagLineForCrash("LOG  lua: terrain sync: remote terrain stroke (" + std::to_string(i) +
                                            " dabs) applied");
            }
            for (int i = 0; i < 200; ++i) {
                pz2::recordDiagLineForCrash("LOG  net: slot 0 link ping 1 ms");
            }
            pz2::setCrashContextLuaError("pz2coop.bridge.lua:12: boom");
            check(pz2::writeLuaStallReport(60.0), "actions: freeze report written");
            pz2::setCrashContextLuaError("");
            std::string name;
            std::string summary;
            std::string text;
            if (pz2::findLatestCrashLog(dir, name, summary)) {
                std::ifstream in(dir / name, std::ios::binary);
                text.assign(std::istreambuf_iterator<char>(in), {});
            }
            const std::size_t actions = text.find("--- Last Actions");
            check(actions != std::string::npos && actions < text.find("--- Thread Stacks"),
                  "actions: listed above the stacks");
            const std::size_t stacks = text.find("--- Thread Stacks");
            check(text.find("--- Recent Diagnostic Lines") < stacks &&
                      text.find("last_lua_error: pz2coop.bridge.lua:12: boom") < actions,
                  "SAF-09/10: freeze report has the Lua error and the diag lines before the stacks");
            check(text.find("tool: ToolC") == std::string::npos && text.find("tool: ToolD") != std::string::npos &&
                      text.find("remote terrain stroke (3 dabs) applied (x3)") != std::string::npos,
                  "actions: last 10 kept past 200 routine lines, repeats folded into one");
            pz2::setCrashContextLogDir({});
            fs::remove_all(dir, aec);
        }

        {
            namespace fs = std::filesystem;
            // Crash report writer: synthetic write at null+0x58 (same shape as report #38/#40/#41/#42).
            const fs::path dir = fs::temp_directory_path() / "pz2coop_selftest_crash2";
            std::error_code aec;
            fs::remove_all(dir, aec);
            fs::create_directories(dir, aec);
            pz2::setCrashContextLogDir(dir);
            pz2::setCrashContextRoom("109775243986478921");
            pz2::setCrashContextBusy("building friend avatar");
            pz2::takeTraceLines();
            for (int i = 1; i <= 230; ++i) {
                pz2::recordTrace("spawn body " + std::to_string(i) + (i == 230 ? " last" : ""));
            }
            pz2::recordTrace("~rx 0x20 from=1 q=7");
            pz2::recordTrace("~tx 0x20 q=3");
            pz2::recordTrace("~rx 0x20 from=1 q=8");
            const std::vector<std::string> trace = pz2::takeTraceLines();
            check(trace.size() == 200 && trace.back().ends_with(" rx 0x20 from=1 q=8 (x2)") &&
                      trace[198].ends_with(" tx 0x20 q=3") && trace[197].ends_with(" spawn body 230 last") &&
                      trace[0].ends_with(" spawn body 33") && trace[0].starts_with("trace @"),
                  "history: 200 newest kept, spawns never folded, packets folded across each other");
            check(pz2::takeTraceLines().empty(), "history: a second report does not repeat it");
            pz2::recordDiagLineForCrash("LOG  trace @123 dumped history line");
            check(pz2::sessionClockLine().starts_with("clock: room=") && !pz2::sessionClockLine().starts_with("clock: room=-") &&
                      pz2::sessionClockLine().find(" utc=20") != std::string::npos,
                  "clock line: hashed room + utc");
            check(pz2::writeSyntheticCrashReport(), "crash writer: synthetic report written");
            std::string name, summary, text;
            if (pz2::findLatestCrashLog(dir, name, summary)) {
                std::ifstream in(dir / name, std::ios::binary);
                text.assign(std::istreambuf_iterator<char>(in), {});
            }
            check(text.find("fault_kind: null object (write at null+0x58)") != std::string::npos,
                  "crash writer: null object named");
            check(text.find("\nutc: 20") != std::string::npos && text.find("\nroom: ") != std::string::npos &&
                      text.find("109775243986478921") == std::string::npos,
                  "crash writer: utc + hashed room (lobby number never written)");
            check(text.find("in_flight: building friend avatar (set ") != std::string::npos,
                  "crash writer: in-flight work printed with its age");
            check(text.find("memory: game_commit=") != std::string::npos &&
                      text.find("game_build: PlanetZoo2.exe stamp=0x") != std::string::npos,
                  "crash writer: memory + build id");
            check(text.find("signature: game_functions=") != std::string::npos &&
                      text.find("--- Last Mod Lines") != std::string::npos,
                  "crash writer: signature + last mod lines");
            const std::size_t history = text.find("--- Mod History");
            check(history != std::string::npos && history > text.find("--- Recent Diagnostic Lines") &&
                      text.find("spawn body 230 last", history) != std::string::npos &&
                      text.find("rx 0x20 from=1 q=8 (x2)", history) != std::string::npos &&
                      text.find("dumped history line") == std::string::npos,
                  "crash writer: mod history at the end, not doubled");
            const std::size_t stackAt = text.find("--- Stack Trace");
            check(stackAt != std::string::npos && text.find("#00 ", stackAt) != std::string::npos &&
                      text.find("pz2coop_selftest", stackAt) != std::string::npos,
                  "crash writer: stack starts at the fault (this exe), not inside the handler");
            pz2::setCrashContextBusy("");
            pz2::setCrashContextRoom("");
            check(!pz2::isLowMemorySample(8000, 20000, 4000) && pz2::isLowMemorySample(8000, 20000, 500) &&
                      pz2::isLowMemorySample(19000, 20000, 4000),
                  "session marker: low-memory rule");
            // A marker left behind by a run with memory nearly full becomes a crash report on the next start.
            {
                std::ofstream m(dir / "session.marker", std::ios::binary);
                m << "utc=2026-12-22T09:00:00Z\nmod_version=0.6.8\ngame_mode=Sandbox\ncoop_role=client\n"
                     "game_commit_mb=6600\ncommit_used_mb=19500\ncommit_limit_mb=20000\nram_free_mb=300\n"
                     "ram_total_mb=16000\nlast_action=build sync: remote place applied\n";
            }
            for (const auto& e : fs::directory_iterator(dir)) {
                if (e.path().filename().string().rfind("crash_", 0) == 0) fs::remove(e.path(), aec);
            }
            const std::string note = pz2::startSessionMarker(dir);
            check(note.find("without a clean exit") != std::string::npos &&
                      note.find("memory was nearly full") != std::string::npos,
                  "session marker: previous unclean exit noted with memory");
            std::string name2, summary2, text2;
            if (pz2::findLatestCrashLog(dir, name2, summary2)) {
                std::ifstream in(dir / name2, std::ios::binary);
                text2.assign(std::istreambuf_iterator<char>(in), {});
            }
            check(text2.find("trigger: UnexplainedExit") != std::string::npos &&
                      text2.find("last_sample_commit_used_mb=19500") != std::string::npos,
                  "session marker: low-memory vanish writes a crash report");
            check(fs::exists(dir / "session.marker"), "session marker: new marker created for this run");
            pz2::markCleanExit();
            check(!fs::exists(dir / "session.marker"), "session marker: clean exit deletes it");
            pz2::setCrashContextLogDir({});
            fs::remove_all(dir, aec);
        }

        pz2::CrashReportInput cr;
        cr.exceptionCode = 0xC0000005;
        cr.faultModule = "PlanetZoo2.exe";
        cr.faultRva = 0x36DA7D;
        cr.modVersion = "0.6.1";
        cr.gameMode = "ScenarioCareer";
        cr.scenario = "Career_Zoo_02_02";
        cr.coopRole = "client";
        cr.peerCount = 1;
        cr.activeTool = "StaffPlacement";
        cr.lastLuaError = "test lua stack";
        cr.stack.push_back({"PlanetZoo2.exe", 0x36DA7D});
        cr.stack.push_back({"version.dll", 0x1234});
        cr.recentDiag.push_back("LOG test line");
        const std::string report = pz2::formatCrashReport(cr);
        check(report.find("0xC0000005") != std::string::npos &&
                  report.find("PlanetZoo2.exe+0x36DA7D") != std::string::npos &&
                  report.find("ScenarioCareer scenario=Career_Zoo_02_02") != std::string::npos &&
                  report.find("last_lua_error: test lua stack") != std::string::npos,
              "crash report formats exception, module+RVA, mode, and Lua error");

        const std::string url = pz2::buildGitHubIssueUrl("[Crash] 0.6.1", std::string(4000, 'A'));
        check(url.starts_with("https://github.com/TylerBits/Planet-Zoo-2-Co-op/issues/new?template=bug_report.md&"),
              "GitHub issue URL points to public repo template");
        check(url.size() <= 1800 && url.back() != '%', "GitHub issue URL bounded and does not split percent escapes");

        check(pz2::isSafeCrashLogName("crash_20261208_093007.log"), "valid crash log filename accepted");
        check(!pz2::isSafeCrashLogName("../crash_20261208_093007.log") && !pz2::isSafeCrashLogName("diag.log"),
              "unsafe or non-crash filenames rejected");

        pz2::CoopPrefs p;
        check(p.setOption("last_seen_crash", "crash_20261208_093007.log"), "last_seen_crash option accepts valid name");
        check(!p.setOption("last_seen_crash", "..\\evil.log"), "last_seen_crash rejects path traversal");
        const pz2::CoopPrefs p2 = pz2::CoopPrefs::parse(p.serialize());
        check(p2.lastSeenCrash == "crash_20261208_093007.log", "last_seen_crash round-trips through prefs");

        // CRASH-01: VEH fatal exception filter accepts fatal crashes and rejects benign C++/debug/guard exceptions.
        check(pz2::isFatalVehException(0xC0000005u, 0) && pz2::isFatalVehException(0xC0000374u, 0) &&
                  pz2::isFatalVehException(0xC0000409u, 0) && pz2::isFatalVehException(0x40000015u, 0) &&
                  pz2::isFatalVehException(0xE0000001u, 1),
              "CRASH-01: VEH accepts access violation, heap/stack corruption, fatal exit, and non-continuable errors");
        check(!pz2::isFatalVehException(0xE06D7363u, 1) && !pz2::isFatalVehException(0x406D1388u, 0) &&
                  !pz2::isFatalVehException(0x40010006u, 0) && !pz2::isFatalVehException(0x80000001u, 0) &&
                  !pz2::isFatalVehException(0x80000003u, 0),
              "CRASH-01: VEH ignores MSVC C++ throws, SetThreadName, OutputDebugString, guard pages, and breakpoints");
    }

    // NET-07: LobbyLivenessTracker prunes stale/closed/timed-out friend lobbies and rejects invalid IDs.
    {
        pz2::LobbyLivenessTracker tracker;
        const std::uint64_t badId = 0x0110000100000001ULL; // user SteamID, not a lobby
        const std::uint64_t lobbyA = pz2::kLobbyIdPrefix | 0x1111ULL;
        const std::uint64_t lobbyB = pz2::kLobbyIdPrefix | 0x2222ULL;
        const std::uint64_t lobbyC = pz2::kLobbyIdPrefix | 0x3333ULL;
        const std::uint64_t lobbyD = pz2::kLobbyIdPrefix | 0x4444ULL;

        check(!pz2::LobbyLivenessTracker::isValidLobbyId(badId) && !tracker.isVisible(badId, 1000) &&
                  !tracker.shouldProbe(badId, 1000),
              "NET-07: non-lobby SteamID rejected by LobbyLivenessTracker");

        // Fresh lobby: visible initially, probe sent, verified live.
        check(tracker.isVisible(lobbyA, 1000) && tracker.shouldProbe(lobbyA, 1000), "NET-07: new lobby probed");
        tracker.noteProbeSent(lobbyA, 1000);
        check(!tracker.shouldProbe(lobbyA, 2000), "NET-07: pending lobby throttled before retry interval");
        check(!tracker.noteDataUpdate(lobbyA, true, false, true, 1200), "NET-07: live reply keeps lobby visible");
        check(tracker.isVisible(lobbyA, 5000) && !tracker.shouldProbe(lobbyA, 4000) &&
                  tracker.shouldProbe(lobbyA, 5300),
              "NET-07: live lobby re-probed after refresh interval");

        // Host closes lobby -> closed flag prunes immediately and reports visibility change.
        check(tracker.noteDataUpdate(lobbyA, true, true, true, 5400), "NET-07: pz2coop_closed=1 flips visibility");
        check(!tracker.isVisible(lobbyA, 5500), "NET-07: closed lobby hidden");

        // Steam reports LobbyDataUpdate success=false (host crashed/quit and Steam GC'd lobby).
        tracker.noteProbeSent(lobbyB, 1000);
        check(tracker.noteDataUpdate(lobbyB, false, false, false, 1500), "NET-07: failed LobbyDataUpdate prunes lobby");
        check(!tracker.isVisible(lobbyB, 1600), "NET-07: dead lobby hidden");

        // Missing pz2coop_code on a lobby clears it.
        tracker.noteProbeSent(lobbyC, 1000);
        check(tracker.noteDataUpdate(lobbyC, true, false, false, 1500), "NET-07: lobby without pz2coop_code pruned");
        check(!tracker.isVisible(lobbyC, 1600), "NET-07: codeless lobby hidden");

        // Unanswered RequestLobbyData times out after kPendingTimeoutMs.
        tracker.noteProbeSent(lobbyD, 1000);
        check(tracker.isVisible(lobbyD, 6999) && !tracker.isVisible(lobbyD, 7000),
              "NET-07: unanswered pending lobby hides after timeout");

        // markDead immediately hides an alive lobby (e.g. failed or abandoned JoinLobby).
        tracker.noteDataUpdate(lobbyD, true, false, true, 8000);
        check(tracker.isVisible(lobbyD, 8100) && tracker.markDead(lobbyD, 8200) && !tracker.isVisible(lobbyD, 8300),
              "NET-07: markDead immediately hides abandoned lobby");

        // Old entries evicted by pruneOld.
        tracker.pruneOld(8300 + pz2::LobbyLivenessTracker::kEvictAfterMs + 1000);
        check(tracker.size() == 0, "NET-07: stale tracker entries evicted");
    }

    // UI-03: validateUiOverlayFile rejects missing, empty, truncated, and bad-header files.
    {
        namespace fs = std::filesystem;
        std::error_code ec;
        const fs::path dir = fs::temp_directory_path(ec) / "pz2coop_ui_validate_selftest";
        fs::remove_all(dir, ec);
        fs::create_directories(dir, ec);
        std::string reason;
        const fs::path missing = dir / "missing.ovl";
        check(!pz2::validateUiOverlayFile(missing, 0, reason) && !reason.empty(),
              "UI-03: missing OVL rejected");

        const fs::path emptyFile = dir / "empty.ovl";
        {
            std::ofstream out(emptyFile, std::ios::binary);
        }
        check(!pz2::validateUiOverlayFile(emptyFile, 0, reason), "UI-03: 0-byte OVL rejected");

        const fs::path badMagic = dir / "badmagic.ovl";
        {
            std::ofstream out(badMagic, std::ios::binary);
            std::string junk(256, 'X');
            out.write(junk.data(), static_cast<std::streamsize>(junk.size()));
        }
        check(!pz2::validateUiOverlayFile(badMagic, 0, reason) && reason.find("OVL") != std::string::npos,
              "UI-03: corrupt/non-FRES OVL rejected");
        check(!pz2::validateUiOverlayFile(badMagic, 512, reason) && reason.find("size") != std::string::npos,
              "UI-03: size mismatch OVL rejected");
        fs::remove_all(dir, ec);
    }

    std::printf("selftest: %d check(s) failed\n", g_failures);
    return g_failures == 0 ? 0 : 1;
}
