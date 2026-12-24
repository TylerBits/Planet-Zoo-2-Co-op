#include "ipc_bridge.hpp"

#include "bug_report.hpp"
#include "crash_handler.hpp"
#include "diag.hpp"
#include "file_bridge.hpp"
#include "mem_bridge.hpp"
#include "spsc_queue.hpp"
#include "steam_p2p.hpp"
#include "update_check.hpp"

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <bcrypt.h>
#include <wincrypt.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstring>
#include <fstream>
#include <mutex>
#include <thread>
#include <vector>

namespace pz2 {

std::string websocketAcceptKey(std::string_view clientKey) {
    std::string input(clientKey);
    input += "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
    UCHAR digest[20] = {};
    if (!BCRYPT_SUCCESS(BCryptHash(BCRYPT_SHA1_ALG_HANDLE, nullptr, 0, reinterpret_cast<PUCHAR>(input.data()),
                                   static_cast<ULONG>(input.size()), digest, sizeof(digest)))) {
        return {};
    }
    char out[64] = {};
    DWORD outLen = sizeof(out);
    if (!CryptBinaryToStringA(digest, sizeof(digest), CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF, out, &outLen)) {
        return {};
    }
    return std::string(out, outLen);
}

namespace {

using Clock = std::chrono::steady_clock;

constexpr std::size_t kMaxIpcMessage = 1 + kMaxPayloadSize; // [type][payload]
// Issue Reporter clipboard (UI-05): the reporter's boxes hold at most 2000 characters.
constexpr std::size_t kMaxClipChars = 4096;
constexpr std::size_t kMaxClipBytes = 4 * kMaxClipChars;
#ifdef PZ2COOP_ENABLE_LEGACY_IPC
constexpr std::size_t kMaxHandshake = 8192;
constexpr DWORD kPipeBuffer = 1 << 20;

std::string toLower(std::string_view s) {
    std::string out(s);
    std::transform(out.begin(), out.end(), out.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return out;
}

bool sendAll(SOCKET s, const char* data, std::size_t size) {
    int stalls = 0;
    while (size > 0) {
        const int chunk = static_cast<int>(std::min<std::size_t>(size, 1 << 20));
        const int sent = send(s, data, chunk, 0);
        if (sent > 0) {
            data += sent;
            size -= static_cast<std::size_t>(sent);
            stalls = 0;
            continue;
        }
        if (WSAGetLastError() != WSAEWOULDBLOCK || ++stalls > 20) {
            return false; // UI stopped reading for ~2 s: treat as dead
        }
        fd_set writable;
        FD_ZERO(&writable);
        FD_SET(s, &writable);
        timeval timeout{0, 100000};
        select(0, nullptr, &writable, nullptr, &timeout);
    }
    return true;
}
#endif

class IpcServer {
public:
    [[noreturn]] void run() {
        using namespace std::chrono_literals;
#ifdef PZ2COOP_ENABLE_LEGACY_IPC
        WSADATA wsa{};
        const bool winsock = WSAStartup(MAKEWORD(2, 2), &wsa) == 0;
        if (!winsock) {
            debugLog("WSAStartup failed; WebSocket bridge disabled");
        }
        auto nextListen = Clock::now();
        auto nextPipe = Clock::now();
#endif
        auto nextFiles = Clock::now();
        const auto deliverFn = [this](bool isText, std::string_view data, std::uint16_t to) { deliver(isText, data, to); };
        for (;;) {
            const auto now = Clock::now();
#ifdef PZ2COOP_ENABLE_LEGACY_IPC
            if (winsock && listen_ == INVALID_SOCKET && now >= nextListen) {
                openListener();
                nextListen = now + 2s;
            }
            if (pipe_ == INVALID_HANDLE_VALUE && now >= nextPipe) {
                openPipe();
                nextPipe = now + 2s;
            }
#endif
            if (!files_.isOpen() && now >= nextFiles) {
                if (!files_.open(gameDir() / kFileBridgeDirName)) {
                    debugLog("cannot open the PZ2Coop file bridge folder, retrying");
                }
                nextFiles = now + 2s;
            }
#ifdef PZ2COOP_ENABLE_LEGACY_IPC
            pollSockets(); // blocks up to 2 ms
            pollPipe();
#else
            std::this_thread::sleep_for(2ms);
#endif
            mem_.poll(files_, deliverFn, now);
            files_.poll(deliverFn, now);
            pollAutotest(now);
            pollExploreHotkey();
            pumpMessages();
            forwardIncoming();
            pollUpdateCheck();
            pollReportEvents();
            outgoing_.flush();
        }
    }

private:
    // ---- shared ---------------------------------------------------------------------------
    void deliver(bool isText, std::string_view data, std::uint16_t to = kToAll) {
        if (data.empty() || data.size() > kMaxIpcMessage) {
            return;
        }
        NetMessage msg;
        if (isText) {
            const std::string cmd = jsonGetString(data, "cmd");
            if (cmd == "apply_begin") {
                g_IsApplyingRemoteAction.store(true, std::memory_order_release);
                return;
            }
            if (cmd == "apply_end") {
                g_RemoteApplyEndTick.store(GetTickCount64(), std::memory_order_release);
                g_IsApplyingRemoteAction.store(false, std::memory_order_release);
                return;
            }
            if (cmd == "clipboard") {
                copyToClipboard(data);
                return;
            }
            // Issue Reporter Ctrl+C/X/V (UI-05): the game's web view has no clipboard. Text travels
            // percent-encoded both ways so no quote or backslash crosses the Lua JSON hops.
            if (cmd == "report_clip_set") {
                const std::string text = urlDecode(jsonGetString(data, "text"));
                if (!text.empty() && text.size() <= kMaxClipBytes) {
                    setClipboardText(text);
                }
                return;
            }
            if (cmd == "report_clip_get") {
                queueReportEvent(R"({"event":"report_clip","text":")" + percentEncode(getClipboardText()) + "\"}");
                return;
            }
            if (cmd == "update_check") {
                startUpdateCheck();
                return;
            }
            if (cmd == "open_update") {
                openUpdatePage();
                return;
            }
            if (cmd == "report_bug") {
                flushDiagLog();
                openBugReportHelper(diagLogDir());
                return;
            }
            if (cmd == "report_info") {
                runReportJob([] { return buildReportInfoEvent(); });
                return;
            }
            if (cmd == "report_submit") {
                const auto req = parseReportRequest(jsonGetString(data, "data"));
                if (!req) {
                    queueReportEvent(reportResultEvent({false, "", "invalid report"}));
                    return;
                }
                for (const std::string& line : takeTraceLines()) {
                    diagLog(line);
                }
                diagLog(sessionClockLine());
                runReportJob([this, r = *req] {
                    const ReportResult result = submitReport(r);
                    {
                        const std::lock_guard<std::mutex> lock(reportMu_);
                        issueUrl_ = result.issueUrl;
                    }
                    return reportResultEvent(result);
                });
                return;
            }
            if (cmd == "report_screenshot") {
                runReportJob([] {
                    takeSteamScreenshot();
                    return buildReportInfoEvent();
                });
                return;
            }
            // Only the issue URL the report server returned (already checked to be a GitHub link), never UI text.
            if (cmd == "report_open" || cmd == "report_copy") {
                std::string url;
                {
                    const std::lock_guard<std::mutex> lock(reportMu_);
                    url = issueUrl_;
                }
                if (url.empty()) {
                    return;
                }
                if (cmd == "report_copy") {
                    setClipboardText(url);
                } else {
                    openReportUrl(url);
                }
                return;
            }
            if (cmd == "lua_error") {
                const std::string err = jsonGetString(data, "msg");
                if (!err.empty()) {
                    setCrashContextLuaError(err);
                    diagLog("lua ERROR: " + err);
                    flushDiagLog();
                }
                return;
            }
            if (cmd == "crash_busy") {
                setCrashContextBusy(jsonGetString(data, "what")); // empty clears
                return;
            }
            if (cmd == "crash_ctx") {
                const std::string ver = jsonGetString(data, "ver");
                const std::string mode = jsonGetString(data, "mode");
                const std::string scen = jsonGetString(data, "scenario");
                const std::string tool = jsonGetString(data, "tool");
                if (!ver.empty()) setCrashContextVersion(ver);
                if (!mode.empty() || !scen.empty()) setCrashContextMode(mode, scen);
                if (!tool.empty()) setCrashContextTool(tool);
                return;
            }
            if (cmd.empty()) {
                return;
            }
            msg.kind = MsgKind::Json;
        } else {
            const auto type = static_cast<PacketType>(static_cast<std::uint8_t>(data[0]));
            // Echo suppression: actions emitted while Lua replays a remote action are not re-sent.
            if (isEchoGuarded(type) && g_IsApplyingRemoteAction.load(std::memory_order_acquire)) {
                return;
            }
            msg.kind = MsgKind::Packet;
            msg.to = to;
        }
        msg.data.assign(data.begin(), data.end());
        outgoing_.push(std::move(msg));
    }

    void forwardIncoming() {
        while (auto msg = g_IncomingQueue.pop()) {
            const bool isText = msg->kind == MsgKind::Json;
            const std::string_view data(reinterpret_cast<const char*>(msg->data.data()), msg->data.size());
            if (isText) {
                noteEvent(data);
            }
#ifdef PZ2COOP_ENABLE_LEGACY_IPC
            if (wsOpen_) {
                sendWsFrame(isText ? 0x1 : 0x2, data);
            }
            if (pipeConnected_) {
                writePipe(data);
            }
#endif
            files_.forward(*msg);
        }
    }

    // Main menu asks once per Lua start; the manifest is fetched once per game run on a worker thread.
    void startUpdateCheck() {
        updateWanted_ = true;
        if (!updateStarted_) {
            updateStarted_ = true;
            std::thread([this] {
                updateLatest_ = fetchLatestVersion();
                updateDone_.store(true, std::memory_order_release);
            }).detach();
        }
    }

    // {"event":"update","latest":"<version or empty>"} to Lua once the fetch has finished.
    void pollUpdateCheck() {
        if (!updateWanted_ || !updateDone_.load(std::memory_order_acquire)) {
            return;
        }
        updateWanted_ = false;
        diagLog("update check: latest " + (updateLatest_.empty() ? std::string("unknown") : updateLatest_));
        const std::string json = R"({"event":"update","latest":")" + updateLatest_ + "\"}";
        NetMessage msg;
        msg.kind = MsgKind::Json;
        msg.data.assign(json.begin(), json.end());
        files_.forward(msg);
    }

