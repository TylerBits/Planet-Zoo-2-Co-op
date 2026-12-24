#pragma once

#include "file_bridge.hpp"

#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace pz2 {

// Lua <-> DLL bridge through a Lua table used as shared memory.
//
// Retail Planet Zoo 2 disables api.debug file I/O and Lua HTTP, so Lua has no I/O of its own. Lua can
// however write integers into a table's array part, which sits at a fixed address (Lua's GC never
// moves objects and the table is never resized). The DLL finds that array once by its magic values
// and both sides then exchange the same text-line protocol as file_bridge.hpp through two rings.
//
// Table layout (Lua 1-based slot index; every slot holds a Lua integer):
//   1..4   kMemMagic + 1 .. + 4   (discovery pattern; the stride between them gives the TValue size)
//   5      DLL claim nonce        (DLL writes; Lua waits for non-zero)
//   6      Lua heartbeat          (Lua increments every frame; proves a found table is live, once)
//   7      protocol version       (Lua writes kMemVersion)
//   8      UI overlay status      (DLL writes: 0 = pending, 1 = ready, -1 = failed; guards LoadOverlay)
//   9/10   Lua -> DLL ring head (Lua) / tail (DLL), in slots
//   11/12  DLL -> Lua ring head (DLL) / tail (Lua), in slots
//   17 ..  Lua -> DLL data, kMemRingSlots slots; then DLL -> Lua data, kMemRingSlots slots
// Each data slot carries 8 bytes of text, little-endian. Producers pad a finished batch with '\n'.
inline constexpr std::int64_t kMemMagic = 0x5A32434F4F500000LL;
inline constexpr std::int64_t kMemVersion = 1;
inline constexpr std::size_t kMemRingSlots = 8192;
inline constexpr std::size_t kMemHeaderSlots = 16;
inline constexpr std::size_t kMemTotalSlots = kMemHeaderSlots + 2 * kMemRingSlots;

// Pure helpers (selftest): find the magic run in a memory image; returns {offset, stride} or {npos, 0}.
struct MagicHit {
    std::size_t offset;
    std::size_t stride;
};
MagicHit findMemMagic(const std::uint8_t* data, std::size_t size);

inline constexpr auto kFastDiscoveryInterval = std::chrono::milliseconds(250);
// Counted from DLL start. Lua starts about 43 s in on a slow PC: past the window, the 5 s interval could miss the main
// menu and leave it without the co-op UI for that whole run (report #15).
inline constexpr auto kFastDiscoveryWindow = std::chrono::minutes(5);
inline constexpr auto kDiscoveryInterval = std::chrono::seconds(5);

// Startup scans run quickly until Lua's bridge table is first adopted (UI-01), then back off to 5 s.
constexpr std::chrono::milliseconds discoveryInterval(bool everAdopted, std::chrono::steady_clock::duration elapsed) {
    if (!everAdopted && elapsed < kFastDiscoveryWindow) {
        return kFastDiscoveryInterval;
    }
    return std::chrono::duration_cast<std::chrono::milliseconds>(kDiscoveryInterval);
}

// Freeze watchdog: a live Lua table whose heartbeat stops this long means the game's main thread is stuck.
// Long enough to skip loading screens, which also pause Lua for many seconds.
inline constexpr auto kLuaStallReport = std::chrono::seconds(60);
// CRS-02: a big zoo took 114 s to load and was reported as a freeze. Between two zoos Lua says so ("zoo_loading").
inline constexpr auto kLuaStallReportLoading = std::chrono::seconds(300);
constexpr bool isLuaStall(bool verified, bool alreadyReported, std::chrono::steady_clock::duration sinceBeat,
                          bool zooLoading = false) {
    return verified && !alreadyReported && sinceBeat >= (zooLoading ? kLuaStallReportLoading : kLuaStallReport);
}
void setZooLoading(bool loading);

class MemBridge {
public:
    using Clock = std::chrono::steady_clock;

    // Moves text between the shared table and the protocol core. Call often from the IPC thread.
    void poll(FileBridge& protocol, const FileBridge::Deliver& deliver, Clock::time_point now);
    bool connected() const { return base_ != nullptr; }

private:
    void startDiscovery();
    void adopt(std::uint8_t* base, std::size_t stride);
    void lose(const char* why, FileBridge& protocol);
    bool readSlots(std::size_t first, std::size_t count, std::vector<std::int64_t>& out) const;
    bool writeSlots(std::size_t first, const std::int64_t* values, std::size_t count);

    std::uint8_t* base_ = nullptr; // address of slot 1's TValue
    std::size_t stride_ = 0;
    std::vector<std::uint8_t> tagBytes_; // bytes after the 8-byte value in an integer TValue
    std::int64_t outTail_ = 0;
    std::int64_t inHead_ = 0;
    std::int64_t lastBeat_ = 0;
    bool verified_ = false;
    bool stallReported_ = false;
    bool everAdopted_ = false;
    bool wasScanning_ = false;
    Clock::time_point firstPoll_{};
    Clock::time_point lastBeatChange_{};
    Clock::time_point nextDiscovery_{};
    std::string rxPartial_;
    std::string txBacklog_;

    // Discovery runs on a worker thread (a full scan takes seconds).
    std::atomic<bool> scanning_{false};
    std::atomic<std::uint8_t*> foundBase_{nullptr};
    std::atomic<std::size_t> foundStride_{0};
};

} // namespace pz2
