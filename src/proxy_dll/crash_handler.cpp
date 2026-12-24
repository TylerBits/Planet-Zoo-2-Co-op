#include "crash_handler.hpp"
#include "diag_rotate.hpp"
#include "diag.hpp"

#ifndef PSAPI_VERSION
#define PSAPI_VERSION 2 // GetProcessMemoryInfo from kernel32, no psapi.lib
#endif
#include <windows.h>
#include <psapi.h>
#include <intrin.h>
#include <shellapi.h>
#include <tlhelp32.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <exception>
#include <filesystem>
#include <fstream>
#include <sstream>

namespace pz2 {

namespace {

constexpr std::size_t kRingCapacity = 120;
constexpr std::size_t kRingLineMax = 256;
constexpr std::size_t kMaxStackFrames = 32;
constexpr std::size_t kActionCapacity = 10;
constexpr std::size_t kActionLineMax = 160;
constexpr std::size_t kTraceCapacity = 200;
constexpr std::size_t kTraceLineMax = 112;
constexpr std::size_t kTraceFoldReach = 4;
constexpr std::string_view kTraceDumpPrefix = "LOG  trace @";
constexpr std::string_view kLuaLinePrefix = "LOG  lua: ";
constexpr std::size_t kMaxIssueUrlLen = 1800;

struct CrashRing {
    std::atomic_flag lock = ATOMIC_FLAG_INIT;
    char lines[kRingCapacity][kRingLineMax]{};
    std::size_t head = 0; // next write slot
    std::size_t count = 0;
};

struct ActionSlot {
    char text[kActionLineMax]{};
    ULONGLONG tick = 0;
    unsigned repeats = 0;
};

// Last player/friend actions, kept apart from g_ring: routine lines push them out of it. Guarded by g_ring.lock.
struct ActionRing {
    ActionSlot slots[kActionCapacity];
    std::size_t head = 0; // next write slot
    std::size_t count = 0;
};

struct TraceSlot {
    char text[kTraceLineMax]{};
    DWORD tick = 0; // GetTickCount, the clock of diag.log
    unsigned repeats = 0;
    bool dumped = false;
};

// Everything the mod created, destroyed, bound, sent and received lately (Lua: Bridge.Trace). Never written while
// playing: only a crash log or a bug report prints it. Slot 0 is the oldest one after `head`.
struct TraceRing {
    std::atomic_flag lock = ATOMIC_FLAG_INIT;
    TraceSlot slots[kTraceCapacity];
    std::size_t head = 0; // next write slot
    std::size_t count = 0;
};

struct CrashContext {
    std::atomic_flag lock = ATOMIC_FLAG_INIT;
    wchar_t logDir[MAX_PATH]{};
    char modVersion[48] = "unknown";
    char gameMode[48] = "unknown";
    char scenario[64] = "";
    char coopRole[24] = "none";
    int peerCount = 0;
    char activeTool[64] = "";
    char lastLuaError[512] = "";
    char busy[96] = "";          // work the mod has in flight (set by Lua, stays until replaced)
    ULONGLONG busyTick = 0;
    char roomHash[17] = "";      // hashed lobby id: same for every player in one room
    char hardware[384] = "";     // cpu / gpu / os, filled once by the watchdog thread (never inside a handler)
    char userName[128] = "";
    char computerName[128] = "";
};

CrashRing g_ring;
ActionRing g_actions;
TraceRing g_trace;
CrashContext g_ctx;
// Thread that last wrote a Lua line: tells a crash inside our own Lua call apart from one on a game worker thread.
std::atomic<DWORD> g_luaThreadId{0};
// Thread that loaded this DLL (the game's main thread: version.dll is a static import of the exe).
std::atomic<DWORD> g_mainThreadId{0};
std::atomic<int> g_hangReports{0};
std::atomic<LPTOP_LEVEL_EXCEPTION_FILTER> g_prevFilter{nullptr};
PVOID g_vehHandle = nullptr;
std::atomic<bool> g_installed{false};
std::atomic<bool> g_crashing{false};

void copyFixed(char* dst, std::size_t dstSize, std::string_view src) {
    if (dstSize == 0) {
        return;
    }
    const std::size_t n = std::min(src.size(), dstSize - 1);
    if (n > 0) {
        std::memcpy(dst, src.data(), n);
    }
    dst[n] = '\0';
}

bool acquireSpin(std::atomic_flag& flag, int maxSpins = 2000) {
    for (int i = 0; i < maxSpins; ++i) {
        if (!flag.test_and_set(std::memory_order_acquire)) {
            return true;
        }
        YieldProcessor();
    }
    return false;
}

void releaseSpin(std::atomic_flag& flag) {
    flag.clear(std::memory_order_release);
}

// Same text apart from numbers (ids, positions, counts).
bool sameActionShape(std::string_view a, std::string_view b) {
    auto skip = [](char c) { return (c >= '0' && c <= '9') || c == '.' || c == '-'; };
    std::size_t i = 0;
    std::size_t j = 0;
    for (;;) {
        while (i < a.size() && skip(a[i])) ++i;
        while (j < b.size() && skip(b[j])) ++j;
        if (i == a.size() || j == b.size()) {
            return i == a.size() && j == b.size();
        }
        if (a[i++] != b[j++]) {
            return false;
        }
    }
}

// Caller holds g_ring.lock. A repeat of the newest action (terrain strokes) updates it instead of filling the list.
void recordActionLocked(std::string_view line) {
    const std::string_view text = line.substr(kLuaLinePrefix.size(), kActionLineMax - 1);
    ActionSlot& newest = g_actions.slots[(g_actions.head + kActionCapacity - 1) % kActionCapacity];
    const bool repeat = g_actions.count > 0 && sameActionShape(newest.text, text);
    ActionSlot& slot = repeat ? newest : g_actions.slots[g_actions.head];
    copyFixed(slot.text, sizeof(slot.text), text);
    slot.tick = GetTickCount64();
    slot.repeats = repeat ? slot.repeats + 1 : 1;
    if (!repeat) {
        g_actions.head = (g_actions.head + 1) % kActionCapacity;
        g_actions.count = std::min(g_actions.count + 1, kActionCapacity);
    }
}

const char* exceptionCodeName(DWORD code) {
    switch (code) {
        case EXCEPTION_ACCESS_VIOLATION: return "EXCEPTION_ACCESS_VIOLATION";
        case EXCEPTION_ARRAY_BOUNDS_EXCEEDED: return "EXCEPTION_ARRAY_BOUNDS_EXCEEDED";
        case EXCEPTION_DATATYPE_MISALIGNMENT: return "EXCEPTION_DATATYPE_MISALIGNMENT";
        case EXCEPTION_FLT_DIVIDE_BY_ZERO: return "EXCEPTION_FLT_DIVIDE_BY_ZERO";
        case EXCEPTION_ILLEGAL_INSTRUCTION: return "EXCEPTION_ILLEGAL_INSTRUCTION";
        case EXCEPTION_IN_PAGE_ERROR: return "EXCEPTION_IN_PAGE_ERROR";
        case EXCEPTION_INT_DIVIDE_BY_ZERO: return "EXCEPTION_INT_DIVIDE_BY_ZERO";
        case EXCEPTION_PRIV_INSTRUCTION: return "EXCEPTION_PRIV_INSTRUCTION";
        case EXCEPTION_STACK_OVERFLOW: return "EXCEPTION_STACK_OVERFLOW";
        case 0xC0000374: return "STATUS_HEAP_CORRUPTION";
        case 0xC0000409: return "STATUS_STACK_BUFFER_OVERRUN";
        case 0xE06D7363: return "CPP_EXCEPTION";
        case 0x40000015: return "STATUS_FATAL_APP_EXIT";
        default: return "EXCEPTION_UNKNOWN";
    }
}

void resolveAddressRaw(const void* addr, char* outMod, std::size_t outModSize, std::uint64_t& outRva) {
    copyFixed(outMod, outModSize, "unknown");
    outRva = reinterpret_cast<std::uint64_t>(addr);
    if (addr == nullptr) {
        return;
    }
    HMODULE mod = nullptr;
    if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            reinterpret_cast<LPCSTR>(addr), &mod) ||
        mod == nullptr) {
        return;
    }
    char path[MAX_PATH] = {};
    const DWORD len = GetModuleFileNameA(mod, path, MAX_PATH);
    if (len > 0 && len < MAX_PATH) {
        const char* base = std::strrchr(path, '\\');
        base = base ? base + 1 : path;
        copyFixed(outMod, outModSize, base);
    }
    outRva = reinterpret_cast<std::uint64_t>(addr) - reinterpret_cast<std::uint64_t>(mod);
}

// Raw SEH-safe ASCII writer (no heap allocations, no CRT locks).
struct RawWriter {
    HANDLE h = INVALID_HANDLE_VALUE;
    void write(const char* data, std::size_t len) const {
        if (h == INVALID_HANDLE_VALUE || data == nullptr || len == 0) {
            return;
        }
        DWORD written = 0;
        WriteFile(h, data, static_cast<DWORD>(len), &written, nullptr);
    }
    void str(const char* s) const {
        if (s != nullptr) {
            write(s, std::strlen(s));
        }
    }
    void line(const char* s) const {
        str(s);
        write("\r\n", 2);
    }
};