    // Issue reporter: screenshot thumbnails and the HTTPS upload run off this thread; their event lines are
    // forwarded to Lua from pollReportEvents.
    template <typename Fn>
    void runReportJob(Fn fn) {
        std::thread([this, fn = std::move(fn)] { queueReportEvent(fn()); }).detach();
    }

    void queueReportEvent(std::string json) {
        const std::lock_guard<std::mutex> lock(reportMu_);
        reportEvents_.push_back(std::move(json));
    }

    void pollReportEvents() {
        std::vector<std::string> events;
        {
            const std::lock_guard<std::mutex> lock(reportMu_);
            events.swap(reportEvents_);
        }
        for (const std::string& json : events) {
            NetMessage msg;
            msg.kind = MsgKind::Json;
            msg.data.assign(json.begin(), json.end());
            files_.forward(msg);
        }
    }

    // Copy button of the co-op screen: Lua sends {"cmd":"clipboard","text":"PZ-xxxxxx"}.
    // Only room-code characters are accepted.
    void copyToClipboard(std::string_view json) {
        std::string text;
        for (const char c : jsonGetString(json, "text")) {
            if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-') {
                text.push_back(c);
            }
        }
        if (!text.empty() && text.size() <= 16) {
            setClipboardText(text);
        }
    }

