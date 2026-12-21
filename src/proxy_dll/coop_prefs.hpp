#pragma once

// The player's choices that outlive a session: banned players, explicit builder/viewer role
// overrides, streamer mode, and co-op QOL settings. Kept in <game>\PZ2Coop\coop_prefs.txt, one entry
// per line: "ban <steamid> <name>", "builder <steamid>", "viewer <steamid>", "streamer", "hud_code", "opt <k> <v>".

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
        bool operator==(const Ban&) const = default;
    };
    // shortcut: the whole list goes to Lua in one event, so it stays well under the 64 KB ring; page it if 200 is too few.
    static constexpr std::size_t kMaxBans = 200;

    std::vector<Ban> bans;
    std::vector<std::uint64_t> builders; // the host made them builders by hand
    std::vector<std::uint64_t> viewers;  // the host demoted them to viewer by hand (overrides friends_builder / all_builder)
    bool streamer = false;
    bool hudCode = false; // streamer mode: show the room code on the HUD instead of hiding it

    // QOL & Co-op settings (saved as "opt <key> <value>" lines when non-default).
    int vehicleSpeedPct = 100;             // 50..250 (100 = 1.0x vanilla)
    bool vehicleFreeRoam = true;           // disable 4..25m lookahead auto-brake & keep-out zones
    bool vehicleAutoGates = true;          // auto-open guest/safari/habitat gates when driving up
    int walkSpeedPct = 100;                // 50..250 (100 = 1.0x vanilla)
    int stepHeightCm = 32;                 // 20..100 cm (0.20..1.00 m; 32 = default)
    int jumpGravityPct = 100;              // 25..200 (100 = default; lower = higher, longer jumps)
    std::string camView = "last";          // "last" | "first" | "third"
    std::string camShoulder = "right";     // "right" | "center" | "left"
    bool sprintFov = true;                 // sprint camera pullback & FOV kick
    std::string nameTags = "always";       // "always" | "onfoot" | "off"
    std::string hudPing = "off";           // "off" | "warn" | "always"
    std::string notifications = "all";     // "all" | "important" | "off"
    int visitorCap = 200;                  // 0 | 50 | 100 | 200
    bool mobSync = true;                   // mirror habitat animals & staff movement
    bool guestDrive = false;               // host: Guests (view-only role) may drive vehicles
    bool hostHideTags = false;             // host: hide name tags for every player in the room
    std::string defaultPrivacy = "friends";// "friends" | "public"
    std::string defaultRole = "friends_builder"; // "friends_builder" | "all_builder" | "all_viewer"
    std::string speedControl = "builders"; // "builders" | "everyone" | "host"
    std::string skyControl = "builders";   // time of day, weather, season; same values
    std::string lastSeenCrash;             // newest crash_*.log filename already dismissed by user

    bool operator==(const CoopPrefs&) const = default;

    static int clampSpeedPct(int pct) {
        return std::clamp((pct / 5) * 5, 50, 250);
    }

    static int clampStepHeightCm(int cm) {
        return std::clamp(cm, 20, 100);
    }

    static int sanitizeVisitorCap(int cap) {
        if (cap <= 0) return 0;
        if (cap <= 50) return 50;
        if (cap <= 100) return 100;
        return 200;
    }

    void resetSettings() {
        streamer = false;
        hudCode = false;
        vehicleSpeedPct = 100;
        vehicleFreeRoam = true;
        vehicleAutoGates = true;
        walkSpeedPct = 100;
        stepHeightCm = 32;
        jumpGravityPct = 100;
        camView = "last";
        camShoulder = "right";
        sprintFov = true;
        nameTags = "always";
        hudPing = "off";
        notifications = "all";
        visitorCap = 200;
        mobSync = true;
        hostHideTags = false;
        guestDrive = false;
        defaultPrivacy = "friends";
        defaultRole = "friends_builder";
        speedControl = "builders";
        skyControl = "builders";
    }

    bool setOption(std::string_view key, std::string_view val) {
        auto parseInt = [](std::string_view sv, int& out) -> bool {
            if (sv.empty()) return false;
            const auto [end, ec] = std::from_chars(sv.data(), sv.data() + sv.size(), out);
            return ec == std::errc{} && end == sv.data() + sv.size();
        };
        auto parseBool = [](std::string_view sv, bool& out) -> bool {
            if (sv == "1" || sv == "true" || sv == "on") { out = true; return true; }
            if (sv == "0" || sv == "false" || sv == "off") { out = false; return true; }
            return false;
        };
        if (key == "veh_speed") {
            int n = 0;
            if (!parseInt(val, n)) return false;
            vehicleSpeedPct = clampSpeedPct(n);
            return true;
        }
        if (key == "veh_free_roam") return parseBool(val, vehicleFreeRoam);
        if (key == "veh_auto_gates") return parseBool(val, vehicleAutoGates);
        if (key == "walk_speed") {
            int n = 0;
            if (!parseInt(val, n)) return false;
            walkSpeedPct = clampSpeedPct(n);
            return true;
        }
        if (key == "step_height") {
            int n = 0;
            if (!parseInt(val, n)) return false;
            stepHeightCm = clampStepHeightCm(n);
            return true;
        }
        if (key == "jump_gravity") {
            int n = 0;
            if (!parseInt(val, n)) return false;
            jumpGravityPct = n < 25 ? 25 : (n > 200 ? 200 : n);
            return true;
        }
        if (key == "cam_view") {
            if (val != "last" && val != "first" && val != "third") return false;
            camView = std::string(val);
            return true;
        }
        if (key == "cam_shoulder") {
            if (val != "right" && val != "center" && val != "left") return false;
            camShoulder = std::string(val);
            return true;
        }
        if (key == "sprint_fov") return parseBool(val, sprintFov);
        if (key == "name_tags") {
            if (val != "always" && val != "onfoot" && val != "off") return false;
            nameTags = std::string(val);
            return true;
        }
        if (key == "hud_ping") {
            if (val != "off" && val != "warn" && val != "always") return false;
            hudPing = std::string(val);
            return true;
        }
        if (key == "notifications") {
            if (val != "all" && val != "important" && val != "off") return false;
            notifications = std::string(val);
            return true;
        }
        if (key == "visitor_cap") {
            int n = 0;
            if (!parseInt(val, n)) return false;
            visitorCap = sanitizeVisitorCap(n);
            return true;
        }
        if (key == "mob_sync") return parseBool(val, mobSync);
        if (key == "host_hide_tags") return parseBool(val, hostHideTags);
        if (key == "guest_drive") return parseBool(val, guestDrive);
        if (key == "default_privacy") {
            if (val != "friends" && val != "public") return false;
            defaultPrivacy = std::string(val);
            return true;
        }
        if (key == "default_role") {
            if (val != "friends_builder" && val != "all_builder" && val != "all_viewer") return false;
            defaultRole = std::string(val);
            return true;
        }
        if (key == "speed_control") {
            if (val != "everyone" && val != "builders" && val != "host") return false;
            speedControl = std::string(val);
            return true;
        }
        if (key == "sky_control") {
            if (val != "everyone" && val != "builders" && val != "host") return false;
            skyControl = std::string(val);
            return true;
        }
        if (key == "last_seen_crash") {
            if (val.size() < 11 || val.size() > 40 || !val.starts_with("crash_") || !val.ends_with(".log")) {
                return false;
            }
            for (std::size_t i = 6; i + 4 < val.size(); ++i) {
                const char c = val[i];
                if (!((c >= '0' && c <= '9') || c == '_')) return false;
            }
            lastSeenCrash = std::string(val);
            return true;
        }
        return false;
    }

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
        if (id == 0) {
            return false;
        }
        const bool inBuilders = std::find(builders.begin(), builders.end(), id) != builders.end();
        const bool inViewers = std::find(viewers.begin(), viewers.end(), id) != viewers.end();
        if (builder) {
            if (inBuilders && !inViewers) {
                return false;
            }
            std::erase(viewers, id);
            if (!inBuilders) {
                builders.push_back(id);
            }
            return true;
        }
        if (inViewers && !inBuilders) {
            return false;
        }
        std::erase(builders, id);
        if (!inViewers) {
            viewers.push_back(id);
        }
        return true;
    }

    bool isDemoted(std::uint64_t id) const {
        return std::find(viewers.begin(), viewers.end(), id) != viewers.end();
    }

    // Role on joining: explicit overrides (viewers/builders) take precedence over defaultRole.
    bool joinsAsBuilder(std::uint64_t id, bool steamFriend) const {
        if (isDemoted(id)) {
            return false;
        }
        if (std::find(builders.begin(), builders.end(), id) != builders.end()) {
            return true;
        }
        if (defaultRole == "all_builder") {
            return true;
        }
        if (defaultRole == "all_viewer") {
            return false;
        }
        return steamFriend;
    }

    std::string serialize() const {
        std::string out;
        for (const Ban& b : bans) {
            out += "ban " + std::to_string(b.id) + " " + b.name + "\n";
        }
        for (const std::uint64_t id : builders) {
            out += "builder " + std::to_string(id) + "\n";
        }
        for (const std::uint64_t id : viewers) {
            out += "viewer " + std::to_string(id) + "\n";
        }
        out += streamer ? "streamer\n" : "";
        out += hudCode ? "hud_code\n" : "";
        if (vehicleSpeedPct != 100) out += "opt veh_speed " + std::to_string(vehicleSpeedPct) + "\n";
        if (!vehicleFreeRoam) out += "opt veh_free_roam 0\n";
        if (!vehicleAutoGates) out += "opt veh_auto_gates 0\n";
        if (walkSpeedPct != 100) out += "opt walk_speed " + std::to_string(walkSpeedPct) + "\n";
        if (stepHeightCm != 32) out += "opt step_height " + std::to_string(stepHeightCm) + "\n";
        if (jumpGravityPct != 100) out += "opt jump_gravity " + std::to_string(jumpGravityPct) + "\n";
        if (camView != "last") out += "opt cam_view " + camView + "\n";
        if (camShoulder != "right") out += "opt cam_shoulder " + camShoulder + "\n";
        if (!sprintFov) out += "opt sprint_fov 0\n";
        if (nameTags != "always") out += "opt name_tags " + nameTags + "\n";
        if (hudPing != "off") out += "opt hud_ping " + hudPing + "\n";
        if (notifications != "all") out += "opt notifications " + notifications + "\n";
        if (visitorCap != 200) out += "opt visitor_cap " + std::to_string(visitorCap) + "\n";
        if (!mobSync) out += "opt mob_sync 0\n";
        if (hostHideTags) out += "opt host_hide_tags 1\n";
        if (guestDrive) out += "opt guest_drive 1\n";
        if (defaultPrivacy != "friends") out += "opt default_privacy " + defaultPrivacy + "\n";
        if (defaultRole != "friends_builder") out += "opt default_role " + defaultRole + "\n";
        if (speedControl != "builders") out += "opt speed_control " + speedControl + "\n";
        if (skyControl != "builders") out += "opt sky_control " + skyControl + "\n";
        if (!lastSeenCrash.empty()) out += "opt last_seen_crash " + lastSeenCrash + "\n";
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
            } else if (line.starts_with("opt ")) {
                line.remove_prefix(4);
                const std::size_t sp = line.find(' ');
                if (sp != std::string_view::npos && sp > 0 && sp + 1 < line.size()) {
                    p.setOption(line.substr(0, sp), line.substr(sp + 1));
                }
            } else if (const bool builder = line.starts_with("builder "), viewer = line.starts_with("viewer ");
                       builder || viewer || line.starts_with("ban ")) {
                line.remove_prefix(builder ? 8 : (viewer ? 7 : 4));
                std::uint64_t id = 0;
                const auto [next, ec] = std::from_chars(line.data(), line.data() + line.size(), id);
                const auto used = static_cast<std::size_t>(next - line.data());
                if (builder || viewer) {
                    if (ec == std::errc{} && used == line.size()) {
                        p.setBuilder(id, builder);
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