// Minimal in-place scrubber safe inside SEH (replaces userName after Users\ or Users/ and exact computerName).
void writeScrubbedRaw(const RawWriter& w, const char* text, const char* user, const char* pc) {
    if (text == nullptr) {
        return;
    }
    const std::size_t userLen = user ? std::strlen(user) : 0;
    const std::size_t pcLen = pc ? std::strlen(pc) : 0;
    const std::size_t len = std::strlen(text);
    std::size_t i = 0;
    while (i < len) {
        if (userLen > 0 && i + userLen <= len && _strnicmp(text + i, user, userLen) == 0) {
            // Only scrub userName when preceded by a path separator (avoid mangling unrelated words).
            const bool pathBefore = (i > 0 && (text[i - 1] == '\\' || text[i - 1] == '/'));
            const bool boundaryAfter =
                (i + userLen == len || text[i + userLen] == '\\' || text[i + userLen] == '/' || text[i + userLen] == ' ');
            if (pathBefore && boundaryAfter) {
                w.str("<USER>");
                i += userLen;
                continue;
            }
        }
        if (pcLen > 2 && i + pcLen <= len && _strnicmp(text + i, pc, pcLen) == 0) {
            const bool beforeOk = (i == 0 || !std::isalnum(static_cast<unsigned char>(text[i - 1])));
            const bool afterOk =
                (i + pcLen == len || !std::isalnum(static_cast<unsigned char>(text[i + pcLen])));
            if (beforeOk && afterOk) {
                w.str("<PC>");
                i += pcLen;
                continue;
            }
        }
        w.write(text + i, 1);
        ++i;
    }
}

// Opens <logDir>\crash_YYYYMMDD_HHMMSS.log without heap allocation (hang reports share the name, so every
// crash-log consumer picks them up).
HANDLE openCrashFileRaw(SYSTEMTIME& st) {
    wchar_t dir[MAX_PATH] = {};
    if (g_ctx.logDir[0] != L'\0') {
        wcsncpy_s(dir, g_ctx.logDir, _TRUNCATE);
    } else {
        const DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", dir, MAX_PATH);
        if (n > 0 && n < MAX_PATH - 32) {
            wcscat_s(dir, L"\\PZ2Coop");
            CreateDirectoryW(dir, nullptr);
            wcscat_s(dir, L"\\logs");
            CreateDirectoryW(dir, nullptr);
        } else {
            return INVALID_HANDLE_VALUE;
        }
    }

    GetLocalTime(&st);
    wchar_t filePath[MAX_PATH] = {};
    std::swprintf(filePath, MAX_PATH, L"%ls\\crash_%04u%02u%02u_%02u%02u%02u.log", dir, st.wYear, st.wMonth, st.wDay,
                  st.wHour, st.wMinute, st.wSecond);

    return CreateFileW(filePath, GENERIC_WRITE, FILE_SHARE_READ, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                       nullptr);
}

void writeContextRaw(const RawWriter& w, char* buf, std::size_t bufSize) {
    std::snprintf(buf, bufSize, "mod_version: %s", g_ctx.modVersion);
    w.line(buf);
    std::snprintf(buf, bufSize, "game_mode: %s%s%s", g_ctx.gameMode, g_ctx.scenario[0] ? " scenario=" : "",
                  g_ctx.scenario);
    w.line(buf);
    std::snprintf(buf, bufSize, "coop_role: %s (peers=%d)", g_ctx.coopRole, g_ctx.peerCount);
    w.line(buf);
}

void writeRecentActionsRaw(const RawWriter& w) {
    w.line("");
    w.line("--- Last Actions (newest last, not proof of cause) ---");
    if (g_actions.count == 0) {
        w.line("  (none logged)");
    }
    const ULONGLONG now = GetTickCount64();
    const std::size_t count = std::min(g_actions.count, kActionCapacity);
    const std::size_t start = (g_actions.head + kActionCapacity - count) % kActionCapacity;
    for (std::size_t i = 0; i < count; ++i) {
        const ActionSlot& slot = g_actions.slots[(start + i) % kActionCapacity];
        const ULONGLONG ageMs = now - slot.tick;
        char buf[64] = {};
        std::snprintf(buf, sizeof(buf), "  -%llu.%llu s  ", ageMs / 1000, ageMs % 1000 / 100);
        w.str(buf);
        writeScrubbedRaw(w, slot.text, g_ctx.userName, g_ctx.computerName);
        if (slot.repeats > 1) {
            std::snprintf(buf, sizeof(buf), " (x%u)", slot.repeats);
            w.str(buf);
        }
        w.line("");
    }
}

// Caller holds g_trace.lock (or is the crash handler, after trying to).
void writeTraceRaw(const RawWriter& w) {
    w.line("");
    w.line("--- Mod History (created, destroyed, bound, sent, received; newest last) ---");
    const DWORD now = GetTickCount();
    const std::size_t count = std::min(g_trace.count, kTraceCapacity);
    const std::size_t start = (g_trace.head + kTraceCapacity - count) % kTraceCapacity;
    for (std::size_t i = 0; i < count; ++i) {
        const TraceSlot& slot = g_trace.slots[(start + i) % kTraceCapacity];
        const DWORD ageMs = now - slot.tick;
        char buf[64] = {};
        std::snprintf(buf, sizeof(buf), "  -%lu.%02lu s  ", ageMs / 1000, ageMs % 1000 / 10);
        w.str(buf);
        writeScrubbedRaw(w, slot.text, g_ctx.userName, g_ctx.computerName);
        if (slot.repeats > 1) {
            std::snprintf(buf, sizeof(buf), " (x%u)", slot.repeats);
            w.str(buf);
        }
        w.line("");
    }
}

void writeRecentDiagRaw(const RawWriter& w) {
    w.line("");
    w.line("--- Recent Diagnostic Lines ---");
    const std::size_t count = std::min(g_ring.count, kRingCapacity);
    const std::size_t start = (g_ring.head + kRingCapacity - count) % kRingCapacity;
    for (std::size_t i = 0; i < count; ++i) {
        const char* line = g_ring.lines[(start + i) % kRingCapacity];
        if (line[0] != '\0') {
            writeScrubbedRaw(w, line, g_ctx.userName, g_ctx.computerName);
            w.line("");
        }
    }
}

USHORT unwindStack(const CONTEXT* start, void** frames, USHORT maxFrames);

// Game build id: offsets in a crash report only mean something for the exe they came from.
void writeBuildAndMemoryRaw(const RawWriter& w, char* buf, std::size_t bufSize) {
    const auto* base = reinterpret_cast<const std::uint8_t*>(GetModuleHandleW(nullptr));
    if (base != nullptr && base[0] == 'M' && base[1] == 'Z') {
        const LONG peOff = *reinterpret_cast<const LONG*>(base + 0x3C);
        const std::uint8_t* pe = base + peOff;
        if (peOff > 0 && peOff < 0x1000 && pe[0] == 'P' && pe[1] == 'E') {
            std::snprintf(buf, bufSize, "game_build: PlanetZoo2.exe stamp=0x%08lX size=0x%lX",
                          static_cast<unsigned long>(*reinterpret_cast<const DWORD*>(pe + 8)),
                          static_cast<unsigned long>(*reinterpret_cast<const DWORD*>(pe + 24 + 56)));
            w.line(buf);
        }
    }
    PROCESS_MEMORY_COUNTERS_EX pmc{};
    pmc.cb = sizeof(pmc);
    unsigned long long procCommitMb = 0;
    if (K32GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&pmc), sizeof(pmc))) {
        procCommitMb = static_cast<unsigned long long>(pmc.PrivateUsage >> 20);
    }
    MEMORYSTATUSEX ms{};
    ms.dwLength = sizeof(ms);
    if (GlobalMemoryStatusEx(&ms)) {
        std::snprintf(buf, bufSize, "memory: game_commit=%llu MB, ram_free=%llu/%llu MB, commit_used=%llu/%llu MB",
                      procCommitMb,
                      static_cast<unsigned long long>(ms.ullAvailPhys >> 20),
                      static_cast<unsigned long long>(ms.ullTotalPhys >> 20),
                      static_cast<unsigned long long>((ms.ullTotalPageFile - ms.ullAvailPageFile) >> 20),
                      static_cast<unsigned long long>(ms.ullTotalPageFile >> 20));
        w.line(buf);
    }
}

// UTC time, room, hardware and the work in flight: lets reports from one room be lined up and tells a crash
// during our own work from one that came out of nowhere.
void writeSessionLinesRaw(const RawWriter& w, char* buf, std::size_t bufSize) {
    SYSTEMTIME ut{};
    GetSystemTime(&ut);
    std::snprintf(buf, bufSize, "utc: %04u-%02u-%02uT%02u:%02u:%02uZ", ut.wYear, ut.wMonth, ut.wDay, ut.wHour,
                  ut.wMinute, ut.wSecond);
    w.line(buf);
    if (g_ctx.roomHash[0] != '\0') {
        std::snprintf(buf, bufSize, "room: %s", g_ctx.roomHash);
        w.line(buf);
    }
    if (g_ctx.hardware[0] != '\0') {
        w.str("hardware: ");
        w.line(g_ctx.hardware);
    }
    if (g_ctx.busy[0] != '\0') {
        const ULONGLONG ageMs = GetTickCount64() - g_ctx.busyTick;
        std::snprintf(buf, bufSize, "in_flight: %s (set %llu.%llu s before the crash)", g_ctx.busy, ageMs / 1000,
                      ageMs % 1000 / 100);
        w.str("");
        writeScrubbedRaw(w, buf, g_ctx.userName, g_ctx.computerName);
        w.line("");
    }
}

