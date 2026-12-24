#pragma once

#include <cstdint>
#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace pz2 {

// Public GitHub repository for user-initiated manual bug reports (zero automatic uploads / telemetry).
inline constexpr char kGitHubIssuesBaseUrl[] = "https://github.com/TylerBits/Planet-Zoo-2-Co-op/issues/new";

struct CrashStackFrame {
    std::string module;
    std::uint64_t rva = 0;
};

struct CrashReportInput {
    std::uint32_t exceptionCode = 0;
    std::string exceptionName;
    std::string faultModule;
    std::uint64_t faultRva = 0;
    std::uint64_t rip = 0;
    std::uint64_t rsp = 0;
    std::uint64_t rbp = 0;
    std::string modVersion;
    std::string gameMode;
    std::string scenario;
    std::string coopRole;
    int peerCount = 0;
    std::string activeTool;
    std::string lastLuaError;
    std::vector<CrashStackFrame> stack;
    std::vector<std::string> recentDiag;
};

// Installs VEH + C++ SEH (SetUnhandledExceptionFilter, chained), invalid-parameter, terminate, and SIGABRT handlers.
// Safe to call once during startup; writes crash_<timestamp>.log locally without heap allocations during SEH/VEH.
void installCrashHandler();

// Re-installs our top-level SEH filter above any later engine/Steam filter (chaining to it without looping).
void rearmUnhandledExceptionFilter();

// Lock-free-friendly diag ring buffer update (called by diag.cpp on every line).
void recordDiagLineForCrash(std::string_view line);
// One line of mod history (Lua: Bridge.Trace), kept in memory only. A leading "~" folds repeats.
void recordTrace(std::string_view text);
// The history not taken yet, as "trace @<GetTickCount> <text>" lines for diag.log (a bug report is being sent).
std::vector<std::string> takeTraceLines();
// "clock: room=<hash> utc=<ms>": ties this PC's diag.log ticks to the shared clock and room.
std::string sessionClockLine();

// Runtime context setters (fixed-size static buffers, safe to read inside an exception handler).
void setCrashContextLogDir(const std::filesystem::path& dir);
void setCrashContextVersion(std::string_view version);
void setCrashContextMode(std::string_view mode, std::string_view scenario);
void setCrashContextRole(std::string_view role, int peerCount);
void setCrashContextTool(std::string_view tool);
void setCrashContextLuaError(std::string_view error);
// Work the mod has in flight ("build apply: terrain"); a crash report prints it with its age. Empty clears.
void setCrashContextBusy(std::string_view what);
// Room id (lobby number): stored only as a hash, so reports from one room can be lined up without naming it.
void setCrashContextRoom(std::string_view room);
// Session marker (watchdog thread): startSessionMarker notes how the previous run ended and, when memory was nearly
// full, writes the crash report that run could not. touchSessionMarker refreshes it (call every ~30 s) and returns a
// "mem: ..." line. markCleanExit deletes it.
std::string startSessionMarker(const std::filesystem::path& dir);
std::string touchSessionMarker();
void markCleanExit();
bool isLowMemorySample(unsigned long long commitUsedMb, unsigned long long commitLimitMb, unsigned long long ramFreeMb);
// Selftest only: writes a crash_*.log from a synthetic access violation (write at null+0x58).
bool writeSyntheticCrashReport();
// Freeze report: Lua's heartbeat stopped. Writes a crash_<timestamp>.log (trigger LuaStall) with every thread's
// stack, at most kMaxLuaStallReports per session. Returns false when skipped. Call from a non-game thread.
inline constexpr int kMaxLuaStallReports = 2;
bool writeLuaStallReport(double stalledSeconds);
// Snapshot of the context above (version, mode, scenario, role, peers, tool, last Lua error) for in-game reports.
CrashReportInput currentCrashContext();

// Pure helpers (unit-tested in selftest.cpp):
// True for diag lines that record something a player or friend did ("LOG  lua: build sync: local place ...").
bool isActionLine(std::string_view line);
// True for fatal crash codes handled by the Vectored Exception Handler (ignores benign C++/debug/guard exceptions).
bool isFatalVehException(std::uint32_t code, std::uint32_t flags);
// Scrubs local Windows usernames, computer names, and optionally 17-digit Steam64 IDs.
std::string scrubSensitiveText(std::string_view text, std::string_view userName, std::string_view computerName,
                               bool maskSteamIds = false);
// Convenience wrapper using the current Windows USERPROFILE/USERNAME/COMPUTERNAME.
std::string scrubCurrentEnvText(std::string_view text, bool maskSteamIds = false);
std::string urlEncode(std::string_view text);
std::string buildGitHubIssueUrl(std::string_view title, std::string_view body);
std::string formatCrashReport(const CrashReportInput& info);
bool isSafeCrashLogName(std::string_view name);

// Finds the newest crash_*.log in dir; returns true and fills filename + scrubbed 1-line summary when found.
bool findLatestCrashLog(const std::filesystem::path& dir, std::string& outFileName, std::string& outSummary);

// Strictly user-initiated "Report Bug / Crash" helper (never runs automatically):
//   1. Copies a scrubbed diagnostic summary to the Windows clipboard,
//   2. Opens logDir in Windows Explorer highlighting the latest crash/diag log,
//   3. Opens a pre-filled GitHub New Issue URL in the default browser.
void openBugReportHelper(const std::filesystem::path& logDir);

} // namespace pz2
