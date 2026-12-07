#pragma once

#include <string>
#include <string_view>

namespace pz2 {

// Update check for the main menu popup (JoinFriends.js). The Nexus page is hidden and its API needs a per-user
// key, so the newest version comes from latest.json at the root of the public GitHub repo, which
// tools/make_installer.py writes and the maintainer pushes after uploading the zip to Nexus.
inline constexpr wchar_t kUpdateHost[] = L"raw.githubusercontent.com";
inline constexpr wchar_t kUpdatePath[] = L"/TylerBits/Planet-Zoo-2-Co-op/main/latest.json";
inline constexpr wchar_t kNexusFilesUrl[] = L"https://www.nexusmods.com/planetzoo2/mods/83?tab=files";

// "version" of the manifest JSON when it is 1-32 chars of [0-9A-Za-z.-+], else "".
std::string parseLatestVersion(std::string_view body);
// Blocking HTTPS GET of the manifest (a few seconds at most); "" on any failure.
std::string fetchLatestVersion();
// Opens the Nexus files tab in the default browser. The URL is fixed: nothing remote picks it.
void openUpdatePage();

} // namespace pz2