// One plain line saying what kind of bad access it was, so a reader need not decode the address.
void writeFaultKindRaw(const RawWriter& w, char* buf, std::size_t bufSize, const EXCEPTION_RECORD* rec) {
    if (rec == nullptr || rec->ExceptionCode != EXCEPTION_ACCESS_VIOLATION || rec->NumberParameters < 2) {
        return;
    }
    const ULONG_PTR op = rec->ExceptionInformation[0];
    const ULONG_PTR addr = rec->ExceptionInformation[1];
    const char* verb = (op == 0) ? "read" : (op == 1) ? "write" : "execute";
    if (addr < 0x10000) {
        std::snprintf(buf, bufSize, "fault_kind: null object (%s at null+0x%llX): code used an object that does not exist",
                      verb, static_cast<unsigned long long>(addr));
    } else {
        std::snprintf(buf, bufSize,
                      "fault_kind: wild pointer (%s at 0x%llX): object was freed or never valid", verb,
                      static_cast<unsigned long long>(addr));
    }
    w.line(buf);
}

// Last mod log lines minus probe/file/ping noise: the work that was in flight when the game died.
void writeLastModLinesRaw(const RawWriter& w) {
    w.line("");
    w.line("--- Last Mod Lines (probe/file/net noise removed, newest last) ---");
    const std::size_t count = std::min(g_ring.count, kRingCapacity);
    std::size_t picked[8];
    std::size_t n = 0;
    for (std::size_t i = 0; i < count && n < 8; ++i) {
        const std::size_t idx = (g_ring.head + kRingCapacity - 1 - i) % kRingCapacity;
        const char* line = g_ring.lines[idx];
        if (std::strncmp(line, "LOG  lua:", 9) != 0 || std::strncmp(line, "LOG  lua: probe ", 16) == 0 ||
            std::strncmp(line, "LOG  lua: alive:", 16) == 0) {
            continue;
        }
        picked[n++] = idx;
    }
    for (std::size_t i = n; i-- > 0;) {
        writeScrubbedRaw(w, g_ring.lines[picked[i]], g_ctx.userName, g_ctx.computerName);
        w.line("");
    }
}

void writeCrashFileRaw(DWORD code, const void* faultAddr, const CONTEXT* cpu, const char* reasonTag,
                       const EXCEPTION_RECORD* rec = nullptr) {
    if (g_crashing.exchange(true, std::memory_order_acq_rel)) {
        return; // prevent recursive crash logging
    }

    SYSTEMTIME st{};
    HANDLE h = openCrashFileRaw(st);
    if (h == INVALID_HANDLE_VALUE) {
        return;
    }
    RawWriter w{h};

    char buf[320] = {};
    w.line("=== PZ2-Coop Crash Report ===");
    std::snprintf(buf, sizeof(buf), "timestamp: %04u-%02u-%02u %02u:%02u:%02u", st.wYear, st.wMonth, st.wDay,
                  st.wHour, st.wMinute, st.wSecond);
    w.line(buf);

    std::snprintf(buf, sizeof(buf), "trigger: %s", reasonTag ? reasonTag : "SEH");
    w.line(buf);

    char faultMod[128] = {};
    std::uint64_t faultRva = 0;
    resolveAddressRaw(faultAddr, faultMod, sizeof(faultMod), faultRva);
    std::snprintf(buf, sizeof(buf), "exception: 0x%08lX (%s) at %s+0x%llX", static_cast<unsigned long>(code),
                  exceptionCodeName(code), faultMod, static_cast<unsigned long long>(faultRva));
    w.line(buf);

    if (rec != nullptr && (code == EXCEPTION_ACCESS_VIOLATION || code == EXCEPTION_IN_PAGE_ERROR) &&
        rec->NumberParameters >= 2) {
        const ULONG_PTR op = rec->ExceptionInformation[0];
        const char* opName = (op == 0) ? "read" : (op == 1) ? "write" : (op == 8) ? "DEP" : "access";
        std::snprintf(buf, sizeof(buf), "access_violation: %s addr=0x%llX flags=0x%lX", opName,
                      static_cast<unsigned long long>(rec->ExceptionInformation[1]),
                      static_cast<unsigned long>(rec->ExceptionFlags));
        w.line(buf);
    } else if (rec != nullptr) {
        std::snprintf(buf, sizeof(buf), "exception_flags: 0x%lX params=%lu",
                      static_cast<unsigned long>(rec->ExceptionFlags),
                      static_cast<unsigned long>(rec->NumberParameters));
        w.line(buf);
    }

    if (cpu != nullptr) {
        std::snprintf(buf, sizeof(buf), "registers: RIP=0x%llX RSP=0x%llX RBP=0x%llX",
                      static_cast<unsigned long long>(cpu->Rip), static_cast<unsigned long long>(cpu->Rsp),
                      static_cast<unsigned long long>(cpu->Rbp));
        w.line(buf);
        std::snprintf(buf, sizeof(buf), "registers2: RAX=0x%llX RBX=0x%llX RCX=0x%llX RDX=0x%llX RSI=0x%llX RDI=0x%llX",
                      static_cast<unsigned long long>(cpu->Rax), static_cast<unsigned long long>(cpu->Rbx),
                      static_cast<unsigned long long>(cpu->Rcx), static_cast<unsigned long long>(cpu->Rdx),
                      static_cast<unsigned long long>(cpu->Rsi), static_cast<unsigned long long>(cpu->Rdi));
        w.line(buf);
        std::snprintf(buf, sizeof(buf),
                      "registers3: R8=0x%llX R9=0x%llX R10=0x%llX R11=0x%llX R12=0x%llX R13=0x%llX R14=0x%llX R15=0x%llX",
                      static_cast<unsigned long long>(cpu->R8), static_cast<unsigned long long>(cpu->R9),
                      static_cast<unsigned long long>(cpu->R10), static_cast<unsigned long long>(cpu->R11),
                      static_cast<unsigned long long>(cpu->R12), static_cast<unsigned long long>(cpu->R13),
                      static_cast<unsigned long long>(cpu->R14), static_cast<unsigned long long>(cpu->R15));
        w.line(buf);
    }

    writeFaultKindRaw(w, buf, sizeof(buf), rec);
    writeSessionLinesRaw(w, buf, sizeof(buf));
    writeBuildAndMemoryRaw(w, buf, sizeof(buf));
    writeContextRaw(w, buf, sizeof(buf));
    {
        const DWORD tid = GetCurrentThreadId();
        const DWORD luaTid = g_luaThreadId.load(std::memory_order_relaxed);
        std::snprintf(buf, sizeof(buf), "thread: tid=%lu lua_tid=%lu (%s)", static_cast<unsigned long>(tid),
                      static_cast<unsigned long>(luaTid), tid == luaTid ? "Lua/main thread" : "other thread");
        w.line(buf);
    }
    if (g_ctx.activeTool[0] != '\0') {
        std::snprintf(buf, sizeof(buf), "active_tool: %s", g_ctx.activeTool);
        w.line(buf);
    }
    if (g_ctx.lastLuaError[0] != '\0') {
        w.str("last_lua_error: ");
        writeScrubbedRaw(w, g_ctx.lastLuaError, g_ctx.userName, g_ctx.computerName);
        w.line("");
    }

    writeRecentActionsRaw(w);

    void* frames[kMaxStackFrames] = {};
    // Unwind from the faulting registers: a trace taken inside this handler starts with our own frames.
    const USHORT nFrames = cpu != nullptr ? unwindStack(cpu, frames, static_cast<USHORT>(kMaxStackFrames))
                                          : RtlCaptureStackBackTrace(0, static_cast<DWORD>(kMaxStackFrames), frames, nullptr);
    w.line("");
    w.line("--- Stack Trace (module+RVA) ---");
    char mainExe[MAX_PATH] = {};
    GetModuleFileNameA(nullptr, mainExe, MAX_PATH);
    const char* mainName = std::strrchr(mainExe, '\\');
    mainName = mainName != nullptr ? mainName + 1 : mainExe;
    char sigFn[160] = "signature: game_functions=";
    char sigRva[160] = "signature_frames: ";
    int sigFrames = 0;
    for (USHORT i = 0; i < nFrames; ++i) {
        char fMod[128] = {};
        std::uint64_t fRva = 0;
        resolveAddressRaw(frames[i], fMod, sizeof(fMod), fRva);
        std::snprintf(buf, sizeof(buf), "  #%02u %s+0x%llX", static_cast<unsigned>(i), fMod,
                      static_cast<unsigned long long>(fRva));
        w.line(buf);
        if (sigFrames < 3 && _stricmp(fMod, mainName) == 0) {
            // Function start, not the instruction: it stays put when a call site moves inside the function.
            DWORD64 imageBase = 0;
            const DWORD64 probe = reinterpret_cast<DWORD64>(frames[i]) - (i == 0 ? 0 : 1); // return address -> the call
            PRUNTIME_FUNCTION fn = RtlLookupFunctionEntry(probe, &imageBase, nullptr);
            const unsigned long long fnStart = fn != nullptr ? fn->BeginAddress : fRva;
            std::size_t used = std::strlen(sigFn);
            std::snprintf(sigFn + used, sizeof(sigFn) - used, "%s%llX", sigFrames ? ">" : "", fnStart);
            used = std::strlen(sigRva);
            std::snprintf(sigRva + used, sizeof(sigRva) - used, "%s%llX", sigFrames ? ">" : "",
                          static_cast<unsigned long long>(fRva));
            ++sigFrames;
        }
    }
    w.line("");
    w.line(sigFrames ? sigFn : "signature: game_functions=none (fault is not inside the game exe)");
    if (sigFrames) {
        w.line(sigRva);
    }

    writeLastModLinesRaw(w);
    writeRecentDiagRaw(w);
    // Last, so nothing above it is lost should this part fail; it is also the longest.
    const bool traceLocked = acquireSpin(g_trace.lock);
    writeTraceRaw(w);
    if (traceLocked) {
        releaseSpin(g_trace.lock);
    }

    FlushFileBuffers(h);
    CloseHandle(h);
}

