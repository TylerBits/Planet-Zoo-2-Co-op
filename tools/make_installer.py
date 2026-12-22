"""Build dist/PZ2Coop.zip for players.

Zip layout mirrors the game folder, so the player can drag everything in the zip into the folder with PlanetZoo2.exe:
  version.dll                      proxy DLL (Windows only loads it next to the exe)
  Win64/ovldata/PZ2Coop/...        content pack

Install instructions live on the Nexus page (no README in the zip so Ctrl+A / drag-all leaves no stray files).
No installer (.exe / .bat): players distrust them and unsigned ones trip AV / SmartScreen.

  python tools/make_installer.py          # release zip: dist/PZ2Coop.zip (default 16-player / 4-builder DLL)
  python tools/make_installer.py --beta   # beta zip: dist/PZ2Coop-beta-<N>p.zip (2-16 players, solo test stripped)
"""
import json
import re
import shutil
import sys
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_ovl_mod import DLL_PATH, PACK_NAME, REPO, build  # noqa: E402

PACK_ARC = f"Win64/ovldata/{PACK_NAME}"
# Every .ovl the mod builds itself (build_ovl_mod.build). Any other one may hold Frontier content.
ALLOWED_OVLS = {f"{PACK_ARC}/{name}".lower() for name in ("Main.ovl", "Init.ovl", "Anims.ovl")}


def banned_files(names: list[str]) -> list[str]:
    """Zip entry names that must never ship (AGENTS.md rule 8)."""
    out = []
    for name in names:
        low = name.lower()
        if low.endswith((".ppuipkg", "steam_appid.txt")) or (low.endswith(".ovl") and low not in ALLOWED_OVLS):
            out.append(name)
    return out


def is_release_dll(cache_text: str) -> bool:
    """False for a dev-diagnostics version.dll, or when the CMake cache does not say (fail closed)."""
    return re.search(r"^PZ2COOP_DEV_DIAG:BOOL=OFF$", cache_text, re.M) is not None


def main() -> int:
    beta = "--beta" in sys.argv
    if not DLL_PATH.is_file():
        sys.exit(f"build version.dll first ({DLL_PATH})")
    cache_text = (DLL_PATH.parents[1] / "CMakeCache.txt").read_text(encoding="utf-8", errors="replace")
    if not is_release_dll(cache_text):
        sys.exit("[make_installer] version.dll is not a release build (PZ2COOP_DEV_DIAG is not OFF in CMakeCache.txt). "
                 "Run: tools/cmake/bin/cmake.exe -DPZ2COOP_DEV_DIAG=OFF build/proxy_dll, then python tools/build_dll.py")
    m_players = re.search(r"^PZ2COOP_LOBBY_PLAYERS:STRING=(\d+)$", cache_text, re.M)
    m_builders = re.search(r"^PZ2COOP_MAX_BUILDERS:STRING=(\d+)$", cache_text, re.M)
    players = int(m_players.group(1)) if m_players else 0
    builders = int(m_builders.group(1)) if m_builders else 1
    if not 2 <= players <= 16:
        sys.exit(f"[make_installer] unexpected PZ2COOP_LOBBY_PLAYERS={players} in CMakeCache.txt")
    if not beta and players not in (2, 16):
        sys.exit("[make_installer] version.dll has a non-standard player cap: run python tools/build_dll.py "
                 "(or pass --beta for a custom beta zip)")
    out = REPO / "dist" / (f"PZ2Coop-beta-{players}p.zip" if beta else "PZ2Coop.zip")
    pack = build(release=True)
    out.parent.mkdir(parents=True, exist_ok=True)
    entries = {f"{PACK_ARC}/{f.relative_to(pack).as_posix()}": f for f in sorted(pack.rglob("*")) if f.is_file()}
    # AGENTS.md rule 8: the filled UI overlay holds Frontier code; only the template + patches may ship.
    banned = banned_files(list(entries))
    if banned:
        sys.exit(f"[make_installer] refusing to zip files that are not on the release allowlist: {banned}")
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.write(DLL_PATH, "version.dll")
        for name, f in entries.items():
            z.write(f, name)
    label = f"{players} players, max {builders} remote builder(s), solo test stripped"
    print(f"[make_installer] wrote {out} ({out.stat().st_size // 1024} KB; {label})")
    if not beta:
        # Update check manifest (src/proxy_dll/update_check.hpp): installs older than this see the main menu popup
        # once it is on GitHub main. Push it only after the zip is live on Nexus.
        m_ver = re.search(r'^local c_sModVersion = "([^"]+)"', (REPO / "src" / "ovl_mod" / "pz2coop.bridge.lua")
                          .read_text(encoding="utf-8"), re.M)
        if not m_ver:
            sys.exit("[make_installer] c_sModVersion not found in pz2coop.bridge.lua")
        # tools/fetch_reports.py resolves VERSION.dll frames in player crash logs with the released build's PDB.
        symbols = REPO / "build" / "symbols" / m_ver.group(1)
        symbols.mkdir(parents=True, exist_ok=True)
        for f in (DLL_PATH, DLL_PATH.with_suffix(".pdb")):
            shutil.copy2(f, symbols / f.name)
        manifest = REPO / "latest.json"
        manifest.write_text(json.dumps({"version": m_ver.group(1)}) + "\n", encoding="utf-8")
        print(f"[make_installer] wrote {manifest} (v{m_ver.group(1)}): upload the zip to Nexus, then commit + push it")
        # Non-blocking Microsoft Defender (WDSI) false-positive brief (opt-out via --no-defender-prep;
        # pass --open-defender to also launch the WDSI portal + Explorer for manual CAPTCHA submission).
        defender_helper = REPO / "tools" / "defender_submit.py"
        if "--no-defender-prep" not in sys.argv and defender_helper.is_file():
            import subprocess
            try:
                cmd = [sys.executable, str(defender_helper), "--zip", str(out), "--version", m_ver.group(1)]
                if "--open-defender" in sys.argv:
                    cmd += ["--open", "--copy"]
                subprocess.run(cmd, check=False)
                print("[make_installer] Microsoft Defender WDSI brief ready: build/defender_submission.json "
                      "(use skill pz2-defender-submit or run: python tools/defender_submit.py --open --copy)")
            except Exception as exc:
                print(f"[make_installer] note: skipped Defender WDSI prep ({exc})")
        # Non-blocking local release video draft (never uploads; opt-out via --no-video-draft)
        video_planner = REPO / "video_studio" / "scripts" / "plan_release_video.py"
        if "--no-video-draft" not in sys.argv and video_planner.is_file():
            import subprocess
            try:
                subprocess.run([sys.executable, str(video_planner), "--version", m_ver.group(1)], check=False)
            except Exception as exc:
                print(f"[make_installer] note: skipped release video draft ({exc})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
