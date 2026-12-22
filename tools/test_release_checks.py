#!/usr/bin/env python3
"""Offline tests for the release guards in make_installer.py and run_all_tests.py
(run: python tools/test_release_checks.py)."""
import pathlib
import sys
import tempfile
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import defender_submit  # noqa: E402
from make_installer import banned_files, is_release_dll  # noqa: E402
from run_all_tests import SPACEWAR, uncaptured_builtins  # noqa: E402

PACK = "Win64/ovldata/PZ2Coop/"

# SAF-08: strings holding "n", escapes or comment marks must not hide the code between them.
assert uncaptured_builtins('f("nine", pairs(t), "none")') == ["pairs"]
assert uncaptured_builtins(r'local a = "q\"n" .. tostring(1) .. "n"') == ["tostring"]
assert uncaptured_builtins('local a = "pairs(" -- next(\n') == []
assert uncaptured_builtins('local pairs = global.pairs\nfor k in pairs("n") do end\n') == []

# SAF-02: only a build that says DEV_DIAG is OFF may ship.
assert is_release_dll("A:BOOL=ON\nPZ2COOP_DEV_DIAG:BOOL=OFF\nB:BOOL=ON\n")
assert not is_release_dll("PZ2COOP_DEV_DIAG:BOOL=ON\n")
assert not is_release_dll("")

# SAF-06: only the mod's own archives, at their own path.
good = ["version.dll", *(PACK + n for n in ("Main.ovl", "Init.ovl", "Anims.ovl", "Manifest.xml", "UI/PZ2CoopUI.template"))]
assert banned_files(good) == []
bad = [PACK + "UI/PZ2CoopUI.ovl", PACK + "Main-OTHERPC.ovl", "Win64/ovldata/Content0/Main.ovl", PACK + "x.PPUIPKG",
       "steam_appid.txt"]
assert banned_files(good + bad) == bad

# SAF-11: Valve's test app id, but not any other 480.
for hit in ("SteamAPI_RestartAppIfNecessary(480)", "constexpr AppId_t kAppId = 480;", 'SetEnv(L"SteamAppId", L"480")'):
    assert SPACEWAR.search(hit), hit
for miss in ("req.title.size() > 480", "kAppId = 3219030; width = 480", "app_id = 4800"):
    assert not SPACEWAR.search(miss), miss

# Defender WDSI submission brief generator (offline, no browser/network).
with tempfile.TemporaryDirectory() as tmp:
    tdir = pathlib.Path(tmp)
    zpath = tdir / "PZ2Coop.zip"
    with zipfile.ZipFile(zpath, "w") as z:
        z.writestr("version.dll", b"fake-dll-bytes")
        z.writestr("Win64/ovldata/PZ2Coop/Manifest.xml", b"<manifest/>")
    payload = defender_submit.build_payload(zpath, "0.6.8", detection_name="Trojan:Win32/Wacatac.B!ml")
    assert payload["portal_url"] == defender_submit.WDSI_URL
    assert payload["dll_sha256"] == defender_submit.sha256_bytes(b"fake-dll-bytes")
    assert payload["zip_sha256"] == defender_submit.sha256_file(zpath)
    assert payload["fields"]["product_version"] == "0.6.8"
    assert payload["fields"]["detection_name"] == "Trojan:Win32/Wacatac.B!ml"
    assert "releases/tag/v0.6.8" in payload["fields"]["download_url"]
    jpath, tpath = defender_submit.write_submission_files(payload, tdir / "out.json", tdir / "out.txt")
    assert jpath.is_file() and tpath.is_file()
    assert payload["dll_sha256"] in tpath.read_text(encoding="utf-8")

print("release checks: PASS")