// Walks a thread's stack from captured registers. Reads are guarded: a stack that moves under us ends the walk.
USHORT unwindStack(const CONTEXT* start, void** frames, USHORT maxFrames) {
    CONTEXT ctx = *start;
    USHORT n = 0;
    __try {
        while (n < maxFrames && ctx.Rip != 0) {
            frames[n++] = reinterpret_cast<void*>(ctx.Rip);
            DWORD64 imageBase = 0;
            PRUNTIME_FUNCTION fn = RtlLookupFunctionEntry(ctx.Rip, &imageBase, nullptr);
            if (fn == nullptr) {
                ctx.Rip = *reinterpret_cast<const DWORD64*>(ctx.Rsp); // leaf function: return address on top
                ctx.Rsp += 8;
            } else {
                PVOID handlerData = nullptr;
                DWORD64 establisher = 0;
                RtlVirtualUnwind(UNW_FLAG_NHANDLER, imageBase, ctx.Rip, fn, &ctx, &handlerData, &establisher, nullptr);
            }
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) {
    }
    return n;
}

// Each thread is suspended only to read its registers; the walk runs after it resumes (a hung thread stays put).
void writeThreadStacksRaw(const RawWriter& w) {
    constexpr USHORT kHangFrames = 24;
    constexpr int kMaxThreads = 160;
    const DWORD self = GetCurrentThreadId();
    const DWORD pid = GetCurrentProcessId();
    const DWORD mainTid = g_mainThreadId.load(std::memory_order_relaxed);
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    if (snap == INVALID_HANDLE_VALUE) {
        w.line("(thread snapshot failed)");
        return;
    }
    THREADENTRY32 te{};
    te.dwSize = sizeof(te);
    char buf[200] = {};
    int nThreads = 0;
    for (BOOL ok = Thread32First(snap, &te); ok && nThreads < kMaxThreads; ok = Thread32Next(snap, &te)) {
        if (te.th32OwnerProcessID != pid || te.th32ThreadID == self) {
            continue;
        }
        HANDLE th = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE,
                               te.th32ThreadID);
        if (th == nullptr) {
            continue;
        }
        alignas(16) CONTEXT ctx{};
        ctx.ContextFlags = CONTEXT_CONTROL | CONTEXT_INTEGER;
        bool haveCtx = false;
        if (SuspendThread(th) != static_cast<DWORD>(-1)) {
            haveCtx = GetThreadContext(th, &ctx) != FALSE;
            ResumeThread(th);
        }
        CloseHandle(th);
        if (!haveCtx) {
            continue;
        }
        ++nThreads;
        void* frames[kHangFrames] = {};
        const USHORT nFrames = unwindStack(&ctx, frames, kHangFrames);
        std::snprintf(buf, sizeof(buf), "thread %lu%s:", static_cast<unsigned long>(te.th32ThreadID),
                      te.th32ThreadID == mainTid ? " (main)" : "");
        w.line(buf);
        for (USHORT i = 0; i < nFrames; ++i) {
            char fMod[128] = {};
            std::uint64_t fRva = 0;
            resolveAddressRaw(frames[i], fMod, sizeof(fMod), fRva);
            std::snprintf(buf, sizeof(buf), "  #%02u %s+0x%llX", static_cast<unsigned>(i), fMod,
                          static_cast<unsigned long long>(fRva));
            w.line(buf);
        }
    }
    CloseHandle(snap);
}

LONG WINAPI unhandledExceptionFilter(EXCEPTION_POINTERS* ep) {
    if (ep != nullptr && ep->ExceptionRecord != nullptr) {
        writeCrashFileRaw(ep->ExceptionRecord->ExceptionCode, ep->ExceptionRecord->ExceptionAddress,
                          ep->ContextRecord, "SetUnhandledExceptionFilter", ep->ExceptionRecord);
    } else {
        writeCrashFileRaw(0, nullptr, nullptr, "SetUnhandledExceptionFilter");
    }
    LPTOP_LEVEL_EXCEPTION_FILTER prev = g_prevFilter.load(std::memory_order_acquire);
    if (prev != nullptr && prev != &unhandledExceptionFilter) {
        return prev(ep);
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

LONG WINAPI vectoredExceptionHandler(EXCEPTION_POINTERS* ep) {
    if (ep != nullptr && ep->ExceptionRecord != nullptr) {
        const EXCEPTION_RECORD* rec = ep->ExceptionRecord;
        if (isFatalVehException(static_cast<std::uint32_t>(rec->ExceptionCode),
                                static_cast<std::uint32_t>(rec->ExceptionFlags))) {
            writeCrashFileRaw(rec->ExceptionCode, rec->ExceptionAddress, ep->ContextRecord, "VectoredExceptionHandler",
                              rec);
        }
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

void invalidParameterHandler(const wchar_t*, const wchar_t*, const wchar_t*, unsigned int, uintptr_t) {
    writeCrashFileRaw(0x40000015, nullptr, nullptr, "InvalidParameterHandler");
}

void terminateHandler() {
    writeCrashFileRaw(0x40000015, nullptr, nullptr, "std::terminate");
    std::abort();
}

void abortSignalHandler(int) {
    writeCrashFileRaw(0x40000015, nullptr, nullptr, "SIGABRT");
}

void initEnvNamesOnce() {
    static std::atomic<bool> done{false};
    if (done.exchange(true, std::memory_order_acq_rel)) {
        return;
    }
    char u[128] = {};
    char pc[128] = {};
    DWORD ul = GetEnvironmentVariableA("USERNAME", u, sizeof(u));
    DWORD pl = GetEnvironmentVariableA("COMPUTERNAME", pc, sizeof(pc));
    if (acquireSpin(g_ctx.lock)) {
        if (ul > 0 && ul < sizeof(u)) {
            copyFixed(g_ctx.userName, sizeof(g_ctx.userName), u);
        }
        if (pl > 0 && pl < sizeof(pc)) {
            copyFixed(g_ctx.computerName, sizeof(g_ctx.computerName), pc);
        }
        releaseSpin(g_ctx.lock);
    }
}

void setClipboardUnicode(std::string_view utf8) {
    if (utf8.empty()) {
        return;
    }
    const int wlen = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    if (wlen <= 0) {
        return;
    }
    if (!OpenClipboard(nullptr)) {
        return;
    }
    EmptyClipboard();
    HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, static_cast<std::size_t>(wlen + 1) * sizeof(wchar_t));
    if (mem != nullptr) {
        auto* dst = static_cast<wchar_t*>(GlobalLock(mem));
        if (dst != nullptr) {
            MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), dst, wlen);
            dst[wlen] = L'\0';
            GlobalUnlock(mem);
            if (SetClipboardData(CF_UNICODETEXT, mem) == nullptr) {
                GlobalFree(mem);
            }
        } else {
            GlobalFree(mem);
        }
    }
    CloseClipboard();
}

std::vector<std::string> readTailLines(const std::filesystem::path& path, std::size_t maxLines) {
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        return {};
    }
    std::vector<std::string> all;
    std::string line;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') {
            line.pop_back();
        }
        if (all.size() >= 4096) {
            all.erase(all.begin(), all.begin() + 2048);
        }
        all.push_back(std::move(line));
    }
    if (all.size() > maxLines) {
        all.erase(all.begin(), all.end() - static_cast<std::ptrdiff_t>(maxLines));
    }
    return all;
}

} // namespace

