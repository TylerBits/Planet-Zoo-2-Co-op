#include "update_check.hpp"

#include "steam_p2p.hpp"

#include <windows.h>
#include <shellapi.h>
#include <winhttp.h>

namespace pz2 {

std::string parseLatestVersion(std::string_view body) {
    const std::string version = jsonGetString(body, "version");
    if (version.empty() || version.size() > 32) {
        return {};
    }
    for (const char c : version) {
        const bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '.' ||
                        c == '-' || c == '+';
        if (!ok) {
            return {};
        }
    }
    return version;
}

std::string fetchLatestVersion() {
    std::string body;
    HINTERNET session = WinHttpOpen(L"PZ2Coop-UpdateCheck", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME,
                                    WINHTTP_NO_PROXY_BYPASS, 0);
    HINTERNET connect = session ? WinHttpConnect(session, kUpdateHost, INTERNET_DEFAULT_HTTPS_PORT, 0) : nullptr;
    HINTERNET request = connect ? WinHttpOpenRequest(connect, L"GET", kUpdatePath, nullptr, WINHTTP_NO_REFERER,
                                                     WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE)
                                : nullptr;
    if (request != nullptr) {
        WinHttpSetTimeouts(request, 5000, 5000, 5000, 5000);
        DWORD status = 0;
        DWORD statusSize = sizeof(status);
        if (WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) &&
            WinHttpReceiveResponse(request, nullptr) &&
            WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                WINHTTP_HEADER_NAME_BY_INDEX, &status, &statusSize, WINHTTP_NO_HEADER_INDEX) &&
            status == 200) {
            char buf[1024];
            DWORD got = 0;
            while (body.size() < 4096 && WinHttpReadData(request, buf, sizeof(buf), &got) && got > 0) {
                body.append(buf, got);
            }
        }
    }
    if (request) WinHttpCloseHandle(request);
    if (connect) WinHttpCloseHandle(connect);
    if (session) WinHttpCloseHandle(session);
    return parseLatestVersion(body);
}

void openUpdatePage() {
    ShellExecuteW(nullptr, L"open", kNexusFilesUrl, nullptr, nullptr, SW_SHOWNORMAL);
}

} // namespace pz2
