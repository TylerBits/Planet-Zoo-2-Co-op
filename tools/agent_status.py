#!/usr/bin/env python3
"""Read-only orientation & symbol indexer for an agent session (run: python tools/agent_status.py).

  python tools/agent_status.py                        git state, dirty mod files, verify stamp, last autotest lines
  python tools/agent_status.py --symbols <substr>     L<start>-<end> (<N>L) <symbol> for matching Lua, C++, or JS files
  python tools/agent_status.py --sections <substr>    section banners with line ranges for matching Lua, C++, or JS files
  python tools/agent_status.py --grep-symbol <name>   find matching functions/sections/constants across all src/ files
Writes nothing.
"""
from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import autotest_learn  # noqa: E402
import lint_lua_rules  # noqa: E402
import verify_gate  # noqa: E402

AUTOTEST_RE = re.compile(r"AUTOTEST_(META|CHECK|TIMING|SUMMARY|DONE)")
LUA_CONST_RE = re.compile(r"^local\s+(c_\w+)\s*=")
LUA_SECTION_RE = re.compile(r"^--\s*[-=]{3,}\s*(.+?)\s*[-=]*$")
SLASH_SECTION_RE = re.compile(r"^\s*//\s*[-=]{3,}\s*(.+?)\s*[-=]*$")

# C++ function / class / struct / namespace opening lines (brace-tracked).
CPP_TYPE_RE = re.compile(r"^\s*(?:class|struct|namespace|enum(?:\s+class)?)\s+([A-Za-z_][\w:]*)\b")
CPP_FUNC_RE = re.compile(
    r"^(?!\s*(?:if|else|for|while|switch|catch|return|case|default|#))\s*"
    r"(?:[\w:<>,*&\[\]\s]+?\s+)?([A-Za-z_~][\w:~]*)\s*\([^;]*\)\s*(?:const\s*)?(?:noexcept\s*)?(?:override\s*)?\{?\s*$"
)

# JS functions, classes, arrow functions, and object/class methods (brace-tracked).
JS_FUNC_RE = re.compile(
    r"^\s*(?:export\s+)?(?:async\s+)?(?:"
    r"function\s+([A-Za-z_$][\w$]*)\s*\("
    r"|class\s+([A-Za-z_$][\w$]*)\b"
    r"|(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:async\s*)?(?:function\b|\([^)]*\)\s*=>|[A-Za-z_$][\w$]*\s*=>)"
    r"|([A-Za-z_$][\w$]*)\s*\([^)]*\)\s*\{"
    r")"
)
JS_CONTROL_WORDS = frozenset({"if", "for", "while", "switch", "catch", "else", "do", "try", "finally", "return"})
MAX_LINES = 25