bool isActionLine(std::string_view line) {
    if (!line.starts_with(kLuaLinePrefix)) {
        return false;
    }
    line.remove_prefix(kLuaLinePrefix.size());
    for (const std::string_view start : {"tool: ", "co-op phase: ", "co-op command ", "[PhysicsSync] re-seat "}) {
        if (line.starts_with(start)) {
            return true;
        }
    }
    if (line.starts_with("undo: ")) {
        return line.find("hook installed") == std::string_view::npos;
    }
    if (line.starts_with("presence: ")) {
        return false; // avatar upkeep ("friend pose lost")
    }
    // "<module>: local|remote|friend ...": every sync module words its actions this way.
    const std::size_t colon = line.find(": ");
    if (colon == std::string_view::npos) {
        return false;
    }
    line.remove_prefix(colon + 2);
    return line.starts_with("local ") || line.starts_with("remote ") || line.starts_with("friend ");
}

bool isFatalVehException(std::uint32_t code, std::uint32_t flags) {
    // Never treat benign C++ throws, debugger notifications, or guard pages as crashes in first-chance VEH.
    switch (code) {
        case 0xE06D7363u: // MSVC C++ exception (sets EXCEPTION_NONCONTINUABLE even when caught)
        case 0x406D1388u: // SetThreadName
        case 0x40010006u: // DBG_PRINTEXCEPTION_C
        case 0x4001000Au: // DBG_PRINTEXCEPTION_WIDE_C
        case 0x80000001u: // STATUS_GUARD_PAGE_VIOLATION
        case 0x80000003u: // EXCEPTION_BREAKPOINT
        case 0x80000004u: // EXCEPTION_SINGLE_STEP
            return false;
        case EXCEPTION_ACCESS_VIOLATION:
        case EXCEPTION_IN_PAGE_ERROR:
        case EXCEPTION_ILLEGAL_INSTRUCTION:
        case EXCEPTION_PRIV_INSTRUCTION:
        case EXCEPTION_STACK_OVERFLOW:
        case EXCEPTION_ARRAY_BOUNDS_EXCEEDED:
        case EXCEPTION_INT_DIVIDE_BY_ZERO:
        case 0xC0000374u: // STATUS_HEAP_CORRUPTION
        case 0xC0000409u: // STATUS_STACK_BUFFER_OVERRUN
        case 0x40000015u: // STATUS_FATAL_APP_EXIT
            return true;
        default:
            break;
    }
    // Non-continuable NTSTATUS error codes (e.g. engine fatal RaiseException).
    return (flags & EXCEPTION_NONCONTINUABLE) != 0 && (code & 0xC0000000u) == 0xC0000000u;
}

void rearmUnhandledExceptionFilter() {
    if (!g_installed.load(std::memory_order_acquire)) {
        return;
    }
    LPTOP_LEVEL_EXCEPTION_FILTER prev = SetUnhandledExceptionFilter(&unhandledExceptionFilter);
    if (prev != nullptr && prev != &unhandledExceptionFilter) {
        g_prevFilter.store(prev, std::memory_order_release);
    }
}

void installCrashHandler() {
    if (g_installed.exchange(true, std::memory_order_acq_rel)) {
        rearmUnhandledExceptionFilter();
        return;
    }
    initEnvNamesOnce();
    g_mainThreadId.store(GetCurrentThreadId(), std::memory_order_relaxed);
    g_vehHandle = AddVectoredExceptionHandler(0, &vectoredExceptionHandler);
    rearmUnhandledExceptionFilter();
    _set_invalid_parameter_handler(&invalidParameterHandler);
    std::set_terminate(&terminateHandler);
    std::signal(SIGABRT, &abortSignalHandler);
}

void recordTrace(std::string_view text) {
    // "~" marks routine work (packets): the same thing again within the last few lines is counted, not listed.
    const bool routine = text.starts_with('~');
    if (routine) {
        text.remove_prefix(1);
    }
    text = text.substr(0, kTraceLineMax - 1);
    if (text.empty() || !acquireSpin(g_trace.lock, 500)) {
        return;
    }
    const auto at = [](std::size_t back) -> TraceSlot& { // 1 = newest
        return g_trace.slots[(g_trace.head + kTraceCapacity - back) % kTraceCapacity];
    };
    unsigned repeats = 1;
    if (routine) {
        for (std::size_t back = 1; back <= std::min(kTraceFoldReach, g_trace.count); ++back) {
            if (at(back).repeats != 0 && sameActionShape(at(back).text, text)) {
                repeats = at(back).repeats + 1;
                for (std::size_t i = back; i > 1; --i) {
                    at(i) = at(i - 1); // the newest line stays last
                }
                g_trace.head = (g_trace.head + kTraceCapacity - 1) % kTraceCapacity;
                --g_trace.count;
                break;
            }
        }
    }
    TraceSlot& slot = g_trace.slots[g_trace.head];
    copyFixed(slot.text, sizeof(slot.text), text);
    slot.tick = GetTickCount();
    slot.repeats = repeats;
    slot.dumped = false;
    g_trace.head = (g_trace.head + 1) % kTraceCapacity;
    g_trace.count = std::min(g_trace.count + 1, kTraceCapacity);
    releaseSpin(g_trace.lock);
}

std::vector<std::string> takeTraceLines() {
    std::vector<std::string> out;
    out.reserve(kTraceCapacity);
    if (!acquireSpin(g_trace.lock)) {
        return out;
    }
    const std::size_t start = (g_trace.head + kTraceCapacity - g_trace.count) % kTraceCapacity;
    for (std::size_t i = 0; i < g_trace.count; ++i) {
        TraceSlot& slot = g_trace.slots[(start + i) % kTraceCapacity];
        if (!slot.dumped) {
            slot.dumped = true;
            out.push_back("trace @" + std::to_string(slot.tick) + " " + slot.text +
                          (slot.repeats > 1 ? " (x" + std::to_string(slot.repeats) + ")" : std::string()));
        }
    }
    releaseSpin(g_trace.lock);
    return out;
}

std::string sessionClockLine() {
    SYSTEMTIME ut{};
    GetSystemTime(&ut);
    char room[sizeof(g_ctx.roomHash)] = "";
    if (acquireSpin(g_ctx.lock)) {
        std::memcpy(room, g_ctx.roomHash, sizeof(room));
        releaseSpin(g_ctx.lock);
    }
    char buf[96] = {};
    std::snprintf(buf, sizeof(buf), "clock: room=%s utc=%04u-%02u-%02uT%02u:%02u:%02u.%03uZ", room[0] ? room : "-", ut.wYear,
                  ut.wMonth, ut.wDay, ut.wHour, ut.wMinute, ut.wSecond, ut.wMilliseconds);
    return buf;
}

void recordDiagLineForCrash(std::string_view line) {
    if (line.starts_with(kTraceDumpPrefix)) {
        return; // the history of a bug report: a crash log prints it itself
    }
    if (line.rfind("LOG  lua:", 0) == 0) {
        g_luaThreadId.store(GetCurrentThreadId(), std::memory_order_relaxed);
        // Probe lines come in floods and push the real evidence out of the 120-line ring: keep one in ten.
        static std::atomic<unsigned> probeCount{0};
        if (line.rfind("LOG  lua: probe ", 0) == 0 && probeCount.fetch_add(1, std::memory_order_relaxed) % 10 != 0) {
            return;
        }
    }
    if (!acquireSpin(g_ring.lock, 500)) {
        return; // never block caller if contending
    }
    copyFixed(g_ring.lines[g_ring.head], kRingLineMax, line);
    g_ring.head = (g_ring.head + 1) % kRingCapacity;
    if (g_ring.count < kRingCapacity) {
        ++g_ring.count;
    }
    if (isActionLine(line)) {
        recordActionLocked(line);
    }
    releaseSpin(g_ring.lock);
}

void setCrashContextLogDir(const std::filesystem::path& dir) {
    initEnvNamesOnce();
    const std::wstring w = dir.wstring();
    if (acquireSpin(g_ctx.lock)) {
        wcsncpy_s(g_ctx.logDir, w.c_str(), _TRUNCATE);
        releaseSpin(g_ctx.lock);
    }
    rearmUnhandledExceptionFilter();
}

void setCrashContextVersion(std::string_view version) {
    if (version.empty()) return;
    if (acquireSpin(g_ctx.lock)) {
        copyFixed(g_ctx.modVersion, sizeof(g_ctx.modVersion), version);
        releaseSpin(g_ctx.lock);
    }
}

void setCrashContextMode(std::string_view mode, std::string_view scenario) {
    if (acquireSpin(g_ctx.lock)) {
        if (!mode.empty()) {
            copyFixed(g_ctx.gameMode, sizeof(g_ctx.gameMode), mode);
        }
        copyFixed(g_ctx.scenario, sizeof(g_ctx.scenario), scenario);
        releaseSpin(g_ctx.lock);
    }
    rearmUnhandledExceptionFilter();
}

void setCrashContextRole(std::string_view role, int peerCount) {
    if (acquireSpin(g_ctx.lock)) {
        if (!role.empty()) {
            copyFixed(g_ctx.coopRole, sizeof(g_ctx.coopRole), role);
        }
        g_ctx.peerCount = peerCount;
        releaseSpin(g_ctx.lock);
    }
}

void setCrashContextTool(std::string_view tool) {
    if (acquireSpin(g_ctx.lock)) {
        copyFixed(g_ctx.activeTool, sizeof(g_ctx.activeTool), tool);
        releaseSpin(g_ctx.lock);
    }
}

