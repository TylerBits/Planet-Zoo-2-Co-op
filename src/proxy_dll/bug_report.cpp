#include "bug_report.hpp"

#include "crash_handler.hpp"
#include "diag.hpp"
#include "steam_p2p.hpp"

#include <windows.h>
#include <shellapi.h>
#include <wincodec.h>
#include <winhttp.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <fstream>

namespace pz2 {

namespace {

namespace fs = std::filesystem;
using Microsoft::WRL::ComPtr;

constexpr std::array<std::string_view, 6> kCategories = {
    "Bug Report",       "Crash / Performance", "Feature Request",
    "Co-op Sync / Multiplayer", "UI & UX Feedback",    "Question / General"};
constexpr std::wstring_view kAppScreenshots = L"760\\remote\\3219030\\screenshots";

std::vector<std::string_view> splitOn(std::string_view text, char sep) {
    std::vector<std::string_view> out;
    std::size_t start = 0;
    for (;;) {
        const std::size_t at = text.find(sep, start);
        out.push_back(text.substr(start, at == std::string_view::npos ? std::string_view::npos : at - start));
        if (at == std::string_view::npos) {
            return out;
        }
        start = at + 1;
    }
}

int hexValue(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

// Last maxBytes of a text file (shared read: diag.log stays open for writing), cut to a line start.
std::string readTail(const fs::path& path, std::size_t maxBytes) {
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        return {};
    }
    in.seekg(0, std::ios::end);
    const std::streamoff size = in.tellg();
    const std::streamoff start = size > static_cast<std::streamoff>(maxBytes) ? size - static_cast<std::streamoff>(maxBytes) : 0;
    in.seekg(start);
    std::string data(static_cast<std::size_t>(size - start), '\0');
    in.read(data.data(), static_cast<std::streamsize>(data.size()));
    data.resize(static_cast<std::size_t>(in.gcount()));
    if (start > 0) {
        const std::size_t nl = data.find('\n');
        data.erase(0, nl == std::string::npos ? 0 : nl + 1);
    }
    return data;
}

std::vector<fs::path> screenshotDirs() {
    std::vector<fs::path> dirs;
    wchar_t buf[MAX_PATH] = {};
    DWORD size = sizeof(buf);
    if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Valve\\Steam", L"SteamPath", RRF_RT_REG_SZ, nullptr, buf, &size) !=
        ERROR_SUCCESS) {
        return dirs;
    }
    std::error_code ec;
    const fs::path userdata = fs::path(buf) / L"userdata";
    for (fs::directory_iterator it(userdata, ec), end; !ec && it != end; it.increment(ec)) {
        const fs::path dir = it->path() / kAppScreenshots;
        if (fs::is_directory(dir, ec)) {
            dirs.push_back(dir);
        }
    }
    return dirs;
}

struct FoundShot {
    std::string name;
    fs::path path;
    std::uintmax_t bytes = 0;
};

// Newest first across every Steam account on this PC (names start with their timestamp).
std::vector<FoundShot> findScreenshots(std::size_t maxCount) {
    std::vector<FoundShot> shots;
    std::error_code ec;
    for (const fs::path& dir : screenshotDirs()) {
        for (fs::directory_iterator it(dir, ec), end; !ec && it != end; it.increment(ec)) {
            const std::string name = it->path().filename().string();
            if (isSafeScreenshotName(name) && it->is_regular_file(ec)) {
                shots.push_back({name, it->path(), it->file_size(ec)});
            }
        }
    }
    std::sort(shots.begin(), shots.end(), [](const FoundShot& a, const FoundShot& b) { return a.name > b.name; });
    if (shots.size() > maxCount) {
        shots.resize(maxCount);
    }
    return shots;
}

std::string thumbnailRgb(IWICImagingFactory* factory, const fs::path& source, unsigned& outW, unsigned& outH) {
    ComPtr<IWICBitmapDecoder> decoder;
    ComPtr<IWICBitmapFrameDecode> frame;
    ComPtr<IWICBitmapScaler> scaler;
    ComPtr<IWICFormatConverter> converter;
    UINT srcW = 0;
    UINT srcH = 0;
    if (FAILED(factory->CreateDecoderFromFilename(source.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand,
                                                  &decoder)) ||
        FAILED(decoder->GetFrame(0, &frame)) || FAILED(frame->GetSize(&srcW, &srcH)) || srcW == 0 || srcH == 0) {
        return {};
    }
    outW = kThumbWidth;
    outH = std::clamp<unsigned>(static_cast<unsigned>((static_cast<std::uint64_t>(kThumbWidth) * srcH + srcW / 2) / srcW),
                                1u, kThumbWidth);
    if (FAILED(factory->CreateBitmapScaler(&scaler)) ||
        FAILED(scaler->Initialize(frame.Get(), outW, outH, WICBitmapInterpolationModeFant)) ||
        FAILED(factory->CreateFormatConverter(&converter)) ||
        FAILED(converter->Initialize(scaler.Get(), GUID_WICPixelFormat24bppRGB, WICBitmapDitherTypeNone, nullptr, 0.0,
                                     WICBitmapPaletteTypeCustom))) {
        return {};
    }
    std::vector<std::uint8_t> pixels(static_cast<std::size_t>(outW) * outH * 3);
    if (FAILED(converter->CopyPixels(nullptr, outW * 3, static_cast<UINT>(pixels.size()), pixels.data()))) {
        return {};
    }
    return base64Encode(pixels.data(), pixels.size());
}

bool fullyRead(const fs::path& path, std::string& out) {
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        return false;
    }
    out.assign(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
    return true;
}

std::vector<ReportAttachment> collectLogs(bool includeLogs, bool includeCrash) {
    flushDiagLog();
    const fs::path dir = diagLogDir();
    std::vector<ReportAttachment> logs;
    const auto add = [&](const fs::path& path, std::string fileName) {
        std::string text = readTail(path, kReportLogTail);
        if (!text.empty()) {
            logs.push_back({"log_" + std::to_string(logs.size()), std::move(fileName), "text/plain",
                            scrubCurrentEnvText(text, true)});
        }
    };
    if (includeLogs) {
        add(dir / L"diag.log", "diag.log");
        add(dir / L"diag.prev.log", "diag.prev.log");
    }
    std::string crashName;
    std::string crashSummary;
    if (includeCrash && findLatestCrashLog(dir, crashName, crashSummary)) {
        add(dir / crashName, crashName);
    }
    return logs;
}

std::wstring widen(std::string_view text) {
    std::wstring out(text.size(), L'\0');
    for (std::size_t i = 0; i < text.size(); ++i) {
        out[i] = static_cast<wchar_t>(static_cast<unsigned char>(text[i]));
    }
    return out;
}

} // namespace