    // Shows session state outside the game: room code on the clipboard, status.txt.
    void noteEvent(std::string_view json) {
        const std::string event = jsonGetString(json, "event");
        if (event == "room_code") {
            roomCode_ = "PZ-" + jsonGetString(json, "code");
            setClipboardText(roomCode_);
        } else if (event == "left") {
            roomCode_.clear();
        }
        files_.writeStatus("room_code: " + roomCode_ + "\nlast_event: " + std::string(json) + "\n");
    }

    // SetClipboardData needs an owner window, and the owner must answer clipboard messages,
    // hence a message-only window pumped from this loop.
    bool openClipboard() {
        if (clipWindow_ == nullptr) {
            clipWindow_ = CreateWindowExW(0, L"STATIC", nullptr, 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, nullptr, nullptr);
        }
        return clipWindow_ != nullptr && OpenClipboard(clipWindow_);
    }

    // UTF-8 text (room code, issue URL, reporter selection).
    void setClipboardText(std::string_view text) {
        const int wlen = MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
        if (wlen <= 0 || !openClipboard()) {
            return;
        }
        EmptyClipboard();
        if (const HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, (static_cast<std::size_t>(wlen) + 1) * sizeof(wchar_t))) {
            if (auto* w = static_cast<wchar_t*>(GlobalLock(mem))) {
                MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), w, wlen);
                w[wlen] = 0;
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

