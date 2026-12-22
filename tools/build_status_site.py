#!/usr/bin/env python3
"""Parse docs/FEATURE_STATUS.md (single source of truth) into docs/status_site/data.js and tools/status_short.py.

Usage:
  python tools/build_status_site.py          regenerate docs/status_site/data.js and tools/status_short.py
  python tools/build_status_site.py --check  exit 0 if both generated files match docs/FEATURE_STATUS.md, else 1
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MD_PATH = ROOT / "docs" / "FEATURE_STATUS.md"
DATA_JS_PATH = ROOT / "docs" / "status_site" / "data.js"
SHORT_PY_PATH = ROOT / "tools" / "status_short.py"

# Developer shorthand that must never reach the public site: bug IDs, code identifiers, file names, hex ids.
JARGON = re.compile(r"[A-Z]{2,}-\d|\w_\w|0x[0-9a-fA-F]|\.(lua|js|dll|py|md)\b|`|2-PC|\bsolo\b|offline", re.I)

_STATE_MAP = {
    "mixed (live solo + offline)": "Live Solo + Offline",
    "live 2-pc + offline upgrades": "Live 2-PC + Offline",
    "live solo (cost) / offline": "Live Solo / Offline",
}


def clean(s: str) -> str:
    s = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", s)
    return s.replace("**", "").replace("`", "").strip()


def kind(state: str) -> str:
    s = state.lower()
    if any(w in s for w in ("blocked", "planned", "cut", "deferred", "partial")):
        return "o"
    if s.startswith("verified") or s == "live 2-pc" or s.startswith("live 2-pc /") or s == "live 2-pc (prior)":
        return "w"
    if s.startswith("live 2-pc +"):
        return "w"
    if "live" in s:
        return "b"
    return "s"


def short_state(state: str) -> str:
    return _STATE_MAP.get(state.lower(), state)


def short_feature(full: str) -> str:
    """Derive a concise card title from the FEATURE_STATUS.md Feature column."""
    s = full.replace("⇄", "/")
    # Strip verbose parentheticals (> 28 chars or containing file extensions / hex packet ids) while keeping short tags.
    def _trim_paren(m: re.Match[str]) -> str:
        inner = m.group(1)
        if len(inner) <= 20 and not re.search(r"0x[0-9a-fA-F]+|\.lua|\.js|\.\*", inner):
            return f" ({inner})"
        return ""

    s = re.sub(r"\s*\(([^)]+)\)", _trim_paren, s)
    s = re.sub(r"\s{2,}", " ", s).strip(" —-")
    return s if len(s) <= 84 else s[:81].rstrip() + "..."


def short_note(note: str, limit: int = 165) -> str:
    """Derive a compact one-line card summary from the Notes / Gaps column."""
    s = re.sub(r"\s+", " ", note).strip()
    if len(s) <= limit:
        return s
    # Prefer cutting cleanly at a semicolon or sentence boundary inside the budget.
    cut = s[:limit]
    for sep in ("; ", ". "):
        idx = cut.rfind(sep)
        if idx >= 55:
            return cut[:idx].rstrip(".,; ")
    idx = cut.rfind(" ")
    return (cut[:idx] if idx >= 55 else cut).rstrip(".,; ") + "..."


def checklist(md_text: str) -> list[dict]:
    """Parse the plain-English '## Site Checklist' block. Raises on jargon, duplicates or unreadable lines."""
    sections: list[dict] = []
    seen: set[str] = set()
    block = md_text.split("## Site Checklist", 1)[1].split("\n## ", 1)[0]
    in_list = False
    for line in block.splitlines():
        if line.startswith("### "):
            in_list = True
            sections.append({"num": str(len(sections) + 1).zfill(2), "title": line[4:].strip(), "rows": []})
            continue
        if not in_list or not line.strip() or line.strip() == "---":
            continue
        bad = JARGON.search(line)
        if bad:
            raise ValueError(f"developer shorthand '{bad.group()}' in checklist line: {line}")
        feat = re.match(r"- \[([012-])([sb]*)\] (.+)", line)
        job = re.match(r"  - (.+)", line)
        if feat:
            name = feat.group(3).strip()
            if name in seen:
                raise ValueError(f"duplicate checklist feature: {name}")
            seen.add(name)
            sections[-1]["rows"].append({"feature": name, "level": "-012".index(feat.group(1)), "solo": "s" in feat.group(2), "backlog": "b" in feat.group(2), "jobs": []})
        elif job and sections[-1]["rows"]:
            sections[-1]["rows"][-1]["jobs"].append(job.group(1).strip())
        else:
            raise ValueError(f"unreadable checklist line: {line}")
    return sections


def build_artifacts(md_text: str) -> tuple[str, str, int, int]:
    """Parse FEATURE_STATUS.md and return (data_js_text, status_short_py_text, row_count, milestone_count)."""
    in_table = False
    short_rows: list[tuple[str, str, str, str]] = []

    for line in md_text.splitlines():
        if line.startswith("## "):
            in_table = bool(re.match(r"## \d+\. ", line))
        if in_table and line.startswith("|") and not line.startswith("|---") and not line.startswith("| Feature"):
            c = [clean(x) for x in line.strip().strip("|").split(" | ")]
            if len(c) >= 4:
                short_rows.append((short_feature(c[0]), short_state(c[1]), kind(c[1]), short_note(c[3])))

    ms: list[str] = []
    tail = md_text.split("### Remaining Milestones")[1].split("**Bottom line:**")[0]
    for blk in re.split(r"\n(?=\d\. )", tail.strip()):
        m = re.match(r"\d\. (.+)", blk, re.S)
        if m:
            ms.append(clean(re.sub(r"\n\s*-\s*", " ", m.group(1))))
    bottom = clean(md_text.split("**Bottom line:**")[1])
    date = re.search(r"\((\d{4}-\d{2}-\d{2})\)", md_text).group(1)

    data = {"date": date, "milestones": ms, "bottom": bottom, "sections": checklist(md_text)}
    data_js = "window.STATUS=" + json.dumps(data, ensure_ascii=False, indent=1) + ";\n"

    py_lines = [
        '"""AUTO-GENERATED from docs/FEATURE_STATUS.md by tools/build_status_site.py — do not edit manually."""',
        "SHORT = [",
    ]
    for tup in short_rows:
        py_lines.append(f"    {tup!r},")
    py_lines.append("]")
    status_short_py = "\n".join(py_lines) + "\n"

    return data_js, status_short_py, len(short_rows), len(ms)


def main() -> int:
    parser = argparse.ArgumentParser(description="Build docs/status_site/data.js from docs/FEATURE_STATUS.md")
    parser.add_argument("--check", action="store_true", help="Verify generated files match docs/FEATURE_STATUS.md")
    args = parser.parse_args()

    md_text = MD_PATH.read_text(encoding="utf-8")
    data_js, status_short_py, n_rows, n_ms = build_artifacts(md_text)

    if args.check:
        stale: list[str] = []
        cur_js = DATA_JS_PATH.read_text(encoding="utf-8") if DATA_JS_PATH.is_file() else ""
        cur_py = SHORT_PY_PATH.read_text(encoding="utf-8") if SHORT_PY_PATH.is_file() else ""
        # docs/status_site/ is local only (gitignored): a fresh clone has no page to compare
        if DATA_JS_PATH.parent.is_dir() and cur_js != data_js:
            stale.append(DATA_JS_PATH.relative_to(ROOT).as_posix())
        if cur_py != status_short_py:
            stale.append(SHORT_PY_PATH.relative_to(ROOT).as_posix())
        if stale:
            print(f"STALE status artifact(s): {', '.join(stale)} — run: python tools/build_status_site.py")
            return 1
        print(f"status site in sync ({n_rows} rows, {n_ms} milestones)")
        return 0

    DATA_JS_PATH.parent.mkdir(parents=True, exist_ok=True)
    DATA_JS_PATH.write_text(data_js, encoding="utf-8", newline="\n")
    SHORT_PY_PATH.write_text(status_short_py, encoding="utf-8", newline="\n")
    print(f"{n_rows} rows, {n_ms} milestones (updated data.js + tools/status_short.py)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
