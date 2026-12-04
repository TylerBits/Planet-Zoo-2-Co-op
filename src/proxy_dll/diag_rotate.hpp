#pragma once

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <ctime>
#include <filesystem>
#include <string>
#include <system_error>
#include <vector>

namespace pz2 {

// Archived copies of earlier diag.log files kept next to it, so a relaunch after a crash keeps playtest evidence.
constexpr std::size_t kDiagArchives = 10;

// diag_YYYYMMDD_HHMMSS.log from a local time; n > 0 adds _n for a second run in the same second.
inline std::wstring diagArchiveName(const std::tm& t, int n) {
    wchar_t buf[64] = {};
    std::swprintf(buf, 64, L"diag_%04d%02d%02d_%02d%02d%02d", t.tm_year + 1900, t.tm_mon + 1, t.tm_mday, t.tm_hour,
                  t.tm_min, t.tm_sec);
    std::wstring name(buf);
    if (n > 0) {
        name += L"_" + std::to_wstring(n);
    }
    return name + L".log";
}

// Before a new diag.log is opened: the last run's log becomes diag.prev.log (what the tools read) and is also
// copied to diag_<its last write time>.log; only the newest keep archives stay, also when tools/test_live_game.py
// already archived and moved diag.log itself. Never throws.
inline void rotateDiagLog(const std::filesystem::path& dir, std::size_t keep = kDiagArchives) {
    namespace fs = std::filesystem;
    std::error_code ec;
    const fs::path log = dir / L"diag.log";
    const bool hasLog = fs::exists(log, ec);
    const fs::file_time_type written = hasLog ? fs::last_write_time(log, ec) : fs::file_time_type{};
    if (hasLog && !ec) {
        const std::time_t tt =
            std::chrono::system_clock::to_time_t(std::chrono::clock_cast<std::chrono::system_clock>(written));
        std::tm t{};
        if (localtime_s(&t, &tt) == 0) {
            for (int n = 0; n < 10; ++n) { // names sort by time only while n stays one digit
                const fs::path archive = dir / diagArchiveName(t, n);
                if (!fs::exists(archive, ec)) {
                    fs::copy_file(log, archive, ec);
                    break;
                }
            }
        }
    }
    if (hasLog) {
        fs::rename(log, dir / L"diag.prev.log", ec);
    }

    std::vector<fs::path> archives;
    for (fs::directory_iterator it(dir, ec), end; !ec && it != end; it.increment(ec)) {
        const std::wstring name = it->path().filename().wstring();
        if (name.size() > 9 && name.starts_with(L"diag_") && name.ends_with(L".log")) {
            archives.push_back(it->path());
        }
    }
    std::sort(archives.begin(), archives.end());
    for (std::size_t i = 0; i + keep < archives.size(); ++i) {
        fs::remove(archives[i], ec);
    }
}

} // namespace pz2
