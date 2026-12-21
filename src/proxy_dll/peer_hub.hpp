#pragma once

// Connections, roles and relaying of one co-op session, without any Steam calls (those are passed in), so the self-test
// can run a whole lobby in memory. The host is slot 0; every guest is connected to the host only, and the host checks,
// stamps and forwards what guests send. Single-threaded: called by the Steam side under its lock.

#include "lz4_codec.hpp"
#include "spsc_queue.hpp"
#include "steam_p2p.hpp"

#include <array>
#include <cstdint>
#include <cstring>
#include <deque>
#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace pz2 {

inline constexpr std::size_t kMaxPlayers = 16; // host included (e.g. 4 builders + 12 guests; fits uint16_t slot mask)

enum class PeerRole : std::uint8_t { Builder, Viewer };

// Host only: what a guest of this role may send. Types that only the host originates are refused for every guest.
// viewerDrives: the host lets view-only guests drive (VEH-14), so their car pose passes too.
constexpr bool mayGuestSend(PeerRole role, PacketType t, bool viewerDrives = false) {
    if (isHostOnly(t)) {
        return false;
    }
    if (role == PeerRole::Builder) {
        return true;
    }
    return t == PacketType::HANDSHAKE_HELLO || t == PacketType::SAVE_LOADING || t == PacketType::CURSOR_TRANSFORM_20HZ ||
           t == PacketType::PRESENCE_AVATAR || (viewerDrives && t == PacketType::VEHICLE_POSE_20HZ);
}

enum class SendResult { Ok, Full, Failed };

class PeerHub {
public:
    using Conn = std::uint32_t;
    struct Callbacks {
        std::function<SendResult(Conn, const std::uint8_t* data, std::uint32_t size, bool reliable)> send;
        std::function<void(PacketType, std::uint8_t sender, const std::uint8_t* body, std::uint32_t size)> deliver;
        std::function<void(Conn, const char* why)> drop; // the caller closes it and calls removePeer
    };
    struct Peer {
        Conn conn = 0;
        std::uint64_t steamId = 0;
        PeerRole role = PeerRole::Builder;
        std::uint32_t sendSeq = 0;
        std::array<std::array<std::uint32_t, 256>, kMaxPlayers> lastRecvSeq{}; // [sender][type]
        std::deque<std::shared_ptr<const std::vector<std::uint8_t>>> backlog;
        std::size_t backlogBytes = 0; // park saves not counted
        std::uint64_t sentBytes = 0;
        bool dropping = false;
        bool saving = false;    // between SAVE_BEGIN and SAVE_LOAD_COMMIT: the only guests that get save packets
        std::uint32_t echo = 0; // saves begun whose SAVE_LOADING is still to come; while not 0, its edits come back to it
    };

    explicit PeerHub(Callbacks callbacks) : cb_(std::move(callbacks)) {}

    bool viewerDrives = false; // host setting "guest_drive"; kept across reset()

    void reset(bool host) {
        host_ = host;
        op_ = 0;
        for (auto& p : peers_) {
            p.reset();
        }
        for (auto& p : pendingUnreliable_) {
            p.clear();
        }
    }

    // Host: the guest's slot (1..limit-1). Guest: the host, always slot 0. -1 = full.
    int addPeer(Conn conn, std::uint64_t steamId, std::size_t limit = kMaxPlayers) {
        for (std::size_t i = host_ ? 1 : 0; i < (host_ ? std::min(limit, kMaxPlayers) : 1); ++i) {
            if (!peers_[i]) {
                peers_[i] = std::make_unique<Peer>();
                peers_[i]->conn = conn;
                peers_[i]->steamId = steamId;
                return static_cast<int>(i);
            }
        }
        return -1;
    }

    int slotOf(Conn conn) const {
        for (std::size_t i = 0; i < kMaxPlayers; ++i) {
            if (peers_[i] && peers_[i]->conn == conn) {
                return static_cast<int>(i);
            }
        }
        return -1;
    }

    const Peer* peer(std::size_t slot) const { return slot < kMaxPlayers ? peers_[slot].get() : nullptr; }

    std::size_t builderCount() const {
        std::size_t n = 0;
        for (std::size_t i = 1; host_ && i < kMaxPlayers; ++i) {
            if (peers_[i] && peers_[i]->role == PeerRole::Builder) {
                ++n;
            }
        }
        return n;
    }