def git_summary(root: pathlib.Path) -> list[str]:
    try:
        out = subprocess.run(["git", "status", "--short"], cwd=root, capture_output=True, text=True, check=True).stdout
        branch = subprocess.run(["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=root, capture_output=True,
                                text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return ["git: unavailable"]
    rows = [r for r in out.splitlines() if r.strip()]
    untracked = sum(1 for r in rows if r.startswith("??"))
    return [f"git: {branch}, {len(rows) - untracked} changed, {untracked} untracked"]


def stamp_summary(root: pathlib.Path) -> list[str]:
    dirty = verify_gate.dirty_production_files(root)
    if not dirty:
        return ["mod: no uncommitted production files (no live run required)"]
    plans = verify_gate.required_plans(dirty)
    shown = ", ".join(p.rsplit("/", 1)[-1] for p in dirty[:6]) + (f" +{len(dirty) - 6}" if len(dirty) > 6 else "")
    problem = verify_gate.stamp_problem(root, plans)
    offline = "ok" if verify_gate.offline_stamp_ok(root) else "stale/missing"
    return [f"mod: {len(dirty)} dirty production file(s): {shown}",
            f"stamp: {'VALID' if problem is None else problem} for plan(s) {','.join(plans) or '(none, offline only)'}; offline stamp {offline}"]


def autotest_lines(limit: int = 10) -> list[str]:
    try:
        from extract_all_lua import find_game_dir
        game = find_game_dir()
    except Exception:  # noqa: BLE001 - no Steam/registry
        game = None
    if game is None:
        return ["diag: game not installed"]
    for name in ("diag.log", "diag.prev.log"):
        log = pathlib.Path(game) / "Win64" / "ovldata" / "PZ2Coop" / "logs" / name
        if not log.is_file():
            continue
        hits = [ln.split("lua: ", 1)[-1].strip() for ln in log.read_text(encoding="utf-8", errors="replace").splitlines()
                if AUTOTEST_RE.search(ln)]
        if hits:
            return [f"diag ({name}, last {min(limit, len(hits))} autotest lines):"] + \
                ["  " + (h if len(h) <= 150 else h[:147] + "...") for h in hits[-limit:]]
    return ["diag: no AUTOTEST lines in diag.log / diag.prev.log (last session was not an autotest)"]


def _source_files(root: pathlib.Path) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for folder, patterns in (
        (root / "src" / "ovl_mod", ("*.lua",)),
        (root / "src" / "proxy_dll", ("*.cpp", "*.hpp", "*.h", "*.c")),
        (root / "src" / "ovl_ui", ("*.js",)),
    ):
        if folder.is_dir():
            for pat in patterns:
                files.extend(sorted(folder.glob(pat)))
    return files


def _find_brace_end(lines: list[str], start_idx: int) -> int:
    """Given 0-based start_idx of a C++/JS declaration, return 1-based line of matching `}`."""
    depth = 0
    opened = False
    for idx in range(start_idx, len(lines)):
        ln = re.sub(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|//[^\n]*', "", lines[idx])
        for ch in ln:
            if ch == "{":
                depth += 1
                opened = True
            elif ch == "}":
                depth -= 1
                if opened and depth <= 0:
                    return idx + 1
        if not opened and ";" in ln:
            return idx + 1
    return len(lines)


def extract_sections(path: pathlib.Path, src: str) -> list[tuple[int, int, str]]:
    """Return [(start_line, end_line, title), ...] for section banners in Lua/C++/JS."""
    lines = src.splitlines()
    pat = LUA_SECTION_RE if path.suffix == ".lua" else SLASH_SECTION_RE
    raw: list[tuple[int, str]] = []
    for idx, ln in enumerate(lines, 1):
        m = pat.match(ln)
        if m:
            title = m.group(1).strip(" -=")
            if title:
                raw.append((idx, title))
    out: list[tuple[int, int, str]] = []
    for i, (start, title) in enumerate(raw):
        end = raw[i + 1][0] - 1 if i + 1 < len(raw) else len(lines)
        out.append((start, end, title))
    return out


def extract_symbols(path: pathlib.Path, src: str) -> list[tuple[int, int, str, str]]:
    """Return [(start_line, end_line, kind, name), ...] sorted by start_line.

    kind is one of: 'sec', 'fn', 'const', 'type'.
    """
    ext = path.suffix.lower()
    lines = src.splitlines()
    items: list[tuple[int, int, str, str]] = []

    for start, end, title in extract_sections(path, src):
        items.append((start, end, "sec", f"[section] {title}"))

    if ext == ".lua":
        code = lint_lua_rules.strip_lua(src)
        for name, start, end in lint_lua_rules.parse_lua_functions(code):
            items.append((start, end, "fn", name))
        for idx, ln in enumerate(lines, 1):
            m = LUA_CONST_RE.match(ln)
            if m:
                items.append((idx, idx, "const", m.group(1)))
    elif ext in (".cpp", ".hpp", ".h", ".c"):
        for idx, ln in enumerate(lines):
            # Only index top-level / class-level definitions (indent <= 4) to keep output concise.
            if len(ln) - len(ln.lstrip()) > 4:
                continue
            mt = CPP_TYPE_RE.match(ln)
            if mt and ("{" in ln or (idx + 1 < len(lines) and "{" in lines[idx + 1])):
                end = _find_brace_end(lines, idx)
                items.append((idx + 1, end, "type", mt.group(1)))
                continue
            mf = CPP_FUNC_RE.match(ln)
            if mf:
                has_brace = "{" in ln or (idx + 1 < len(lines) and lines[idx + 1].lstrip().startswith("{"))
                if has_brace:
                    end = _find_brace_end(lines, idx)
                    items.append((idx + 1, end, "fn", mf.group(1)))
    elif ext == ".js":
        for idx, ln in enumerate(lines):
            if len(ln) - len(ln.lstrip()) > 4:
                continue
            mj = JS_FUNC_RE.match(ln)
            if not mj:
                continue
            name = mj.group(1) or mj.group(2) or mj.group(3) or mj.group(4)
            if not name or name in JS_CONTROL_WORDS:
                continue
            end = _find_brace_end(lines, idx)
            items.append((idx + 1, end, "fn", name))

    items.sort(key=lambda it: (it[0], 0 if it[2] == "sec" else 1, -it[1]))
    return items


def _fmt_span(start: int, end: int, name: str) -> str:
    n = max(1, end - start + 1)
    if start == end:
        return f"L{start} (1L) {name}"
    return f"L{start}-{end} ({n}L) {name}"


def symbols(root: pathlib.Path, substr: str) -> list[str]:
    out: list[str] = []
    needle = substr.lower()
    for p in _source_files(root):
        if needle not in p.name.lower() and needle not in p.relative_to(root).as_posix().lower():
            continue
        rel = p.relative_to(root).as_posix()
        src = p.read_text(encoding="utf-8", errors="replace")
        entries = extract_symbols(p, src)
        if not entries:
            continue
        out.append(f"== {rel} ({len(src.splitlines())}L) ==")
        for start, end, _kind, name in entries:
            out.append("  " + _fmt_span(start, end, name))
    return out or [f"no src/ files matching {substr!r}"]


def sections(root: pathlib.Path, substr: str) -> list[str]:
    out: list[str] = []
    needle = substr.lower()
    for p in _source_files(root):
        if needle not in p.name.lower() and needle not in p.relative_to(root).as_posix().lower():
            continue
        rel = p.relative_to(root).as_posix()
        src = p.read_text(encoding="utf-8", errors="replace")
        secs = extract_sections(p, src)
        out.append(f"== {rel} ({len(src.splitlines())}L, {len(secs)} sections) ==")
        for start, end, title in secs:
            out.append("  " + _fmt_span(start, end, title))
    return out or [f"no src/ files matching {substr!r}"]


def grep_symbol(root: pathlib.Path, substr: str) -> list[str]:
    out: list[str] = []
    needle = substr.lower()
    for p in _source_files(root):
        src = p.read_text(encoding="utf-8", errors="replace")
        if needle not in src.lower():
            continue
        rel = p.relative_to(root).as_posix()
        for start, end, _kind, name in extract_symbols(p, src):
            if needle in name.lower():
                out.append(f"{rel}  {_fmt_span(start, end, name)}")
    return out or [f"no symbol matching {substr!r} in src/"]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--symbols", metavar="MODULE_SUBSTR", help="list functions/sections/constants with line ranges")
    parser.add_argument("--sections", metavar="MODULE_SUBSTR", help="list section headers with line ranges")
    parser.add_argument("--grep-symbol", metavar="NAME_SUBSTR", help="find functions/sections/constants across all src/")
    args = parser.parse_args()
    if args.symbols:
        print("\n".join(symbols(ROOT, args.symbols)))
        return 0
    if args.sections:
        print("\n".join(sections(ROOT, args.sections)))
        return 0
    if args.grep_symbol:
        print("\n".join(grep_symbol(ROOT, args.grep_symbol)))
        return 0
    learn_line = autotest_learn.one_line_status(ROOT)
    lines = git_summary(ROOT) + stamp_summary(ROOT) + ([learn_line] if learn_line else []) + autotest_lines()
    print("\n".join(lines[:MAX_LINES]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
