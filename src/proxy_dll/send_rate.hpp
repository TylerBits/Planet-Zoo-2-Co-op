#pragma once
// Send rate of one connection while a large transfer (the zoo of a joining player) waits in Steam's buffer.
// Steam sends at most 256 KB/s by default. Player reports #16-#37 show joins pinned at that limit for 30-90 s with every
// packet arriving and a flat ping. The rate grows in steps while the other side really confirms the data that fast, and
// falls back when it does not or when the ping climbs (a full upload line would delay the other players). With nothing
// large waiting, Steam's default applies again.
#include <algorithm>
#include <cstdint>

namespace pz2 {

class SendRate {
public:
    static constexpr std::int32_t kBase = 256 * 1024;
    static constexpr std::int32_t kMax = 1536 * 1024;
    static constexpr std::int64_t kBusyBytes = 64 * 1024; // waiting in Steam: more than live play ever queues

    // Call about once a second. sentBytes: total handed to Steam. waiting: not yet sent, unacked: sent, not confirmed.
    // Returns the bytes per second the connection should use from now on.
    std::int32_t update(double now, std::uint64_t sentBytes, std::int64_t waiting, std::int64_t unacked, int ping) {
        const std::int64_t confirmed = static_cast<std::int64_t>(sentBytes) - waiting - unacked;
        const double dt = now - last_;
        const std::int64_t gained = confirmed - confirmed_;
        const bool measured = busy_ && dt > 0.0;
        last_ = now;
        confirmed_ = confirmed;
        if (waiting < kBusyBytes) {
            busy_ = false;
            rate_ = kBase;
            ceiling_ = kMax;
            idlePing_ = ping;
            return rate_;
        }
        if (!busy_) {
            busy_ = true;
            settling_ = true;
            return rate_;
        }
        if (settling_ || !measured) {
            settling_ = false; // the first second after a change still shows the old rate
            return rate_;
        }
        const double speed = static_cast<double>(gained) / dt;
        const bool slowPing = idlePing_ > 0 && ping > idlePing_ + std::max(100, idlePing_ / 2);
        if (slowPing || speed < 0.6 * rate_) {
            if (rate_ > kBase) {
                ceiling_ = std::max(kBase, rate_ / 3 * 2); // not tried again during this transfer
                change(ceiling_);
            }
        } else if (speed > 0.8 * rate_) {
            change(std::min(ceiling_, rate_ + rate_ / 2));
        }
        return rate_;
    }

private:
    void change(std::int32_t rate) {
        settling_ = rate != rate_;
        rate_ = rate;
    }

    double last_ = 0.0;
    std::int64_t confirmed_ = 0;
    std::int32_t rate_ = kBase;
    std::int32_t ceiling_ = kMax;
    int idlePing_ = 0;
    bool busy_ = false;
    bool settling_ = false;
};

} // namespace pz2