    // Sets a remote guest's role. When promoting to Builder past maxBuilders, demotes the lowest-slot
    // existing builder so the host can hand off a single builder slot in one click (0 = no remote builders).
    bool setRole(std::size_t slot, PeerRole role, std::size_t maxBuilders = kMaxPlayers - 1) {
        if (!host_ || slot == 0 || slot >= kMaxPlayers || !peers_[slot]) {
            return false;
        }
        if (role == PeerRole::Builder) {
            if (maxBuilders == 0) {
                return false;
            }
            if (peers_[slot]->role != PeerRole::Builder) {
                while (builderCount() >= maxBuilders) {
                    std::size_t demote = kMaxPlayers;
                    for (std::size_t i = 1; i < kMaxPlayers; ++i) {
                        if (i != slot && peers_[i] && peers_[i]->role == PeerRole::Builder) {
                            demote = i;
                            break;
                        }
                    }
                    if (demote == kMaxPlayers) {
                        break;
                    }
                    peers_[demote]->role = PeerRole::Viewer;
                }
            }
        }
        peers_[slot]->role = role;
        return true;
    }

    void removePeer(Conn conn) {
        const int slot = slotOf(conn);
        if (slot >= 0) {
            peers_[static_cast<std::size_t>(slot)].reset();
        }
    }

    std::size_t count() const {
        std::size_t n = 0;
        for (const auto& p : peers_) {
            n += p ? 1 : 0;
        }
        return n;
    }

    // A message of this game, [type][payload]: to everyone connected to us, or only to the slots in `to` (reliable
    // types; bit n = slot n).
    void sendLocal(std::vector<std::uint8_t>&& data, std::uint16_t to = kToAll) {
        if (data.empty() || !isKnownPacketType(data[0]) || data.size() - 1 > kMaxPayloadSize) {
            return;
        }
        const auto type = static_cast<PacketType>(data[0]);
        const auto size = static_cast<std::uint32_t>(data.size() - 1);
        const std::uint32_t fixed = fixedPayloadSize(type);
        if ((fixed != 0 && fixed != size) || (isHostOnly(type) && !host_)) {
            return;
        }
        if (isUnreliable(type)) {
            pendingUnreliable_[data[0]] = std::move(data); // only the newest one leaves
            return;
        }
        const auto frame = makeFrame(type, data.data() + 1, size, 0, nextOp(type));
        for (std::size_t i = 0; i < kMaxPlayers; ++i) {
            if (peers_[i] && ((to >> i) & 1) != 0 && (countsAsBacklog(type) || peers_[i]->saving)) {
                peers_[i]->saving = peers_[i]->saving && type != PacketType::SAVE_LOAD_COMMIT;
                queueReliable(*peers_[i], type, frame);
            }
        }
    }

    // Join fence: what is relayed before this call is in the save these guests get, what comes after is not. Until a
    // guest says that it loads the save, its own edits are sent back to it: its zoo is about to be replaced.
    void saveBegin(std::uint16_t to) {
        for (std::size_t i = 1; host_ && i < kMaxPlayers; ++i) {
            if (peers_[i] && ((to >> i) & 1) != 0) {
                peers_[i]->saving = true;
                ++peers_[i]->echo;
                sendText(i, PacketType::SAVE_BEGIN, "{}");
            }
        }
    }

    // The save of these guests was given up.
    void saveFail(std::uint16_t to) {
        for (std::size_t i = 1; host_ && i < kMaxPlayers; ++i) {
            if (peers_[i] && ((to >> i) & 1) != 0 && peers_[i]->saving) {
                peers_[i]->saving = false;
                peers_[i]->echo -= peers_[i]->echo != 0 ? 1 : 0;
                sendText(i, PacketType::SAVE_BEGIN, R"({"op":"fail"})");
            }
        }
    }

    void sendText(std::size_t slot, PacketType type, std::string_view json) {
        sendTo(slot, type, reinterpret_cast<const std::uint8_t*>(json.data()), static_cast<std::uint32_t>(json.size()));
    }

    // One guest only (host), or the host (guest).
    void sendTo(std::size_t slot, PacketType type, const std::uint8_t* payload, std::uint32_t size) {
        if (slot < kMaxPlayers && peers_[slot] && !isUnreliable(type) && size <= kMaxPayloadSize) {
            queueReliable(*peers_[slot], type, makeFrame(type, payload, size, 0, nextOp(type)));
        }
    }