void setCrashContextBusy(std::string_view what) {
    if (acquireSpin(g_ctx.lock)) {
        copyFixed(g_ctx.busy, sizeof(g_ctx.busy), what);
        g_ctx.busyTick = GetTickCount64();
        releaseSpin(g_ctx.lock);
    }
}

void setCrashContextRoom(std::string_view room) {
    std::uint64_t h = 1469598103934665603ULL; // FNV-1a: not secret, only a stable id that hides the lobby number
    for (const char c : room) {
        h = (h ^ static_cast<unsigned char>(c)) * 1099511628211ULL;
    }
    if (acquireSpin(g_ctx.lock)) {
        if (room.empty()) {
            g_ctx.roomHash[0] = '\0';
        } else {
            std::snprintf(g_ctx.roomHash, sizeof(g_ctx.roomHash), "%016llx", static_cast<unsigned long long>(h));
        }
        releaseSpin(g_ctx.lock);
    }
}

void setCrashContextLuaError(std::string_view error) {
    if (acquireSpin(g_ctx.lock)) {
        copyFixed(g_ctx.lastLuaError, sizeof(g_ctx.lastLuaError), error);
        releaseSpin(g_ctx.lock);
    }
}

bool writeLuaStallReport(double stalledSeconds) {
    if (g_crashing.load(std::memory_order_acquire) ||
        g_hangReports.fetch_add(1, std::memory_order_acq_rel) >= kMaxLuaStallReports) {
        return false;
    }
    SYSTEMTIME st{};
    HANDLE h = openCrashFileRaw(st);
    if (h == INVALID_HANDLE_VALUE) {
        return false;
    }
    RawWriter w{h};
    char buf[320] = {};
    w.line("=== PZ2-Coop Crash Report ===");
    std::snprintf(buf, sizeof(buf), "timestamp: %04u-%02u-%02u %02u:%02u:%02u", st.wYear, st.wMonth, st.wDay,
                  st.wHour, st.wMinute, st.wSecond);
    w.line(buf);
    std::snprintf(buf, sizeof(buf), "trigger: LuaStall (no Lua heartbeat for %.0f s; the game froze, it did not crash)",
                  stalledSeconds);
    w.line(buf);
    if (acquireSpin(g_ctx.lock)) {
        writeSessionLinesRaw(w, buf, sizeof(buf));
        writeBuildAndMemoryRaw(w, buf, sizeof(buf));
        writeContextRaw(w, buf, sizeof(buf));
        if (g_ctx.activeTool[0] != '\0') {
            std::snprintf(buf, sizeof(buf), "active_tool: %s", g_ctx.activeTool);
            w.line(buf);
        }
        if (g_ctx.lastLuaError[0] != '\0') {
            w.str("last_lua_error: ");
            writeScrubbedRaw(w, g_ctx.lastLuaError, g_ctx.userName, g_ctx.computerName);
            w.line("");
        }
        releaseSpin(g_ctx.lock);
    }
    // Logs first: resolving a frozen thread's stack can block on the loader lock that thread holds.
    if (acquireSpin(g_ring.lock)) {
        writeRecentActionsRaw(w);
        writeRecentDiagRaw(w);
        releaseSpin(g_ring.lock);
    }
    if (acquireSpin(g_trace.lock)) {
        writeTraceRaw(w);
        releaseSpin(g_trace.lock);
    }
    w.line("");
    w.line("--- Thread Stacks (module+RVA) ---");
    writeThreadStacksRaw(w);
    FlushFileBuffers(h);
    CloseHandle(h);
    return true;
}

CrashReportInput currentCrashContext() {
    CrashReportInput out;
    if (acquireSpin(g_ctx.lock)) {
        out.modVersion = g_ctx.modVersion;
        out.gameMode = g_ctx.gameMode;
        out.scenario = g_ctx.scenario;
        out.coopRole = g_ctx.coopRole;
        out.peerCount = g_ctx.peerCount;
        out.activeTool = g_ctx.activeTool;
        out.lastLuaError = g_ctx.lastLuaError;
        releaseSpin(g_ctx.lock);
    }
    return out;
}

std::string scrubSensitiveText(std::string_view text, std::string_view userName, std::string_view computerName,
                               bool maskSteamIds) {
    std::string out;
    out.reserve(text.size());

    auto equalsNoCase = [](std::string_view a, std::string_view b) {
        if (a.size() != b.size()) return false;
        for (std::size_t i = 0; i < a.size(); ++i) {
            if (std::tolower(static_cast<unsigned char>(a[i])) != std::tolower(static_cast<unsigned char>(b[i]))) {
                return false;
            }
        }
        return true;
    };

    std::size_t i = 0;
    while (i < text.size()) {
        // 1. Scrub \Users\<any_username>\ or /Users/<any_username>/ paths (even if userName differs from env).
        if (i + 7 < text.size() &&
            (equalsNoCase(text.substr(i, 7), "\\users\\") || equalsNoCase(text.substr(i, 7), "/users/"))) {
            const char sep = text[i];
            out.append(text.substr(i, 7));
            i += 7;
            while (i < text.size() && text[i] == sep) { // JSON-escaped path: C:\\Users\\name
                out.push_back(text[i++]);
            }
            // The folder name runs to the next path separator: names may hold spaces ("John Smith").
            std::size_t end = i;
            while (end < text.size() && std::strchr("\\/\":*?|\r\n", text[end]) == nullptr) {
                ++end;
            }
            // No separator after it: free text may follow ("C:\Users\John not found"), so the known name goes
            // first when it is there (an already scrubbed <USER> counts as known).
            if (end == text.size() || (text[end] != '\\' && text[end] != '/')) {
                for (const std::string_view name : {userName, std::string_view("<USER>")}) {
                    const std::size_t n = name.size();
                    if (n > 0 && end - i > n && equalsNoCase(text.substr(i, n), name) &&
                        !std::isalnum(static_cast<unsigned char>(text[i + n]))) {
                        end = i + n;
                        break;
                    }
                }
            }
            const std::string_view seg = text.substr(i, end - i);
            if (!seg.empty() && !equalsNoCase(seg, "public") && !equalsNoCase(seg, "default")) {
                out += "<USER>";
            } else {
                out.append(seg);
            }
            i = end;
            continue;
        }
        // 2. Scrub explicit userName when path-delimited.
        if (!userName.empty() && i + userName.size() <= text.size() &&
            equalsNoCase(text.substr(i, userName.size()), userName)) {
            const bool beforeOk = (i > 0 && (text[i - 1] == '\\' || text[i - 1] == '/'));
            const bool afterOk = (i + userName.size() == text.size() || text[i + userName.size()] == '\\' ||
                                  text[i + userName.size()] == '/' || text[i + userName.size()] == ' ');
            if (beforeOk && afterOk) {
                out += "<USER>";
                i += userName.size();
                continue;
            }
        }
        // 3. Scrub computer name on word boundaries.
        if (computerName.size() > 2 && i + computerName.size() <= text.size() &&
            equalsNoCase(text.substr(i, computerName.size()), computerName)) {
            const bool beforeOk = (i == 0 || !std::isalnum(static_cast<unsigned char>(text[i - 1])));
            const bool afterOk = (i + computerName.size() == text.size() ||
                                  !std::isalnum(static_cast<unsigned char>(text[i + computerName.size()])));
            if (beforeOk && afterOk) {
                out += "<PC>";
                i += computerName.size();
                continue;
            }
        }
        // 4. Optional Steam64 ID masking (17 digits starting with 7656119).
        if (maskSteamIds && i + 17 <= text.size() && text.substr(i, 7) == "7656119") {
            bool allDigits = true;
            for (std::size_t k = 0; k < 17; ++k) {
                if (!std::isdigit(static_cast<unsigned char>(text[i + k]))) {
                    allDigits = false;
                    break;
                }
            }
            const bool beforeOk = (i == 0 || !std::isdigit(static_cast<unsigned char>(text[i - 1])));
            const bool afterOk = (i + 17 == text.size() || !std::isdigit(static_cast<unsigned char>(text[i + 17])));
            if (allDigits && beforeOk && afterOk) {
                out += "<STEAM_ID>";
                i += 17;
                continue;
            }
        }
        out.push_back(text[i]);
        ++i;
    }
    return out;
}

std::string scrubCurrentEnvText(std::string_view text, bool maskSteamIds) {
    initEnvNamesOnce();
    return scrubSensitiveText(text, g_ctx.userName, g_ctx.computerName, maskSteamIds);
}

std::string urlEncode(std::string_view text) {
    static constexpr char kHex[] = "0123456789ABCDEF";
    std::string out;
    out.reserve(text.size() + text.size() / 4);
    for (const unsigned char c : text) {
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_' ||
            c == '.' || c == '~') {
            out.push_back(static_cast<char>(c));
        } else if (c == ' ') {
            out.push_back('+');
        } else {
            out.push_back('%');
            out.push_back(kHex[(c >> 4) & 0xF]);
            out.push_back(kHex[c & 0xF]);
        }
    }
    return out;
}

