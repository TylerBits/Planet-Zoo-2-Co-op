#pragma once

// The host's own choices that outlive a session: banned players, players made builders and
// streamer mode. Kept in <game>\PZ2Coop\coop_prefs.txt, one entry per line: "ban <steamid> <name>", "builder <steamid>",
// "streamer", "hud_code".

#include <algorithm>
#include <charconv>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace pz2 {

struct CoopPrefs {
    struct Ban {
        std::uint64_t id;
        std::string name;
    };
    // shortcut: the whole list goes to Lua in one event, so it stays well under the 64 KB ring; page it if 200 is too few.
    static constexpr std::size_t kMaxBans = 200;

    std::vector<Ban> bans;
    std::vector<std::uint64_t> builders; // the host made them builders by hand
    bool streamer = false;
    bool hudCode = false; // streamer mode: show the room code on the HUD instead of hiding it

    bool isBanned(std::uint64_t id) const {
        return std::any_of(bans.begin(), bans.end(), [id](const Ban& b) { return b.id == id; });
    }

    // False when the list is full.
    bool ban(std::uint64_t id, std::string_view name) {
        if (isBanned(id)) {
            return true;
        }
        if (id == 0 || bans.size() >= kMaxBans) {
            return false;
        }
        std::string clean(name);
        std::replace_if(clean.begin(), clean.end(), [](char c) { return static_cast<unsigned char>(c) < 0x20; }, ' ');
        bans.push_back({id, std::move(clean)});
        return true;
    }

    bool unban(std::uint64_t id) {
        return std::erase_if(bans, [id](const Ban& b) { return b.id == id; }) != 0;
    }

    // False when nothing changed.
    bool setBuilder(std::uint64_t id, bool builder) {
        const bool known = std::find(builders.begin(), builders.end(), id) != builders.end();
        if (id == 0 || known == builder) {
            return false;
        }
        if (builder) {
            builders.push_back(id);
        } else {
            std::erase(builders, id);
        }
        return true;
    }

    // Everybody else joins as a guest (viewer).
    bool joinsAsBuilder(std::uint64_t id, bool steamFriend) const {
        return steamFriend || std::find(builders.begin(), builders.end(), id) != builders.end();
    }

    std::string serialize() const {
        std::string out;
        for (const Ban& b : bans) {
            out += "ban " + std::to_string(b.id) + " " + b.name + "\n";
        }
        for (const std::uint64_t id : builders) {
            out += "builder " + std::to_string(id) + "\n";
        }
        out += streamer ? "streamer\n" : "";
        out += hudCode ? "hud_code\n" : "";
        return out;
    }

    static CoopPrefs parse(std::string_view text) {
        CoopPrefs p;
        while (!text.empty()) {
            const std::size_t end = std::min(text.find('\n'), text.size());
            std::string_view line = text.substr(0, end);
            text.remove_prefix(std::min(end + 1, text.size()));
            if (!line.empty() && line.back() == '\r') {
                line.remove_suffix(1);
            }
            if (line == "streamer") {
                p.streamer = true;
            } else if (line == "hud_code") {
                p.hudCode = true;
            } else if (const bool builder = line.starts_with("builder "); builder || line.starts_with("ban ")) {
                line.remove_prefix(builder ? 8 : 4);
                std::uint64_t id = 0;
                const auto [next, ec] = std::from_chars(line.data(), line.data() + line.size(), id);
                const auto used = static_cast<std::size_t>(next - line.data());
                if (builder) {
                    if (ec == std::errc{} && used == line.size()) {
                        p.setBuilder(id, true);
                    }
                } else if (ec == std::errc{} && (used == line.size() || line[used] == ' ')) {
                    p.ban(id, line.substr(std::min(used + 1, line.size())));
                }
            }
        }
        return p;
    }
};

} // namespace pz2