    void flushReliable() {
        for (auto& p : peers_) {
            if (p) {
                flushPeer(*p);
            }
        }
    }

    void flushUnreliable() {
        for (auto& data : pendingUnreliable_) {
            if (data.empty()) {
                continue;
            }
            for (auto& p : peers_) {
                if (p) {
                    sendUnreliable(*p, static_cast<PacketType>(data[0]), data.data() + 1,
                                   static_cast<std::uint32_t>(data.size() - 1), 0);
                }
            }
            data.clear();
        }
    }

    // Everything from the wire is untrusted: validated before it reaches the game or another guest.
    void receive(Conn conn, const std::uint8_t* data, std::size_t size) {
        const int slot = slotOf(conn);
        if (slot < 0 || data == nullptr || size < sizeof(PacketHeader) || size > kMaxPacketSize) {
            return;
        }
        Peer& from = *peers_[static_cast<std::size_t>(slot)];
        if (from.dropping) {
            return;
        }
        PacketHeader header{};
        std::memcpy(&header, data, sizeof(header));
        if (header.magic == kPacketMagic && header.version != kProtocolVersion) {
            dropPeer(from, "mod version mismatch");
            return;
        }
        const auto payloadSize = static_cast<std::uint32_t>(size - sizeof(PacketHeader));
        const auto typeByte = static_cast<std::uint8_t>(header.type);
        const PacketType type = header.type;
        if (header.magic != kPacketMagic || (header.flags & ~kFlagLz4) != 0 || header.payload_size != payloadSize ||
            !isKnownPacketType(typeByte)) {
            return;
        }
        // A guest never names its own sender: the host knows it from the connection.
        const std::size_t sender = host_ ? static_cast<std::size_t>(slot) : header.sender;
        if (host_ ? !mayGuestSend(from.role, type, viewerDrives) : (sender >= kMaxPlayers || (isHostOnly(type) && sender != 0))) {
            return;
        }
        if (isUnreliable(type)) {
            std::uint32_t& last = from.lastRecvSeq[sender][typeByte];
            if (header.sequence <= last) {
                return; // stale or out of order
            }
            last = header.sequence;
        }
        const std::uint8_t* body = data + sizeof(PacketHeader);
        std::uint32_t bodySize = payloadSize;
        std::vector<std::uint8_t> plainStore;
        if ((header.flags & kFlagLz4) != 0) {
            auto plain = lz4DecompressPayload(body, bodySize, kMaxPayloadSize);
            if (!plain) {
                return;
            }
            plainStore = std::move(*plain);
            body = plainStore.data();
            bodySize = static_cast<std::uint32_t>(plainStore.size());
        }
        const std::uint32_t fixed = fixedPayloadSize(type);
        if (fixed != 0 && fixed != bodySize) {
            return;
        }
        if (type == PacketType::SAVE_LOADING) {
            from.echo -= host_ && from.echo != 0 ? 1 : 0;
            if (host_) {
                cb_.deliver(type, static_cast<std::uint8_t>(sender), body, bodySize);
            }
            return;
        }
        // The hello describes one game to its direct partner (zoo mode, version), so it is never passed on.
        if (host_ && type != PacketType::HANDSHAKE_HELLO) {
            relay(from, type, static_cast<std::uint8_t>(sender), body, bodySize);
        }
        cb_.deliver(type, static_cast<std::uint8_t>(sender), body, bodySize);
    }

private:
    using Frame = std::shared_ptr<const std::vector<std::uint8_t>>;
    // A guest this far behind on edits cannot catch up; it is dropped so it never holds up the others.
    static constexpr std::size_t kMaxBacklogBytes = 64u * 1024 * 1024;

    // Edits get their place in the one order everybody applies them in; assigned by the host only.
    std::uint32_t nextOp(PacketType type) { return host_ && isEchoGuarded(type) && !isUnreliable(type) ? ++op_ : 0; }