std::string buildGitHubIssueUrl(std::string_view title, std::string_view body) {
    const std::string prefix = std::string(kGitHubIssuesBaseUrl) + "?template=bug_report.md&title=" + urlEncode(title) +
                               "&body=";
    const std::string encodedBody = urlEncode(body);
    if (prefix.size() + encodedBody.size() <= kMaxIssueUrlLen) {
        return prefix + encodedBody;
    }
    const std::size_t budget = kMaxIssueUrlLen > prefix.size() ? kMaxIssueUrlLen - prefix.size() : 0;
    std::size_t cut = std::min(budget, encodedBody.size());
    // Avoid splitting a %XX escape sequence.
    if (cut >= 1 && encodedBody[cut - 1] == '%') {
        cut -= 1;
    } else if (cut >= 2 && encodedBody[cut - 2] == '%') {
        cut -= 2;
    }
    return prefix + encodedBody.substr(0, cut);
}

std::string formatCrashReport(const CrashReportInput& info) {
    std::ostringstream os;
    char hexBuf[128] = {};
    os << "=== PZ2-Coop Crash Report ===\n";
    std::snprintf(hexBuf, sizeof(hexBuf), "0x%08lX (%s) at %s+0x%llX",
                  static_cast<unsigned long>(info.exceptionCode),
                  info.exceptionName.empty() ? exceptionCodeName(info.exceptionCode) : info.exceptionName.c_str(),
                  info.faultModule.empty() ? "unknown" : info.faultModule.c_str(),
                  static_cast<unsigned long long>(info.faultRva));
    os << "exception: " << hexBuf << "\n";
    std::snprintf(hexBuf, sizeof(hexBuf), "RIP=0x%llX RSP=0x%llX RBP=0x%llX",
                  static_cast<unsigned long long>(info.rip), static_cast<unsigned long long>(info.rsp),
                  static_cast<unsigned long long>(info.rbp));
    os << "registers: " << hexBuf << "\n";
    os << "mod_version: " << (info.modVersion.empty() ? "unknown" : info.modVersion) << "\n";
    os << "game_mode: " << (info.gameMode.empty() ? "unknown" : info.gameMode);
    if (!info.scenario.empty()) {
        os << " scenario=" << info.scenario;
    }
    os << "\ncoop_role: " << (info.coopRole.empty() ? "none" : info.coopRole) << " (peers=" << info.peerCount << ")\n";
    if (!info.activeTool.empty()) {
        os << "active_tool: " << info.activeTool << "\n";
    }
    if (!info.lastLuaError.empty()) {
        os << "last_lua_error: " << info.lastLuaError << "\n";
    }
    if (!info.stack.empty()) {
        os << "\n--- Stack Trace (module+RVA) ---\n";
        for (std::size_t i = 0; i < info.stack.size(); ++i) {
            std::snprintf(hexBuf, sizeof(hexBuf), "  #%02zu %s+0x%llX\n", i,
                          info.stack[i].module.empty() ? "unknown" : info.stack[i].module.c_str(),
                          static_cast<unsigned long long>(info.stack[i].rva));
            os << hexBuf;
        }
    }
    if (!info.recentDiag.empty()) {
        os << "\n--- Recent Diagnostic Lines ---\n";
        for (const std::string& line : info.recentDiag) {
            os << line << "\n";
        }
    }
    return os.str();
}

bool isSafeCrashLogName(std::string_view name) {
    if (name.size() < 11 || name.size() > 40 || !name.starts_with("crash_") || !name.ends_with(".log")) {
        return false;
    }
    for (std::size_t i = 6; i + 4 < name.size(); ++i) {
        const char c = name[i];
        if (!((c >= '0' && c <= '9') || c == '_')) {
            return false;
        }
    }
    return true;
}

bool findLatestCrashLog(const std::filesystem::path& dir, std::string& outFileName, std::string& outSummary) {
    namespace fs = std::filesystem;
    std::error_code ec;
    if (dir.empty() || !fs::is_directory(dir, ec)) {
        return false;
    }
    std::vector<fs::path> crashes;
    for (fs::directory_iterator it(dir, ec), end; !ec && it != end; it.increment(ec)) {
        const std::string name = it->path().filename().string();
        if (isSafeCrashLogName(name)) {
            crashes.push_back(it->path());
        }
    }
    if (crashes.empty()) {
        return false;
    }
    std::sort(crashes.begin(), crashes.end());
    const fs::path& newest = crashes.back();
    outFileName = newest.filename().string();
    outSummary = outFileName;
    std::ifstream in(newest);
    std::string line;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') {
            line.pop_back();
        }
        if (line.starts_with("exception: ")) {
            outSummary = scrubCurrentEnvText(line.substr(11), true);
            break;
        }
    }
    return true;
}

void openBugReportHelper(const std::filesystem::path& logDir) {
    namespace fs = std::filesystem;
    std::error_code ec;
    std::string crashName;
    std::string crashSummary;
    const bool hasCrash = findLatestCrashLog(logDir, crashName, crashSummary);
    const fs::path targetLog = hasCrash ? (logDir / crashName) : (logDir / L"diag.log");

    // 1. Build scrubbed summary and copy to clipboard.
    std::ostringstream clip;
    clip << "**PZ2-Coop Diagnostic Summary**\n"
         << "- Mod version: " << g_ctx.modVersion << "\n"
         << "- Mode: " << g_ctx.gameMode;
    if (g_ctx.scenario[0] != '\0') {
        clip << " (" << g_ctx.scenario << ")";
    }
    clip << "\n- Role: " << g_ctx.coopRole << " (peers: " << g_ctx.peerCount << ")\n";
    if (hasCrash) {
        clip << "- Crash: `" << crashName << "` — " << crashSummary << "\n";
    }
    if (g_ctx.lastLuaError[0] != '\0') {
        clip << "- Last Lua error: `" << scrubCurrentEnvText(g_ctx.lastLuaError, true) << "`\n";
    }
    const auto tail = readTailLines(targetLog, 15);
    if (!tail.empty()) {
        clip << "\n```text\n";
        for (const std::string& l : tail) {
            clip << scrubCurrentEnvText(l, true) << "\n";
        }
        clip << "```\n";
    }
    const std::string summary = clip.str();
    setClipboardUnicode(summary);

    // 2. Open Explorer selecting the newest crash/diag log so the player can drag-drop it onto GitHub.
    if (fs::exists(targetLog, ec)) {
        const std::wstring arg = L"/select,\"" + targetLog.wstring() + L"\"";
        ShellExecuteW(nullptr, L"open", L"explorer.exe", arg.c_str(), nullptr, SW_SHOWNORMAL);
    } else if (!logDir.empty()) {
        ShellExecuteW(nullptr, L"open", logDir.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    }

    // 3. Open pre-filled GitHub New Issue page in the user's default browser.
    const std::string title = hasCrash ? (std::string("[Crash] ") + g_ctx.modVersion + " — " + crashSummary.substr(0, 64))
                                       : (std::string("[Bug] ") + g_ctx.modVersion + " (" + g_ctx.gameMode + ")");
    std::ostringstream body;
    body << "### What happened?\n_(Describe what you and your friend were doing)_\n\n"
         << "### Diagnostic Summary (full scrubbed summary copied to clipboard)\n"
         << "- Mod version: `" << g_ctx.modVersion << "`\n"
         << "- Game mode: `" << g_ctx.gameMode << "`\n"
         << "- Co-op role: `" << g_ctx.coopRole << "` (peers: " << g_ctx.peerCount << ")\n";
    if (hasCrash) {
        body << "- Crash file: `" << crashName << "` (`" << crashSummary << "`)\n";
    }
    body << "\n### Attached Log File\n"
         << "_Drag and drop `" << (hasCrash ? crashName : std::string("diag.log"))
         << "` from the Explorer window that just opened._\n";

    const std::string url = buildGitHubIssueUrl(title, body.str());
    const int wlen = MultiByteToWideChar(CP_UTF8, 0, url.data(), static_cast<int>(url.size()), nullptr, 0);
    if (wlen > 0) {
        std::wstring wurl(static_cast<std::size_t>(wlen), L'\0');
        MultiByteToWideChar(CP_UTF8, 0, url.data(), static_cast<int>(url.size()), wurl.data(), wlen);
        ShellExecuteW(nullptr, L"open", wurl.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    }
}

// ---- session marker: a run that vanishes (killed for memory, power loss) writes no crash log -----------------------
// session.marker is rewritten every 30 s and deleted on a clean exit. If the next launch finds one, the last sample
// says whether memory was the likely cause.
namespace {
wchar_t g_markerPath[MAX_PATH] = L"";
std::atomic<bool> g_markerOn{false};
std::atomic<bool> g_cleanExit{false};

struct MemSample {
    unsigned long long gameCommitMb = 0, commitUsedMb = 0, commitLimitMb = 0, ramFreeMb = 0, ramTotalMb = 0;
};

MemSample sampleMemory() {
    MemSample m;
    PROCESS_MEMORY_COUNTERS_EX pmc{};
    pmc.cb = sizeof(pmc);
    if (K32GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&pmc), sizeof(pmc))) {
        m.gameCommitMb = pmc.PrivateUsage >> 20;
    }
    MEMORYSTATUSEX ms{};
    ms.dwLength = sizeof(ms);
    if (GlobalMemoryStatusEx(&ms)) {
        m.commitUsedMb = (ms.ullTotalPageFile - ms.ullAvailPageFile) >> 20;
        m.commitLimitMb = ms.ullTotalPageFile >> 20;
        m.ramFreeMb = ms.ullAvailPhys >> 20;
        m.ramTotalMb = ms.ullTotalPhys >> 20;
    }
    return m;
}

// Pure text helper: value of "key=" in a marker body, or -1.
long long markerNumber(const std::string& text, const char* key) {
    const std::string needle = std::string(key) + "=";
    const std::size_t at = text.find(needle);
    if (at == std::string::npos) return -1;
    return std::atoll(text.c_str() + at + needle.size());
}

// CPU, GPU and Windows build, read once off the watchdog thread (user32 and ntdll calls are not safe in a handler).
void fillHardwareOnce() {
    static std::atomic<bool> done{false};
    if (done.exchange(true)) return;
    char cpu[64] = {};
    int regs[4] = {};
    for (unsigned i = 0; i < 3; ++i) {
        __cpuid(regs, static_cast<int>(0x80000002 + i));
        std::memcpy(cpu + i * 16, regs, 16);
    }
    std::string cpuText(cpu);
    while (!cpuText.empty() && cpuText.front() == ' ') cpuText.erase(cpuText.begin());
    DISPLAY_DEVICEA dd{};
    dd.cb = sizeof(dd);
    std::string gpu = "unknown";
    if (EnumDisplayDevicesA(nullptr, 0, &dd, 0) && dd.DeviceString[0] != '\0') gpu = dd.DeviceString;
    unsigned long build = 0;
    using RtlGetVersionFn = LONG(WINAPI*)(OSVERSIONINFOW*);
    if (HMODULE nt = GetModuleHandleW(L"ntdll.dll")) {
        if (auto fn = reinterpret_cast<RtlGetVersionFn>(GetProcAddress(nt, "RtlGetVersion"))) {
            OSVERSIONINFOW vi{};
            vi.dwOSVersionInfoSize = sizeof(vi);
            if (fn(&vi) == 0) build = vi.dwBuildNumber;
        }
    }
    char text[384] = {};
    std::snprintf(text, sizeof(text), "cpu=%s; gpu=%s; windows_build=%lu", cpuText.c_str(), gpu.c_str(), build);
    if (acquireSpin(g_ctx.lock)) {
        copyFixed(g_ctx.hardware, sizeof(g_ctx.hardware), text);
        releaseSpin(g_ctx.lock);
    }
}
} // namespace