bool isReportCategory(std::string_view category) {
    return std::find(kCategories.begin(), kCategories.end(), category) != kCategories.end();
}

bool isSafeScreenshotName(std::string_view name) {
    if (name.size() < 20 || name.size() > 32 || !name.ends_with(".jpg") || name[14] != '_') {
        return false;
    }
    for (std::size_t i = 0; i + 4 < name.size(); ++i) {
        if (i != 14 && (name[i] < '0' || name[i] > '9')) {
            return false;
        }
    }
    return true;
}

std::string screenshotTimeLabel(std::string_view name) {
    if (!isSafeScreenshotName(name)) {
        return {};
    }
    return std::string(name.substr(0, 4)) + "-" + std::string(name.substr(4, 2)) + "-" + std::string(name.substr(6, 2)) +
           " " + std::string(name.substr(8, 2)) + ":" + std::string(name.substr(10, 2));
}

std::string urlDecode(std::string_view text) {
    std::string out;
    out.reserve(text.size());
    for (std::size_t i = 0; i < text.size(); ++i) {
        if (text[i] == '%' && i + 2 < text.size()) {
            const int hi = hexValue(text[i + 1]);
            const int lo = hexValue(text[i + 2]);
            if (hi >= 0 && lo >= 0) {
                out.push_back(static_cast<char>(hi * 16 + lo));
                i += 2;
                continue;
            }
        }
        out.push_back(text[i]);
    }
    return out;
}

std::string percentEncode(std::string_view text) {
    static constexpr char kHex[] = "0123456789ABCDEF";
    std::string out;
    out.reserve(text.size() * 3);
    for (const char ch : text) {
        const auto c = static_cast<unsigned char>(ch);
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_' ||
            c == '.' || c == '~') {
            out.push_back(static_cast<char>(c));
        } else {
            out.push_back('%');
            out.push_back(kHex[c >> 4]);
            out.push_back(kHex[c & 15]);
        }
    }
    return out;
}

std::string jsonEscapeQuoted(std::string_view text) {
    std::string out = "\"";
    out.reserve(text.size() + 2);
    for (const char c : text) {
        switch (c) {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
            if (static_cast<unsigned char>(c) < 0x20) {
                char buf[8];
                std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned>(static_cast<unsigned char>(c)));
                out += buf;
            } else {
                out.push_back(c);
            }
        }
    }
    out.push_back('"');
    return out;
}