    void relay(const Peer& from, PacketType type, std::uint8_t sender, const std::uint8_t* body, std::uint32_t size) {
        Frame frame;
        const std::uint32_t op = nextOp(type);
        for (auto& p : peers_) {
            if (!p || (p.get() == &from && (from.echo == 0 || !isEchoGuarded(type) || isUnreliable(type)))) {
                continue;
            }
            if (isUnreliable(type)) {
                sendUnreliable(*p, type, body, size, sender);
            } else {
                if (!frame) {
                    frame = makeFrame(type, body, size, sender, op); // one buffer for all
                }
                queueReliable(*p, type, frame);
            }
        }
    }

    static Frame makeFrame(PacketType type, const std::uint8_t* payload, std::uint32_t size, std::uint8_t sender,
                           std::uint32_t op, std::uint32_t sequence = 0) {
        std::uint16_t flags = 0;
        const std::uint8_t* wire = payload;
        std::uint32_t wireSize = size;
        std::vector<std::uint8_t> compressed;
        // LZ4 for larger reliable payloads (save chunks, blueprints, area regions) when smaller on the wire.
        if (!isUnreliable(type) && payload != nullptr && size >= 256) {
            if (auto lz4 = lz4CompressPayload(payload, size); lz4 && lz4->size() <= kMaxPayloadSize) {
                compressed = std::move(*lz4);
                wire = compressed.data();
                wireSize = static_cast<std::uint32_t>(compressed.size());
                flags = kFlagLz4;
            }
        }
        PacketHeader header{};
        header.magic = kPacketMagic;
        header.version = kProtocolVersion;
        header.type = type;
        header.flags = flags;
        header.sequence = sequence;
        header.payload_size = wireSize;
        header.op = op;
        header.sender = sender;
        auto out = std::make_shared<std::vector<std::uint8_t>>(sizeof(header) + wireSize);
        std::memcpy(out->data(), &header, sizeof(header));
        if (wireSize != 0) {
            std::memcpy(out->data() + sizeof(header), wire, wireSize);
        }
        return out;
    }

    static bool countsAsBacklog(PacketType t) {
        return t != PacketType::SAVE_CHUNK_DATA && t != PacketType::SAVE_LOAD_COMMIT;
    }

    void queueReliable(Peer& p, PacketType type, const Frame& frame) {
        if (p.dropping) {
            return;
        }
        p.backlog.push_back(frame);
        if (countsAsBacklog(type)) {
            p.backlogBytes += frame->size();
        }
        flushPeer(p);
        if (p.backlogBytes > kMaxBacklogBytes) {
            dropPeer(p, "too far behind");
        }
    }

    // Steam rejects reliable sends once its buffer is full (e.g. while a park save streams); the rest waits, in order.
    void flushPeer(Peer& p) {
        while (!p.dropping && !p.backlog.empty()) {
            const Frame& frame = p.backlog.front();
            const SendResult result = cb_.send(p.conn, frame->data(), static_cast<std::uint32_t>(frame->size()), true);
            if (result == SendResult::Full) {
                return;
            }
            if (result == SendResult::Failed) {
                // Never silently drop a save chunk or reliable frame: abort cleanly so the peer does not hang.
                dropPeer(p, "reliable send failed");
                return;
            }
            PacketHeader header{};
            std::memcpy(&header, frame->data(), sizeof(header));
            if (countsAsBacklog(header.type)) {
                p.backlogBytes -= frame->size();
            }
            p.sentBytes += frame->size();
            p.backlog.pop_front();
        }
    }

    // Poses to a guest that is still behind on reliable data would only slow it further; a newer one follows anyway.
    void sendUnreliable(Peer& p, PacketType type, const std::uint8_t* body, std::uint32_t size, std::uint8_t sender) {
        if (p.dropping || !p.backlog.empty()) {
            return;
        }
        const Frame frame = makeFrame(type, body, size, sender, 0, ++p.sendSeq);
        cb_.send(p.conn, frame->data(), static_cast<std::uint32_t>(frame->size()), false);
        p.sentBytes += frame->size();
    }

    void dropPeer(Peer& p, const char* why) {
        if (!p.dropping) {
            p.dropping = true;
            p.backlog.clear();
            p.backlogBytes = 0;
            cb_.drop(p.conn, why);
        }
    }

    Callbacks cb_;
    bool host_ = false;
    std::uint32_t op_ = 0;
    std::array<std::unique_ptr<Peer>, kMaxPlayers> peers_;
    std::array<std::vector<std::uint8_t>, 256> pendingUnreliable_{};
};

} // namespace pz2