bool isLowMemorySample(unsigned long long commitUsedMb, unsigned long long commitLimitMb, unsigned long long ramFreeMb) {
    return ramFreeMb < 600 || (commitLimitMb > 0 && commitUsedMb * 100 >= commitLimitMb * 92);
}

std::string touchSessionMarker() {
    if (!g_markerOn.load() || g_cleanExit.load()) return {};
    fillHardwareOnce();
    const MemSample m = sampleMemory();
    SYSTEMTIME ut{};
    GetSystemTime(&ut);
    char last[kActionLineMax] = {};
    if (acquireSpin(g_ring.lock, 500)) {
        if (g_actions.count > 0) {
            const std::size_t newest = (g_actions.head + kActionCapacity - 1) % kActionCapacity;
            copyFixed(last, sizeof(last), g_actions.slots[newest].text);
        }
        releaseSpin(g_ring.lock);
    }
    char mode[48] = {}, role[24] = {}, ver[48] = {};
    if (acquireSpin(g_ctx.lock, 500)) {
        copyFixed(mode, sizeof(mode), g_ctx.gameMode);
        copyFixed(role, sizeof(role), g_ctx.coopRole);
        copyFixed(ver, sizeof(ver), g_ctx.modVersion);
        releaseSpin(g_ctx.lock);
    }
    char text[1024] = {};
    std::snprintf(text, sizeof(text),
                  "utc=%04u-%02u-%02uT%02u:%02u:%02uZ\nmod_version=%s\ngame_mode=%s\ncoop_role=%s\n"
                  "game_commit_mb=%llu\ncommit_used_mb=%llu\ncommit_limit_mb=%llu\nram_free_mb=%llu\n"
                  "ram_total_mb=%llu\nlast_action=%s\n",
                  ut.wYear, ut.wMonth, ut.wDay, ut.wHour, ut.wMinute, ut.wSecond, ver, mode, role, m.gameCommitMb,
                  m.commitUsedMb, m.commitLimitMb, m.ramFreeMb, m.ramTotalMb, last);
    const HANDLE h = CreateFileW(g_markerPath, GENERIC_WRITE, FILE_SHARE_READ, nullptr, CREATE_ALWAYS,
                                 FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h != INVALID_HANDLE_VALUE) {
        DWORD written = 0;
        WriteFile(h, text, static_cast<DWORD>(std::strlen(text)), &written, nullptr);
        CloseHandle(h);
    }
    char line[200] = {};
    std::snprintf(line, sizeof(line), "mem: game_commit=%llu MB, commit_used=%llu/%llu MB, ram_free=%llu/%llu MB",
                  m.gameCommitMb, m.commitUsedMb, m.commitLimitMb, m.ramFreeMb, m.ramTotalMb);
    return line;
}

std::string startSessionMarker(const std::filesystem::path& dir) {
    if (dir.empty()) return {};
    std::error_code ec;
    const std::filesystem::path marker = dir / "session.marker";
    if (g_markerOn.load() && marker.wstring() == g_markerPath) return {}; // already running for this folder
    std::string note;
    if (std::filesystem::exists(marker, ec)) {
        std::ifstream in(marker, std::ios::binary);
        std::string text((std::istreambuf_iterator<char>(in)), {});
        const long long used = markerNumber(text, "commit_used_mb"), limit = markerNumber(text, "commit_limit_mb"),
                        freeMb = markerNumber(text, "ram_free_mb"), game = markerNumber(text, "game_commit_mb");
        const bool low = used >= 0 && isLowMemorySample(static_cast<unsigned long long>(used),
                                                         static_cast<unsigned long long>(std::max(limit, 0LL)),
                                                         static_cast<unsigned long long>(std::max(freeMb, 0LL)));
        note = "session: previous run ended without a clean exit (killed, power loss or out of memory); last sample: "
               "game_commit=" + std::to_string(game) + " MB, commit_used=" + std::to_string(used) + "/" +
               std::to_string(limit) + " MB, ram_free=" + std::to_string(freeMb) + " MB" +
               (low ? " (memory was nearly full)" : "");
        if (low) {
            // The process was gone before any handler ran: write the report the handler could not.
            SYSTEMTIME st{};
            GetLocalTime(&st);
            char name[48] = {};
            std::snprintf(name, sizeof(name), "crash_%04u%02u%02u_%02u%02u%02u.log", st.wYear, st.wMonth, st.wDay,
                          st.wHour, st.wMinute, st.wSecond);
            std::ofstream out(dir / name, std::ios::binary);
            out << "=== PZ2-Coop Crash Report ===\r\n"
                << "timestamp: " << st.wYear << '-' << st.wMonth << '-' << st.wDay << ' ' << st.wHour << ':'
                << st.wMinute << ':' << st.wSecond << "\r\n"
                << "trigger: UnexplainedExit (memory nearly full at the last sample)\r\n"
                << "exception: none, the process vanished before any handler ran (Windows low-memory kill, "
                   "power loss or Task Manager)\r\n";
            std::istringstream lines(text);
            for (std::string line; std::getline(lines, line);) {
                if (line.rfind("mod_version=", 0) == 0) out << "mod_version: " << line.substr(12) << "\r\n";
                else if (line.rfind("game_mode=", 0) == 0) out << "game_mode: " << line.substr(10) << "\r\n";
                else if (line.rfind("coop_role=", 0) == 0) out << "coop_role: " << line.substr(10) << "\r\n";
                else if (line.rfind("utc=", 0) == 0) out << "utc: " << line.substr(4) << "\r\n";
                else if (line.rfind("last_action=", 0) == 0) out << "\r\n--- Last Actions (newest last, not proof of cause) ---\r\n  " << line.substr(12) << "\r\n";
                else out << "last_sample_" << line << "\r\n";
            }
        }
    }
    wcsncpy_s(g_markerPath, marker.wstring().c_str(), _TRUNCATE);
    g_cleanExit.store(false);
    g_markerOn.store(true);
    touchSessionMarker();
    return note;
}

void markCleanExit() {
    if (g_cleanExit.exchange(true)) return;
    if (g_markerOn.load()) DeleteFileW(g_markerPath);
}

bool writeSyntheticCrashReport() {
    EXCEPTION_RECORD rec{};
    rec.ExceptionCode = EXCEPTION_ACCESS_VIOLATION;
    rec.NumberParameters = 2;
    rec.ExceptionInformation[0] = 1; // write
    rec.ExceptionInformation[1] = 0x58;
    CONTEXT cpu{};
    RtlCaptureContext(&cpu);
    g_crashing.store(false);
    writeCrashFileRaw(rec.ExceptionCode, reinterpret_cast<const void*>(cpu.Rip), &cpu, "Synthetic", &rec);
    const bool wrote = g_crashing.exchange(false);
    return wrote;
}

} // namespace pz2