std::optional<ReportRequest> parseReportRequest(std::string_view packed) {
    const auto parts = splitOn(packed, '|');
    if (parts.size() != 6) {
        return std::nullopt;
    }
    ReportRequest req;
    req.category = urlDecode(parts[0]);
    req.title = urlDecode(parts[1]);
    req.description = urlDecode(parts[2]);
    if (!isReportCategory(req.category) || req.title.size() < 3 || req.title.size() > 480 ||
        req.description.size() > 16000 || (parts[4] != "0" && parts[4] != "1") ||
        (parts[5] != "0" && parts[5] != "1")) {
        return std::nullopt;
    }
    if (!parts[3].empty()) {
        for (const std::string_view shot : splitOn(parts[3], ',')) {
            if (!isSafeScreenshotName(shot) || req.shots.size() >= kMaxReportShots) {
                return std::nullopt;
            }
            req.shots.emplace_back(shot);
        }
    }
    req.includeCrash = parts[4] == "1";
    req.includeLogs = parts[5] == "1";
    return req;
}

int fitReportBudget(std::vector<ReportAttachment>& attachments, std::size_t budget) {
    int dropped = 0;
    for (;;) {
        std::size_t total = 0;
        for (const ReportAttachment& a : attachments) {
            total += a.data.size();
        }
        if (total <= budget) {
            return dropped;
        }
        auto largest = attachments.end();
        for (auto it = attachments.begin(); it != attachments.end(); ++it) {
            if (it->field.starts_with("shot_") && (largest == attachments.end() || it->data.size() > largest->data.size())) {
                largest = it;
            }
        }
        if (largest == attachments.end()) {
            return dropped; // only logs left; each is already capped by kReportLogTail
        }
        attachments.erase(largest);
        ++dropped;
    }
}

CrashHeader parseCrashHeader(std::string_view text) {
    CrashHeader h;
    std::size_t pos = 0;
    while (pos < text.size()) {
        std::size_t end = text.find('\n', pos);
        if (end == std::string_view::npos) {
            end = text.size();
        }
        std::string_view line = text.substr(pos, end - pos);
        pos = end + 1;
        if (!line.empty() && line.back() == '\r') {
            line.remove_suffix(1);
        }
        if (line == "--- Stack Trace (module+RVA) ---") {
            break; // header ends here
        }
        auto value = [&](std::string_view key) -> std::string_view {
            return line.starts_with(key) ? line.substr(key.size()) : std::string_view{};
        };
        if (const auto v = value("mod_version: "); !v.empty()) {
            h.modVersion = std::string(v);
        } else if (const auto g = value("game_mode: "); !g.empty()) {
            h.gameMode = std::string(g.substr(0, g.find(' '))); // "ScenarioCareer scenario=..." -> "ScenarioCareer"
        } else if (const auto r = value("coop_role: "); !r.empty()) {
            h.role = std::string(r.substr(0, r.find(' ')));
            const auto p = r.find("peers=");
            if (p != std::string_view::npos) {
                h.peers = std::atoi(std::string(r.substr(p + 6)).c_str());
            }
        }
    }
    return h;
}

std::string buildReportMeta(const ReportRequest& req, std::string_view modVersion, std::string_view gameMode,
                            std::string_view role, int peers, int droppedShots) {
    return "{\"category\":" + jsonEscapeQuoted(req.category) + ",\"title\":" + jsonEscapeQuoted(req.title) +
           ",\"description\":" + jsonEscapeQuoted(req.description) + ",\"mod_version\":" + jsonEscapeQuoted(modVersion) +
           ",\"game_mode\":" + jsonEscapeQuoted(gameMode) + ",\"role\":" + jsonEscapeQuoted(role) +
           ",\"peers\":" + std::to_string(peers) + ",\"dropped_shots\":" + std::to_string(droppedShots) + "}";
}

std::string buildMultipart(std::string_view metaJson, const std::vector<ReportAttachment>& attachments,
                           std::string_view boundary) {
    std::string body;
    const std::string dash = "--" + std::string(boundary);
    body += dash + "\r\nContent-Disposition: form-data; name=\"meta\"\r\n\r\n";
    body += metaJson;
    body += "\r\n";
    for (const ReportAttachment& a : attachments) {
        body += dash + "\r\nContent-Disposition: form-data; name=\"" + a.field + "\"; filename=\"" + a.fileName +
                "\"\r\nContent-Type: " + a.contentType + "\r\n\r\n";
        body += a.data;
        body += "\r\n";
    }
    body += dash + "--\r\n";
    return body;
}