    // Windows clipboard text as UTF-8, at most kMaxClipChars UTF-16 units ("" when it holds no text).
    std::string getClipboardText() {
        std::string out;
        if (!IsClipboardFormatAvailable(CF_UNICODETEXT) || !openClipboard()) {
            return out;
        }
        if (const HANDLE mem = GetClipboardData(CF_UNICODETEXT)) {
            if (const auto* w = static_cast<const wchar_t*>(GlobalLock(mem))) {
                const std::size_t units = std::min<std::size_t>(GlobalSize(mem) / sizeof(wchar_t), kMaxClipChars);
                const int wlen = static_cast<int>(wcsnlen(w, units));
                const int n = WideCharToMultiByte(CP_UTF8, 0, w, wlen, nullptr, 0, nullptr, nullptr);
                if (n > 0) {
                    out.resize(static_cast<std::size_t>(n));
                    WideCharToMultiByte(CP_UTF8, 0, w, wlen, out.data(), n, nullptr, nullptr);
                }
                GlobalUnlock(mem);
            }
        }
        CloseClipboard();
        return out;
    }

    void pumpMessages() {
        if (clipWindow_ == nullptr) {
            return;
        }
        MSG m{};
        while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) {
            DispatchMessageW(&m);
        }
    }

    // Explore hotkey: the physical key left of 1 (` / ~ on US layouts, scan code 0x29). Vanilla binds no action
    // to it (extracted/keybinds_report.txt) and Lua cannot read raw keys, so this thread only reports the press;
    // Lua decides on its own frame whether entering Explore is allowed (pz2coop.presence.lua).
    void pollExploreHotkey() {
        const HWND fg = GetForegroundWindow();
        DWORD pid = 0;
        const DWORD fgThread = fg != nullptr ? GetWindowThreadProcessId(fg, &pid) : 0;
        bool down = false;
        if (pid == GetCurrentProcessId()) {
            const UINT vk = MapVirtualKeyExW(0x29, MAPVK_VSC_TO_VK, GetKeyboardLayout(fgThread));
            down = vk != 0 && (GetAsyncKeyState(static_cast<int>(vk)) & 0x8000) != 0;
        }
        if (down && !exploreKeyDown_ && files_.alive()) {
            NetMessage msg;
            msg.kind = MsgKind::Json;
            const std::string_view line = R"({"event":"hotkey_explore"})";
            msg.data.assign(line.begin(), line.end());
            files_.forward(msg);
        }
        exploreKeyDown_ = down;
    }

    // Dev-only autonomous live-game test trigger (tools/test_live_game.py): if <game>\PZ2Coop\autotest.txt
    // exists once Lua is alive, read its plan name, delete the file immediately, and deliver an autotest event.
    void pollAutotest(Clock::time_point now) {
        if (!files_.alive() || now < nextAutotest_) {
            return;
        }
        nextAutotest_ = now + std::chrono::seconds(1);
        const auto trigger = gameDir() / kFileBridgeDirName / L"autotest.txt";
        std::error_code ec;
        if (!std::filesystem::is_regular_file(trigger, ec)) {
            return;
        }
        std::string raw;
        {
            std::ifstream in(trigger, std::ios::binary);
            if (in) {
                raw.resize(256);
                in.read(raw.data(), static_cast<std::streamsize>(raw.size()));
                raw.resize(static_cast<std::size_t>(in.gcount()));
            }
        }
        std::filesystem::remove(trigger, ec);
        std::string plan;
        for (const char c : raw) {
            if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' ||
                c == ',' || c == '.') {
                plan.push_back(c);
                if (plan.size() >= 128) {
                    break;
                }
            }
        }
        if (plan.empty()) {
            plan = "full";
        }
        // Optional dev-only Lua probe payload (<game>\PZ2Coop\autotest_eval.lua, max 16 KB, deleted immediately).
        std::string evalHex;
        const auto evalPath = gameDir() / kFileBridgeDirName / L"autotest_eval.lua";
        if (std::filesystem::is_regular_file(evalPath, ec)) {
            std::string code;
            {
                std::ifstream ein(evalPath, std::ios::binary);
                if (ein) {
                    code.resize(16384);
                    ein.read(code.data(), static_cast<std::streamsize>(code.size()));
                    code.resize(static_cast<std::size_t>(ein.gcount()));
                }
            }
            std::filesystem::remove(evalPath, ec);
            static constexpr char kHex[] = "0123456789abcdef";
            evalHex.reserve(code.size() * 2);
            for (const unsigned char b : code) {
                evalHex.push_back(kHex[b >> 4]);
                evalHex.push_back(kHex[b & 0x0F]);
            }
        }
        diagLog("autotest: triggering plan '" + plan + "'" +
                (evalHex.empty() ? "" : (" (eval " + std::to_string(evalHex.size() / 2) + "B)")));
        NetMessage msg;
        msg.kind = MsgKind::Json;
        std::string line = std::string(R"({"event":"autotest","plan":")") + plan + "\"";
        if (!evalHex.empty()) {
            line += R"(,"code_hex":")" + evalHex + "\"";
        }
        line += "}";
        msg.data.assign(line.begin(), line.end());
        files_.forward(msg);
    }

