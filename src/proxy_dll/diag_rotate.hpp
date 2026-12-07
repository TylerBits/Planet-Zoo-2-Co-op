#pragma once

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <ctime>
#include <filesystem>
#include <string>
#include <system_error>
#include <vector>

namespace pz2 {

// Archived copies of earlier diag.log / crash_*.log files kept in the log folder.
constexpr std::size_t kDiagArchives = 10;
constexpr std::size_t kCrashArchives = 10;
constexpr std::uint64_t kMaxDiagFileBytes = 5ULL * 1024ULL * 1024ULL;   // 5 MB per diag.log rollover
constexpr std::uint64_t kMaxLogsDirBytes = 50ULL * 1024ULL * 1024ULL;   // 50 MB total cap across archives

// <prefix>_YYYYMMDD_HHMMSS.log from a local time; n > 0 adds _n for a second file in the same second.
inline std::wstring timestampedLogName(const wchar_t* prefix, const std::tm& t, int n) {
    wchar_t buf[80] = {};
    std::swprintf(buf, 80, L"%ls_%04d%02d%02d_%02d%02d%02d", prefix, t.tm_year + 1900, t.tm_mon + 1, t.tm_mday,
                  t.tm_hour, t.tm_min, t.tm_sec);
    std::wstring name(buf);
    if (n > 0) {
        name += L"_" + std::to_wstring(n);
    }
    return name + L".log";
}

// diag_YYYYMMDD_HHMMSS.log from a local time; n > 0 adds _n for a second run in the same second.
inline std::wstring diagArchiveName(const std::tm& t, int n) {
    return timestampedLogName(L"diag", t, n);
}

inline void prunePrefixedLogs(const std::filesystem::path& dir, const wchar_t* prefix, std::size_t keep) {
    namespace fs = std::filesystem;
    std::error_code ec;
    const std::wstring pfx(prefix);
    std::vector<fs::path> archives;
    for (fs::directory_iterator it(dir, ec), end; !ec && it != end; it.increment(ec)) {
        const std::wstring name = it->path().filename().wstring();
        if (name.size() > pfx.size() + 4 && name.starts_with(pfx) && name.ends_with(L".log")) {
            archives.push_back(it->path());
        }
    }
    std::sort(archives.begin(), archives.end());
    for (std::size_t i = 0; i + keep < archives.size(); ++i) {
        fs::remove(archives[i], ec);
    }
}

// Enforces a total disk cap on archived diag_*.log and crash_*.log files (oldest removed first). Never throws.
inline void pruneLogsDirTotal(const std::filesystem::path& dir, std::uint64_t maxBytes = kMaxLogsDirBytes) {
    namespace fs = std::filesystem;
    std::error_code ec;
    struct Entry {
        fs::path path;
        fs::file_time_type mtime;
        std::uint64_t size;
    };
    std::vector<Entry> files;
    std::uint64_t total = 0;
    for (fs::directory_iterator it(dir, ec), end; !ec && it != end; it.increment(ec)) {
        const std::wstring name = it->path().filename().wstring();
        const bool isArchive = (name.starts_with(L"diag_") || name.starts_with(L"crash_")) && name.ends_with(L".log");
        if (!isArchive) {
            continue;
        }
        const auto sz = it->file_size(ec);
        if (ec) {
            ec.clear();
            continue;
        }
        const auto mt = it->last_write_time(ec);
        if (ec) {
            ec.clear();
            continue;
        }
        files.push_back({it->path(), mt, sz});
        total += sz;
    }
    if (total <= maxBytes) {
        return;
    }
    std::sort(files.begin(), files.end(), [](const Entry& a, const Entry& b) { return a.mtime < b.mtime; });
    for (const Entry& e : files) {
        if (total <= maxBytes) {
            break;
        }
        fs::remove(e.path, ec);
        if (!ec) {
            total = total > e.size ? total - e.size : 0;
        }
        ec.clear();
    }
}

// Before a new diag.log is opened (or on live size rollover): the last run's log becomes diag.prev.log
// (what the tools read) and is also copied to diag_<its last write time>.log; only the newest keep archives
// stay and total archive size stays bounded. Never throws.
inline void rotateDiagLog(const std::filesystem::path& dir, std::size_t keep = kDiagArchives,
                          std::uint64_t maxTotalBytes = kMaxLogsDirBytes) {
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

    prunePrefixedLogs(dir, L"diag_", keep);
    prunePrefixedLogs(dir, L"crash_", kCrashArchives);
    pruneLogsDirTotal(dir, maxTotalBytes);
}

} // namespace pz2
