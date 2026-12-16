#pragma once

// In-game issue reporter (BugReporter.js): lists recent Planet Zoo 2 Steam screenshots with thumbnails,
// gathers scrubbed logs, and POSTs one multipart report to the PZ2-Coop report Worker
// (tools/report_worker/worker.js), which files a GitHub issue and posts logs/screenshots to a private channel.
// The UI only ever names screenshots by file name; paths are always rebuilt here from Steam's fixed folder.

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace pz2 {

// Deployed Worker host (tools/report_worker/README.md). Reports are refused while it is the placeholder.
inline constexpr wchar_t kReportHost[] = L"pz2coop-reports.tke-dickson.workers.dev";
inline constexpr wchar_t kReportPath[] = L"/report";
inline constexpr std::size_t kReportBudget = 9 * 1024 * 1024 - 64 * 1024; // Worker cap minus multipart overhead
inline constexpr std::size_t kReportLogTail = 768 * 1024;                  // per log file
inline constexpr std::size_t kMaxReportShots = 5;
inline constexpr std::size_t kListedShots = 8;
inline constexpr unsigned kThumbWidth = 64;

struct ReportRequest {
    std::string category;
    std::string title;
    std::string description;
    std::vector<std::string> shots; // screenshot file names, validated
    bool includeCrash = false;
    bool includeLogs = true;
};

struct ReportAttachment {
    std::string field;    // log_N / shot_N
    std::string fileName;
    std::string contentType;
    std::string data;
};

struct ReportResult {
    bool ok = false;
    std::string issueUrl;
    std::string error;
};

// Pure helpers (selftest.cpp).
bool isReportCategory(std::string_view category);
// Steam screenshot names: 14-digit timestamp, '_', counter, ".jpg" (e.g. 20261209123456_1.jpg).
bool isSafeScreenshotName(std::string_view name);
// "20261209123456_1.jpg" -> "2026-12-09 12:34".
std::string screenshotTimeLabel(std::string_view name);
std::string urlDecode(std::string_view text);
// encodeURIComponent-style (space = %20, unlike crash_handler urlEncode): keeps A-Z a-z 0-9 - _ . ~, every other byte becomes %XX (JS decodeURIComponent).
std::string percentEncode(std::string_view text);
// JSON string literal with full escaping (no length cap).
std::string jsonEscapeQuoted(std::string_view text);
// UI payload: encodeURIComponent'd "category|title|description|shot,shot|crash|logs" (flags 0or1).
std::optional<ReportRequest> parseReportRequest(std::string_view packed);
// Drops shot_* attachments, largest first, until the data fits the budget; returns how many were dropped.
int fitReportBudget(std::vector<ReportAttachment>& attachments, std::size_t budget);
// Mod version / game mode / role / peers as written in a crash_*.log header (reports #16-#19 showed "unknown": the
// report is sent from the menu after the restart). Empty string / peers -1 when a line is missing.
struct CrashHeader {
    std::string modVersion;
    std::string gameMode;
    std::string role;
    int peers = -1;
};
CrashHeader parseCrashHeader(std::string_view text);
std::string buildReportMeta(const ReportRequest& req, std::string_view modVersion, std::string_view gameMode,
                            std::string_view role, int peers, int droppedShots);
std::string buildMultipart(std::string_view metaJson, const std::vector<ReportAttachment>& attachments,
                           std::string_view boundary);
// Worker response -> result (status 200 + {"ok":true,"issue_url":...}).
ReportResult parseReportResponse(unsigned status, std::string_view body);

// Disk / network (worker threads only).
// kThumbWidth-wide RGB24 thumbnail of a JPEG/PNG, base64; "" (and 0x0) when the file cannot be decoded.
std::string screenshotThumbnail(const std::filesystem::path& image, unsigned& outW, unsigned& outH);
// {"event":"report_info","logs_kb":N,"crash":"crash_x.log","shots":[{"name","time","kb","w","h","rgb"}]}
std::string buildReportInfoEvent();
ReportResult submitReport(const ReportRequest& req);
// Asks Steam for a screenshot and waits (up to 5 s) for the new file to appear.
void takeSteamScreenshot();
void openReportUrl(const std::string& url);
// {"event":"report_result","ok":true|false,"url":"...","error":"..."}
std::string reportResultEvent(const ReportResult& result);

} // namespace pz2
