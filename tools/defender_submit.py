#!/usr/bin/env python3
"""Prepare a Microsoft Defender (WDSI) false-positive submission brief for a release zip.

Microsoft's WDSI portal requires interactive sign-in and CAPTCHA verification, so this script
never attempts to automate or bypass the submission form. Instead, it computes the exact file
hashes and writes build/defender_submission.json + build/defender_submission.txt so a human
(or a browser-capable AI assistant filling fields up to the CAPTCHA) has every field ready.

Usage:
  python tools/defender_submit.py                        # write build/defender_submission.{json,txt}
  python tools/defender_submit.py --open                 # also open WDSI in browser + Explorer on zip
  python tools/defender_submit.py --open --copy          # also copy Additional Information to clipboard
  python tools/defender_submit.py --detection "Trojan:Win32/Wacatac.B!ml"
  python tools/defender_submit.py --json                 # print JSON payload to stdout
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import webbrowser
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DEFAULT_ZIP = REPO / "dist" / "PZ2Coop.zip"
OUT_JSON = REPO / "build" / "defender_submission.json"
OUT_TXT = REPO / "build" / "defender_submission.txt"

WDSI_URL = "https://www.microsoft.com/en-us/wdsi/filesubmission"
NEXUS_URL = "https://www.nexusmods.com/planetzoo2/mods/83?tab=files"
GITHUB_REPO_URL = "https://github.com/TylerBits/Planet-Zoo-2-Co-op"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def detect_version(explicit: str | None = None) -> str:
    if explicit:
        return explicit.strip().lstrip("v")
    latest = REPO / "latest.json"
    if latest.is_file():
        try:
            ver = json.loads(latest.read_text(encoding="utf-8")).get("version", "")
            if isinstance(ver, str) and ver.strip():
                return ver.strip()
        except Exception:
            pass
    bridge = REPO / "src" / "ovl_mod" / "pz2coop.bridge.lua"
    if bridge.is_file():
        m = re.search(r'^local c_sModVersion = "([^"]+)"', bridge.read_text(encoding="utf-8", errors="replace"), re.M)
        if m:
            return m.group(1)
    return "unknown"


def build_payload(
    zip_path: Path,
    version: str,
    detection_name: str = "",
    contact_email: str = "",
) -> dict:
    """Build the structured Microsoft WDSI false-positive metadata dictionary."""
    zip_path = zip_path.resolve()
    if not zip_path.is_file():
        raise FileNotFoundError(f"Release zip not found: {zip_path}")

    zip_sha = sha256_file(zip_path)
    zip_size = zip_path.stat().st_size
    dll_sha = ""
    dll_size = 0
    with zipfile.ZipFile(zip_path, "r") as z:
        if "version.dll" in z.namelist():
            dll_bytes = z.read("version.dll")
            dll_sha = sha256_bytes(dll_bytes)
            dll_size = len(dll_bytes)

    release_url = f"{GITHUB_REPO_URL}/releases/tag/v{version}" if version and version != "unknown" else f"{GITHUB_REPO_URL}/releases"

    additional_info = (
        f"False positive report for PZ2-Coop v{version}, an open-source, unofficial peer-to-peer co-op mod "
        f"for the Steam game Planet Zoo 2 (AppID 3219030).\n\n"
        f"What the archive contains:\n"
        f"- version.dll (unsigned x64 C++20 proxy DLL loaded only by PlanetZoo2.exe; forwards System32\\version.dll "
        f"exports, uses Valve's Steam Datagram Relay via the game's steam_api64.dll for P2P multiplayer sync, "
        f"communicates in-process with the mod's Lua scripts, checks GitHub latest.json for update notices, and "
        f"includes an opt-in in-game bug report uploader).\n"
        f"- Win64/ovldata/PZ2Coop/* (Lua mod data archives and UI patch templates).\n\n"
        f"No persistence, no elevation, no listening ports, no telemetry, and full source code is publicly auditable:\n"
        f"- GitHub repository: {GITHUB_REPO_URL}\n"
        f"- GitHub release: {release_url}\n"
        f"- Nexus Mods page: {NEXUS_URL}\n"
        f"- PZ2Coop.zip SHA-256: {zip_sha}\n"
        f"- version.dll SHA-256: {dll_sha}"
    )

    return {
        "portal_url": WDSI_URL,
        "submission_type": "Software developer",
        "product_family": "Microsoft Defender Antivirus",
        "verdict_claim": "Incorrectly detected as malware/malicious (false positive)",
        "zip_path": str(zip_path),
        "zip_name": zip_path.name,
        "zip_size_bytes": zip_size,
        "zip_sha256": zip_sha,
        "dll_sha256": dll_sha,
        "dll_size_bytes": dll_size,
        "fields": {
            "company_name": "PZ2-Coop (TylerBits)",
            "product_name": "PZ2-Coop (Planet Zoo 2 Co-op Mod)",
            "product_version": version,
            "detection_name": detection_name,
            "contact_email": contact_email,
            "download_url": release_url,
            "nexus_url": NEXUS_URL,
            "source_url": GITHUB_REPO_URL,
            "additional_information": additional_info,
        },
    }


def format_text(payload: dict) -> str:
    f = payload["fields"]
    lines = [
        "=== Microsoft Defender (WDSI) False-Positive Submission ===",
        f"Portal URL:      {payload['portal_url']}",
        f"Submit as:       {payload['submission_type']}",
        f"Product:         {payload['product_family']}",
        f"Belief:          {payload['verdict_claim']}",
        "",
        f"File to upload:  {payload['zip_path']}",
        f"Zip SHA-256:     {payload['zip_sha256']} ({payload['zip_size_bytes']} bytes)",
        f"DLL SHA-256:     {payload['dll_sha256']} ({payload['dll_size_bytes']} bytes)",
        "",
        f"Company Name:    {f['company_name']}",
        f"Product Name:    {f['product_name']}",
        f"Version:         {f['product_version']}",
        f"Detection Name:  {f['detection_name'] or '(fill from Defender / VirusTotal if shown)'}",
        f"Download URL:    {f['download_url']}",
        f"Source URL:      {f['source_url']}",
        "",
        "--- Additional Information (paste into comments box) ---",
        f["additional_information"],
        "",
        "NOTE: Complete the Microsoft sign-in / CAPTCHA and click Submit manually in the browser.",
    ]
    return "\n".join(lines) + "\n"


def write_submission_files(payload: dict, out_json: Path = OUT_JSON, out_txt: Path = OUT_TXT) -> tuple[Path, Path]:
    out_json.parent.mkdir(parents=True, exist_ok=True)
    out_txt.parent.mkdir(parents=True, exist_ok=True)
    out_json.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    out_txt.write_text(format_text(payload), encoding="utf-8")
    return out_json, out_txt


def copy_to_clipboard(text: str) -> bool:
    if sys.platform != "win32":
        return False
    try:
        subprocess.run(
            ["powershell", "-NoProfile", "-Command", "$input | Set-Clipboard"],
            input=text,
            text=True,
            check=True,
        )
        return True
    except Exception:
        return False


def open_portal_and_folder(zip_path: Path) -> None:
    webbrowser.open(WDSI_URL)
    if sys.platform == "win32" and zip_path.is_file():
        subprocess.Popen(["explorer.exe", f"/select,{zip_path}"])


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Prepare Microsoft Defender WDSI false-positive submission details.")
    parser.add_argument("--zip", type=Path, default=DEFAULT_ZIP, help="Path to release zip (default: dist/PZ2Coop.zip)")
    parser.add_argument("--version", type=str, default=None, help="Mod version (auto-detected if omitted)")
    parser.add_argument("--detection", type=str, default="", help="Exact Defender detection name, if known")
    parser.add_argument("--email", type=str, default=os.environ.get("WDSI_CONTACT_EMAIL", ""), help="Optional contact email")
    parser.add_argument("--open", action="store_true", help="Open WDSI portal in browser and select zip in Explorer")
    parser.add_argument("--copy", action="store_true", help="Copy Additional Information text to clipboard (Windows)")
    parser.add_argument("--json", action="store_true", help="Print JSON payload to stdout")
    args = parser.parse_args(argv)

    version = detect_version(args.version)
    payload = build_payload(args.zip, version, detection_name=args.detection, contact_email=args.email)
    out_json, out_txt = write_submission_files(payload)

    if args.copy:
        if copy_to_clipboard(payload["fields"]["additional_information"]):
            print("[defender_submit] copied Additional Information to clipboard", file=sys.stderr)
    if args.open:
        open_portal_and_folder(Path(payload["zip_path"]))

    if args.json:
        print(json.dumps(payload, indent=2))
    else:
        print(f"[defender_submit] wrote {out_json} and {out_txt} (v{version}, zip sha256={payload['zip_sha256'][:12]}...)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
