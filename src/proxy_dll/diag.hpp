#pragma once

#include <cstdint>
#include <filesystem>
#include <string_view>

namespace pz2 {

// First-run diagnostics: patches PlanetZoo2.exe's own import table so the game's file opens and debug
// output can be observed, logging to <exe dir>\Win64\ovldata\PZ2Coop\logs\diag.log (or %LOCALAPPDATA%\PZ2Coop\logs\diag.log
// when the game folder is read-only, e.g. Program Files (x86) under standard user permissions).
void installDiagnostics();
// Background scan (12 passes, 20 s apart) for the marker string our Lua builds at runtime; proves the
// Lua ran and reports which api.debug file roots work, independent of Lua file I/O. Logs "LUA" lines.
void startDiagnosticScan();
// Appends one line to diag.log (thread-safe). Used by the DLL and, via {"cmd":"diag"}, by Lua.
void diagLog(std::string_view text);
// Flushes buffered diag.log lines immediately (called on shutdown / error / report_bug).
void flushDiagLog();
// Active writable log directory (<game>\Win64\ovldata\PZ2Coop\logs or %LOCALAPPDATA%\PZ2Coop\logs).
std::filesystem::path diagLogDir();
// Points PlanetZoo2.exe's import of <dll>!<function> at hook. original (if still null) is set to the old target
// BEFORE the slot is switched, so a game thread entering the hook mid-patch never sees null. Stays null if not imported.
void patchExeImport(const char* dll, const char* function, void* hook, void*& original);
void patchExeImportByOrdinal(const char* dll, std::uint16_t ordinal, void* hook, void*& original);

} // namespace pz2