ReportResult parseReportResponse(unsigned status, std::string_view body) {
    ReportResult r;
    if (status == 200 && body.find("\"ok\":true") != std::string_view::npos) {
        r.ok = true;
        r.issueUrl = jsonGetString(body, "issue_url");
        if (!r.issueUrl.starts_with("https://github.com/")) {
            r.issueUrl.clear();
        }
        return r;
    }
    r.error = jsonGetString(body, "error");
    if (r.error.empty()) {
        r.error = status == 0 ? "could not reach the report server" : ("server error " + std::to_string(status));
    }
    return r;
}

std::string buildReportInfoEvent() {
    flushDiagLog();
    const fs::path dir = diagLogDir();
    std::uintmax_t logBytes = 0;
    std::error_code ec;
    for (const wchar_t* name : {L"diag.log", L"diag.prev.log"}) {
        const std::uintmax_t size = fs::file_size(dir / name, ec);
        logBytes += ec ? 0 : std::min<std::uintmax_t>(size, kReportLogTail);
    }
    std::string crashName;
    std::string crashSummary;
    findLatestCrashLog(dir, crashName, crashSummary);

    std::string json = R"({"event":"report_info","logs_kb":)" + std::to_string((logBytes + 1023) / 1024) +
                       R"(,"crash":)" + jsonEscapeQuoted(crashName) + R"(,"shots":[)";
    bool first = true;
    for (const FoundShot& shot : findScreenshots(kListedShots)) {
        unsigned w = 0;
        unsigned h = 0;
        const fs::path thumb = shot.path.parent_path() / L"thumbnails" / shot.path.filename();
        const std::string rgb = screenshotThumbnail(fs::is_regular_file(thumb, ec) ? thumb : shot.path, w, h);
        json += (first ? "{" : ",{") + std::string(R"("name":")") + shot.name + R"(","time":")" +
                screenshotTimeLabel(shot.name) + R"(","kb":)" + std::to_string((shot.bytes + 1023) / 1024) +
                R"(,"w":)" + std::to_string(w) + R"(,"h":)" + std::to_string(h) + R"(,"rgb":")" + rgb + "\"}";
        first = false;
    }
    return json + "]}";
}

std::string screenshotThumbnail(const std::filesystem::path& image, unsigned& outW, unsigned& outH) {
    outW = 0;
    outH = 0;
    const HRESULT co = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    std::string rgb;
    {
        ComPtr<IWICImagingFactory> factory;
        if (SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) {
            rgb = thumbnailRgb(factory.Get(), image, outW, outH);
        }
    }
    if (SUCCEEDED(co)) {
        CoUninitialize();
    }
    if (rgb.empty()) {
        outW = 0;
        outH = 0;
    }
    return rgb;
}