#ifdef PZ2COOP_ENABLE_LEGACY_IPC
    // A UI that disconnects mid-replay must not leave the echo guard stuck on.
    static void resetGuard() { g_IsApplyingRemoteAction.store(false, std::memory_order_release); }

    // ---- WebSocket server ---------------------------------------------------------------
    void openListener() {
        const SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (s == INVALID_SOCKET) {
            return;
        }
        const BOOL exclusive = TRUE;
        setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&exclusive), sizeof(exclusive));
        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_port = htons(kIpcPort);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        u_long nonBlocking = 1;
        if (bind(s, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) != 0 || listen(s, 4) != 0 ||
            ioctlsocket(s, FIONBIO, &nonBlocking) != 0) {
            debugLog("cannot listen on 127.0.0.1:27099 (port in use?), retrying");
            closesocket(s);
            return;
        }
        listen_ = s;
        debugLog("WebSocket bridge listening on ws://127.0.0.1:27099");
    }

    void pollSockets() {
        if (listen_ == INVALID_SOCKET && ws_ == INVALID_SOCKET) {
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
            return;
        }
        fd_set readable;
        FD_ZERO(&readable);
        if (listen_ != INVALID_SOCKET) {
            FD_SET(listen_, &readable);
        }
        if (ws_ != INVALID_SOCKET) {
            FD_SET(ws_, &readable);
        }
        timeval timeout{0, 2000};
        if (select(0, &readable, nullptr, nullptr, &timeout) <= 0) {
            return;
        }
        if (listen_ != INVALID_SOCKET && FD_ISSET(listen_, &readable)) {
            acceptClient();
        }
        if (ws_ != INVALID_SOCKET && FD_ISSET(ws_, &readable)) {
            readClient();
        }
    }

    void acceptClient() {
        const SOCKET c = accept(listen_, nullptr, nullptr);
        if (c == INVALID_SOCKET) {
            return;
        }
        closeWs(); // one UI at a time; a reconnecting HUD replaces the old socket
        u_long nonBlocking = 1;
        ioctlsocket(c, FIONBIO, &nonBlocking);
        const BOOL noDelay = TRUE;
        setsockopt(c, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&noDelay), sizeof(noDelay));
        ws_ = c;
    }

    void closeWs() {
        if (ws_ != INVALID_SOCKET) {
            closesocket(ws_);
            resetGuard();
        }
        ws_ = INVALID_SOCKET;
        wsOpen_ = false;
        rx_.clear();
        fragment_.clear();
    }

    void readClient() {
        char buf[65536];
        const int got = recv(ws_, buf, sizeof(buf), 0);
        if (got == 0 || (got < 0 && WSAGetLastError() != WSAEWOULDBLOCK)) {
            closeWs();
            return;
        }
        if (got < 0) {
            return;
        }
        rx_.append(buf, static_cast<std::size_t>(got));
        if (!wsOpen_ && !handshake()) {
            return;
        }
        parseFrames();
    }

    void rejectHandshake(const char* status) {
        const std::string response = std::string("HTTP/1.1 ") + status + "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        sendAll(ws_, response.data(), response.size());
        closeWs();
    }

    bool handshake() {
        const std::size_t end = rx_.find("\r\n\r\n");
        if (end == std::string::npos) {
            if (rx_.size() > kMaxHandshake) {
                closeWs();
            }
            return false;
        }
        const std::string head = rx_.substr(0, end + 2);
        rx_.erase(0, end + 4);
        const std::string lower = toLower(head);
        const auto header = [&](std::string_view name) -> std::string {
            const std::string needle = "\r\n" + std::string(name) + ":";
            const std::size_t at = lower.find(needle);
            if (at == std::string::npos) {
                return {};
            }
            std::size_t begin = at + needle.size();
            const std::size_t stop = head.find("\r\n", begin);
            while (begin < stop && (head[begin] == ' ' || head[begin] == '\t')) {
                ++begin;
            }
            std::size_t last = stop;
            while (last > begin && (head[last - 1] == ' ' || head[last - 1] == '\t')) {
                --last;
            }
            return head.substr(begin, last - begin);
        };

        if (!lower.starts_with("get ") || toLower(header("upgrade")) != "websocket") {
            rejectHandshake("400 Bad Request");
            return false;
        }
        // Browsers send their page origin; refuse web pages so a random site can't drive the session.
        // ponytail: blocklist http(s) origins only; switch to an allowlist once Gameface's origin is confirmed.
        const std::string origin = toLower(header("origin"));
        if (origin.starts_with("http://") || origin.starts_with("https://")) {
            rejectHandshake("403 Forbidden");
            return false;
        }
        const std::string accept = websocketAcceptKey(header("sec-websocket-key"));
        if (header("sec-websocket-key").empty() || accept.empty()) {
            rejectHandshake("400 Bad Request");
            return false;
        }
        const std::string response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                                     "Sec-WebSocket-Accept: " + accept + "\r\n\r\n";
        if (!sendAll(ws_, response.data(), response.size())) {
            closeWs();
            return false;
        }
        wsOpen_ = true;
        return true;
    }

    void parseFrames() {
        while (ws_ != INVALID_SOCKET && rx_.size() >= 2) {
            const auto b0 = static_cast<std::uint8_t>(rx_[0]);
            const auto b1 = static_cast<std::uint8_t>(rx_[1]);
            const bool fin = (b0 & 0x80) != 0;
            const std::uint8_t opcode = b0 & 0x0F;
            const bool masked = (b1 & 0x80) != 0;
            std::uint64_t length = b1 & 0x7F;
            std::size_t pos = 2;
            if (length == 126) {
                if (rx_.size() < 4) {
                    return;
                }
                length = (std::uint64_t{static_cast<std::uint8_t>(rx_[2])} << 8) | static_cast<std::uint8_t>(rx_[3]);
                pos = 4;
            } else if (length == 127) {
                if (rx_.size() < 10) {
                    return;
                }
                length = 0;
                for (std::size_t i = 2; i < 10; ++i) {
                    length = (length << 8) | static_cast<std::uint8_t>(rx_[i]);
                }
                pos = 10;
            }
            // Clients must mask; reserved bits must be clear; cap size before allocating.
            if (!masked || (b0 & 0x70) != 0 || length > kMaxIpcMessage) {
                closeWs();
                return;
            }
            const std::size_t payloadLen = static_cast<std::size_t>(length);
            if (rx_.size() < pos + 4 + payloadLen) {
                return;
            }
            const char* mask = rx_.data() + pos;
            std::string payload = rx_.substr(pos + 4, payloadLen);
            for (std::size_t i = 0; i < payload.size(); ++i) {
                payload[i] = static_cast<char>(payload[i] ^ mask[i & 3]);
            }
            rx_.erase(0, pos + 4 + payloadLen);

            switch (opcode) {
            case 0x0: // continuation
                if (fragmentOpcode_ == 0 || fragment_.size() + payload.size() > kMaxIpcMessage) {
                    closeWs();
                    return;
                }
                fragment_ += payload;
                if (fin) {
                    deliver(fragmentOpcode_ == 0x1, fragment_);
                    fragment_.clear();
                    fragmentOpcode_ = 0;
                }
                break;
            case 0x1:
            case 0x2:
                if (fin) {
                    deliver(opcode == 0x1, payload);
                } else {
                    fragment_ = std::move(payload);
                    fragmentOpcode_ = opcode;
                }
                break;
            case 0x8: // close
                sendWsFrame(0x8, {});
                closeWs();
                return;
            case 0x9: // ping
                sendWsFrame(0xA, payload);
                break;
            default: // pong / unknown control frames
                break;
            }
        }
    }

    void sendWsFrame(std::uint8_t opcode, std::string_view payload) {
        std::string frame;
        frame.reserve(payload.size() + 10);
        frame.push_back(static_cast<char>(0x80 | opcode));
        if (payload.size() < 126) {
            frame.push_back(static_cast<char>(payload.size()));
        } else if (payload.size() <= 0xFFFF) {
            frame.push_back(static_cast<char>(126));
            frame.push_back(static_cast<char>((payload.size() >> 8) & 0xFF));
            frame.push_back(static_cast<char>(payload.size() & 0xFF));
        } else {
            frame.push_back(static_cast<char>(127));
            for (int shift = 56; shift >= 0; shift -= 8) {
                frame.push_back(static_cast<char>((static_cast<std::uint64_t>(payload.size()) >> shift) & 0xFF));
            }
        }
        frame.append(payload);
        if (!sendAll(ws_, frame.data(), frame.size())) {
            closeWs();
        }
    }

    // ---- named pipe (non-blocking, polled on the same thread so the SPSC queues keep one producer) ----
    void openPipe() {
        // FIRST_PIPE_INSTANCE: fail rather than share a pipe name another process squatted on.
        const HANDLE h = CreateNamedPipeW(kPipeName, PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE,
                                          PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_NOWAIT | PIPE_REJECT_REMOTE_CLIENTS,
                                          1, kPipeBuffer, kPipeBuffer, 0, nullptr);
        if (h == INVALID_HANDLE_VALUE) {
            debugLog("cannot create \\\\.\\pipe\\PZ2CoopPipe, retrying");
            return;
        }
        pipe_ = h;
    }

    void disconnectPipe() {
        DisconnectNamedPipe(pipe_);
        pipeConnected_ = false;
        pipeRx_.clear();
        resetGuard();
    }

    void pollPipe() {
        if (pipe_ == INVALID_HANDLE_VALUE) {
            return;
        }
        if (!pipeConnected_) {
            // ponytail: PIPE_NOWAIT polling instead of overlapped I/O; fine for one local client.
            if (ConnectNamedPipe(pipe_, nullptr)) {
                pipeConnected_ = true;
            } else {
                const DWORD err = GetLastError();
                if (err == ERROR_PIPE_CONNECTED) {
                    pipeConnected_ = true;
                } else if (err == ERROR_NO_DATA) {
                    DisconnectNamedPipe(pipe_); // client came and went; listen again
                }
            }
            if (!pipeConnected_) {
                return;
            }
            pipeRx_.clear();
        }
        for (;;) {
            char buf[65536];
            DWORD got = 0;
            if (ReadFile(pipe_, buf, sizeof(buf), &got, nullptr)) {
                pipeRx_.append(buf, got);
                deliver(!pipeRx_.empty() && pipeRx_[0] == '{', pipeRx_);
                pipeRx_.clear();
                continue;
            }
            const DWORD err = GetLastError();
            if (err == ERROR_MORE_DATA) {
                pipeRx_.append(buf, got);
                if (pipeRx_.size() > kMaxIpcMessage) {
                    disconnectPipe();
                    return;
                }
                continue;
            }
            if (err != ERROR_NO_DATA) {
                disconnectPipe(); // broken pipe / client gone
            }
            return;
        }
    }

    void writePipe(std::string_view data) {
        DWORD written = 0;
        if (!WriteFile(pipe_, data.data(), static_cast<DWORD>(data.size()), &written, nullptr)) {
            const DWORD err = GetLastError();
            if (err == ERROR_NO_DATA || err == ERROR_BROKEN_PIPE || err == ERROR_PIPE_NOT_CONNECTED) {
                disconnectPipe();
            }
        }
        // ponytail: a full pipe buffer drops the message; the pipe is a tooling/fallback channel.
    }

    SOCKET listen_ = INVALID_SOCKET;
    SOCKET ws_ = INVALID_SOCKET;
    bool wsOpen_ = false;
    std::string rx_;
    std::string fragment_;
    std::uint8_t fragmentOpcode_ = 0;

    HANDLE pipe_ = INVALID_HANDLE_VALUE;
    bool pipeConnected_ = false;
    std::string pipeRx_;
#endif

    NetProducer outgoing_{g_OutgoingQueue};
    FileBridge files_; // line protocol core (+ file transport, dead in retail)
    MemBridge mem_;    // shared Lua-table transport
    HWND clipWindow_ = nullptr;
    std::string roomCode_;
    bool updateWanted_ = false;
    bool updateStarted_ = false;
    std::atomic<bool> updateDone_{false};
    std::string updateLatest_; // written by the worker before updateDone_
    std::mutex reportMu_;
    std::vector<std::string> reportEvents_; // report_info / report_result lines from worker threads
    std::string issueUrl_;                  // last sent report, guarded by reportMu_
    Clock::time_point nextAutotest_ = Clock::now();
    bool exploreKeyDown_ = false;
};

} // namespace

void startIpcBridge() {
    // Intentionally leaked; see startSteamP2P().
    auto* server = new IpcServer();
    std::thread([server] { server->run(); }).detach();
}

} // namespace pz2