ReportResult submitReport(const ReportRequest& req) {
    std::vector<ReportAttachment> attachments = collectLogs(req.includeLogs, req.includeCrash);
    const auto found = findScreenshots(SIZE_MAX);
    for (const std::string& name : req.shots) {
        const auto it = std::find_if(found.begin(), found.end(), [&](const FoundShot& s) { return s.name == name; });
        std::string data;
        if (it != found.end() && fullyRead(it->path, data)) {
            attachments.push_back({"shot_" + std::to_string(attachments.size()), name, "image/jpeg", std::move(data)});
        }
    }
    const int dropped = fitReportBudget(attachments, kReportBudget);
    const CrashReportInput ctx = currentCrashContext();
    CrashHeader hdr{ctx.modVersion, ctx.gameMode, ctx.coopRole, ctx.peerCount};
    for (const ReportAttachment& a : attachments) {
        if (a.fileName.starts_with("crash_")) { // the crashed session's values, not this (menu) session's
            const CrashHeader c = parseCrashHeader(a.data);
            hdr.modVersion = c.modVersion.empty() ? hdr.modVersion : c.modVersion;
            hdr.gameMode = c.gameMode.empty() ? hdr.gameMode : c.gameMode;
            hdr.role = c.role.empty() ? hdr.role : c.role;
            hdr.peers = c.peers < 0 ? hdr.peers : c.peers;
            break;
        }
    }
    const std::string meta = buildReportMeta(req, hdr.modVersion, hdr.gameMode, hdr.role, hdr.peers, dropped);
    char boundary[64];
    std::snprintf(boundary, sizeof(boundary), "----PZ2CoopReport%016llx", static_cast<unsigned long long>(GetTickCount64()));
    // ponytail: fixed boundary string, not scanned for in the payload; a collision needs this exact text in a log.
    const std::string body = buildMultipart(meta, attachments, boundary);
    diagLog("report: submitting " + req.category + " (" + std::to_string(body.size() / 1024) + " KB, " +
            std::to_string(attachments.size()) + " files, " + std::to_string(dropped) + " screenshots dropped)");

    char dryRun[8] = {};
    if (GetEnvironmentVariableA("PZ2COOP_REPORT_DRYRUN", dryRun, sizeof(dryRun)) > 0) {
        return {true, "", ""};
    }
    if (std::wstring_view(kReportHost).find(L"CHANGE_ME") != std::wstring_view::npos) {
        return {false, "", "report server not configured in this build"};
    }

    unsigned status = 0;
    std::string response;
    HINTERNET session = WinHttpOpen(L"PZ2Coop-Report", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME,
                                    WINHTTP_NO_PROXY_BYPASS, 0);
    HINTERNET connect = session ? WinHttpConnect(session, kReportHost, INTERNET_DEFAULT_HTTPS_PORT, 0) : nullptr;
    HINTERNET request = connect ? WinHttpOpenRequest(connect, L"POST", kReportPath, nullptr, WINHTTP_NO_REFERER,
                                                     WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE)
                                : nullptr;
    if (request != nullptr) {
        WinHttpSetTimeouts(request, 10000, 10000, 60000, 60000);
        const std::wstring headers = L"Content-Type: multipart/form-data; boundary=" + widen(boundary) +
                                     L"\r\nX-PZ2Coop-Version: " + widen(ctx.modVersion) + L"\r\n";
        DWORD code = 0;
        DWORD codeSize = sizeof(code);
        if (WinHttpSendRequest(request, headers.c_str(), static_cast<DWORD>(-1L), const_cast<char*>(body.data()),
                               static_cast<DWORD>(body.size()), static_cast<DWORD>(body.size()), 0) &&
            WinHttpReceiveResponse(request, nullptr) &&
            WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                WINHTTP_HEADER_NAME_BY_INDEX, &code, &codeSize, WINHTTP_NO_HEADER_INDEX)) {
            status = code;
            char buf[1024];
            DWORD got = 0;
            while (response.size() < 8192 && WinHttpReadData(request, buf, sizeof(buf), &got) && got > 0) {
                response.append(buf, got);
            }
        }
    }
    if (request) WinHttpCloseHandle(request);
    if (connect) WinHttpCloseHandle(connect);
    if (session) WinHttpCloseHandle(session);
    ReportResult result = parseReportResponse(status, response);
    diagLog("report: " + (result.ok ? "sent " + result.issueUrl : "failed: " + result.error));
    return result;
}

void takeSteamScreenshot() {
    const HMODULE steam = GetModuleHandleW(L"steam_api64.dll");
    if (steam == nullptr) {
        return;
    }
    const auto accessor = reinterpret_cast<void* (*)()>(GetProcAddress(steam, "SteamAPI_SteamScreenshots_v003"));
    const auto trigger =
        reinterpret_cast<void (*)(void*)>(GetProcAddress(steam, "SteamAPI_ISteamScreenshots_TriggerScreenshot"));
    void* screenshots = accessor != nullptr ? accessor() : nullptr;
    if (screenshots == nullptr || trigger == nullptr) {
        diagLog("report: Steam screenshot interface unavailable");
        return;
    }
    const auto newest = [] {
        const auto shots = findScreenshots(1);
        return shots.empty() ? std::string() : shots.front().name;
    };
    const std::string before = newest();
    trigger(screenshots);
    for (int i = 0; i < 50 && newest() == before; ++i) {
        Sleep(100);
    }
    Sleep(500); // Steam writes the file and its thumbnail after the name appears
}

void openReportUrl(const std::string& url) {
    ShellExecuteW(nullptr, L"open", widen(url).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

std::string reportResultEvent(const ReportResult& result) {
    return std::string(R"({"event":"report_result","ok":)") + (result.ok ? "true" : "false") +
           R"(,"url":)" + jsonEscapeQuoted(result.issueUrl) + R"(,"error":)" + jsonEscapeQuoted(result.error) + "}";
}

} // namespace pz2
