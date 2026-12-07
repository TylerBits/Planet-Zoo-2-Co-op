#!/usr/bin/env python3
"""Zero-dependency Cobra Lua static quality gate for PZ2-Coop (run: python tools/lint_lua_rules.py).

Enforces three project-specific invariants in <2 s offline (stdlib only):
  1. [COBRA_GLOBAL] Uncaptured Cobra module() globals: flags bare Lua builtins
     (pairs, ipairs, next, tostring, tonumber, type, pcall, xpcall, error, assert, select,
     rawget, rawset, setmetatable, getmetatable, unpack, load, loadstring, print) and
     stdlib tables (table.*, string.*, math.*, coroutine.*, os.*, io.*, utf8.*) used in
     module(...) files without a local capture from global.*, or captured with bare
     `local x = x` after module().
  2. [ECHO_GUARD] Rule 2 echo-suppression audit: verifies Bridge.SendPacket keeps its
     s.bApplying guard and audits outgoing mutation send sites in production Lua modules
     to confirm an IsApplying / remote-apply / echo-mute guard is present in the enclosing
     function or its intra-file callers (supports `-- lint:allow-no-echo-guard`).
  3. [WIRE_SCHEMA] Wire schema key consistency across src/ovl_mod/*.lua and
     src/proxy_dll/*.{hpp,cpp}: extracts JSON packet keys sent and read for shared message
     kinds (session:base, session:hostflags, vehicle, roster, mobs, crowd, phys_roster,
     phys_pose, phys_claim, parkopen, spawnopen, pb, gmove, etc.) and flags unread/unsent
     mismatches as well as cross-packet asymmetric key names (e.g. tags vs htags).

Output format: compact `FILE:LINE: [RULE] message` lines.
Exit codes: 0 when no errors (warnings allowed unless --strict), 1 on any error.
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys
from dataclasses import dataclass

ROOT = pathlib.Path(__file__).resolve().parents[1]
MOD_DIR = ROOT / "src" / "ovl_mod"
PROXY_DIR = ROOT / "src" / "proxy_dll"

# Strip comments & string literals while preserving newlines so line numbers stay exact.
_STRIP_LUA_RE = re.compile(
    r'--\[(=*)\[.*?\]\1\]|--[^\n]*|\[(=*)\[.*?\]\2\]|"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'',
    re.S,
)
_STRIP_CPP_RE = re.compile(
    r'/\*.*?\*/|//[^\n]*',
    re.S,
)

COBRA_BARE_FUNCS = (
    "pairs", "ipairs", "next", "tostring", "tonumber", "type",
    "pcall", "xpcall", "error", "assert", "select",
    "rawget", "rawset", "setmetatable", "getmetatable",
    "unpack", "load", "loadstring", "print",
)
COBRA_BARE_LIBS = ("table", "string", "math", "coroutine", "os", "io", "utf8")

# Lua block opener/closer regexes for accurate function span tracking.
_LUA_FUNC_START_RE = re.compile(
    r'^(?P<indent>[ \t]*)(?:'
    r'(?:local\s+)?function\s+(?P<n1>[\w.:]+)\s*\('
    r'|local\s+(?P<n2>[A-Za-z_]\w*)\s*=\s*function\s*\('
    r'|(?P<n3>[A-Za-z_][\w.]*)\s*=\s*function\s*\('
    r')'
)
_LUA_TOKEN_RE = re.compile(r'\b(function|if|for|while|repeat|do|then|until|end)\b')

_GUARD_RE = re.compile(
    r'IsApplying|g_IsApplyingRemoteAction|bApplying|nEchoMuteUntil|'
    r'IsRemoteEcho|TakeRemoteEcho|bSuppress|Bridge\.EndApply|'
    r'lint:allow-no-echo-guard'
)
# Packet types / streams that are intentionally non-echoable (presence, session control,
# handshake, save transfer, host-authoritative ledger 0x11, 0x31 mob/crowd/physics poses).
_EXEMPT_SEND_RE = re.compile(
    r'c_n(?:Session|Handshake|Save|Ledger|Cursor|Avatar|Action|Presence|Vehicle|Pose|Digest|Crowd|Peer)\w*'
    r'|\b0x0[0-9a-fA-F]\b|\b0x1[0-9a-fA-F]\b|\b0x31\b'
    r'|k\s*=\s*"(?:session|bintent|mobs|crowd|avatar_req|digest|phys_pose|phys_claim|phys_roster|roster|vehicle|vpose|action|ground)"'
    r'|BuildRoster|tPart\b|s\.tParts'
)
_SEND_CALL_RE = re.compile(r'\b(?:Bridge\.)?SendPacket\s*\(')

# Keys added automatically by Bridge / envelope framing or optional protocol tags.
_META_WIRE_KEYS = frozenset({"k", "op", "b", "q", "rp", "u", "s", "t", "to"})

# Related packet pairs that mirror the same semantic payload and should share key names.
_PAIRED_SCHEMAS: tuple[tuple[str, str, tuple[tuple[str, str], ...]], ...] = (
    ("session:base", "session:hostflags", (("htags", "tags"),)),
)


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    rule: str
    severity: str  # "ERROR" or "WARN"
    message: str

    def format(self) -> str:
        tag = self.rule if self.severity == "ERROR" else f"{self.rule}_WARN"
        return f"{self.path}:{self.line}: [{tag}] {self.message}"


def _blank_match(m: re.Match[str]) -> str:
    s = m.group(0)
    if "\n" not in s:
        return " " * len(s)
    return "".join("\n" if ch == "\n" else " " for ch in s)


def strip_lua(src: str) -> str:
    """Replace Lua comments and string literals with spaces, keeping newlines intact."""
    return _STRIP_LUA_RE.sub(_blank_match, src)


def strip_cpp_comments(src: str) -> str:
    """Replace C++ comments with spaces, keeping newlines and string literals intact."""
    return _STRIP_CPP_RE.sub(_blank_match, src)


def parse_lua_functions(code: str) -> list[tuple[str, int, int]]:
    """Return [(name, start_line, end_line), ...] for named Lua functions using block depth."""
    lines = code.splitlines()
    results: list[tuple[str, int, int]] = []
    # Stack of active blocks: (kind, func_name_or_None, start_line)
    # kind is "func" | "block" | "repeat"
    stack: list[tuple[str, str | None, int]] = []

    for lineno, ln in enumerate(lines, 1):
        m_fn = _LUA_FUNC_START_RE.match(ln)
        fn_name = (m_fn.group("n1") or m_fn.group("n2") or m_fn.group("n3")) if m_fn else None
        tokens = _LUA_TOKEN_RE.findall(ln)
        # In Lua: `for ... do`, `while ... do`, `if ... then` open 1 block each.
        # Standalone `do` opens 1 block; `do` paired with `for`/`while` on the same statement does NOT open a second.
        pending_loop = False
        used_fn_name = False
        for tok in tokens:
            if tok == "function":
                name_here = fn_name if not used_fn_name else None
                used_fn_name = True
                stack.append(("func", name_here, lineno))
            elif tok in ("for", "while"):
                stack.append(("block", None, lineno))
                pending_loop = True
            elif tok == "do":
                if pending_loop:
                    pending_loop = False
                else:
                    stack.append(("block", None, lineno))
            elif tok == "if":
                stack.append(("block", None, lineno))
            elif tok == "repeat":
                stack.append(("repeat", None, lineno))
            elif tok == "until":
                for idx in range(len(stack) - 1, -1, -1):
                    if stack[idx][0] == "repeat":
                        stack.pop(idx)
                        break
            elif tok == "end":
                pending_loop = False
                if stack:
                    kind, name, start = stack.pop()
                    if kind == "func" and name is not None:
                        results.append((name, start, lineno))

    # Close any unterminated functions at EOF gracefully.
    for kind, name, start in stack:
        if kind == "func" and name is not None:
            results.append((name, start, len(lines)))
    results.sort(key=lambda item: (item[1], -item[2]))
    return results


# ---- Rule 1: Uncaptured Cobra module() globals -----------------------------------------------------------

_IDENT_RE = re.compile(r'[A-Za-z_]\w*')
_BARE_FUNC_RE = re.compile(r'(?<![\w.:])(' + '|'.join(COBRA_BARE_FUNCS) + r')\s*\(')
_BARE_LIB_RE = re.compile(r'(?<![\w.:])(' + '|'.join(COBRA_BARE_LIBS) + r')\s*\.\s*[A-Za-z_]\w*')
_POST_MOD_CAP_RE = re.compile(
    r'\blocal\s+(' + '|'.join(COBRA_BARE_FUNCS + COBRA_BARE_LIBS) + r')\s*=\s*\1\b(?!\s*\.)'
)


def check_cobra_globals(rel: str, src: str, stripped: str | None = None) -> list[Finding]:
    """Flag bare Lua builtins / stdlibs in module(...) files without local captures from global.*."""
    code = stripped if stripped is not None else strip_lua(src)
    lines = code.splitlines()
    mod_line = next((i for i, ln in enumerate(lines, 1) if "module(" in ln or re.search(r'\bmodule\s*\(', ln)), None)
    if mod_line is None:
        return []

    findings: list[Finding] = []
    # Map module-level (indent 0) local declarations -> earliest declaration line.
    top_locals: dict[str, int] = {}
    for lineno, ln in enumerate(lines, 1):
        if not ln.startswith("local "):
            continue
        mf = re.match(r'^local\s+function\s+([A-Za-z_]\w*)', ln)
        if mf:
            top_locals.setdefault(mf.group(1), lineno)
            continue
        m = re.match(r'^local\s+([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)', ln)
        if m:
            for nm in m.group(1).split(","):
                top_locals.setdefault(nm.strip(), lineno)

    # Lazy function list only if we find a candidate bare global.
    funcs_cache: list[tuple[str, int, int]] | None = None

    def _is_shadowed_locally(name: str, lineno: int) -> bool:
        nonlocal funcs_cache
        if funcs_cache is None:
            funcs_cache = parse_lua_functions(code)
        for _, start, end in funcs_cache:
            if start <= lineno <= end:
                if re.search(rf'\bfunction\b[^(]*\([^)]*\b{name}\b', lines[start - 1]):
                    return True
                body = "\n".join(lines[start - 1 : lineno])
                if re.search(rf'\blocal\s+(?:[A-Za-z_]\w*\s*,\s*)*{name}\b', body):
                    return True
        return False

    # Scan post-module text in one regex pass per pattern (much faster than line-by-line regexes).
    mod_end_offset = sum(len(l) + 1 for l in lines[:mod_line])
    tail = code[mod_end_offset:]

    def _line_of(offset: int) -> int:
        return mod_line + 1 + tail.count("\n", 0, offset)

    for m in _POST_MOD_CAP_RE.finditer(tail):
        name = m.group(1)
        lineno = _line_of(m.start())
        if f"global.{name}" not in lines[lineno - 1]:
            findings.append(Finding(
                rel, lineno, "COBRA_GLOBAL", "ERROR",
                f"`local {name} = {name}` after module() captures nil; use `local {name} = global.{name}`",
            ))

    seen_per_symbol: set[str] = set()
    for m in _BARE_FUNC_RE.finditer(tail):
        name = m.group(1)
        if name in seen_per_symbol:
            continue
        lineno = _line_of(m.start())
        cap_line = top_locals.get(name)
        if cap_line is not None and cap_line < lineno:
            continue
        ln = lines[lineno - 1]
        if re.search(rf'\blocal\s+(?:function\s+)?{name}\b', ln) or _is_shadowed_locally(name, lineno):
            continue
        seen_per_symbol.add(name)
        findings.append(Finding(
            rel, lineno, "COBRA_GLOBAL", "ERROR",
            f"uncaptured Cobra global `{name}()` in module() file; bind `local {name} = global.{name}`",
        ))

    for m in _BARE_LIB_RE.finditer(tail):
        lib = m.group(1)
        if lib in seen_per_symbol:
            continue
        lineno = _line_of(m.start())
        cap_line = top_locals.get(lib)
        if cap_line is not None and cap_line < lineno:
            continue
        ln = lines[lineno - 1]
        if re.search(rf'\blocal\s+{lib}\b', ln) or _is_shadowed_locally(lib, lineno):
            continue
        seen_per_symbol.add(lib)
        findings.append(Finding(
            rel, lineno, "COBRA_GLOBAL", "ERROR",
            f"uncaptured Cobra global `{lib}.*` in module() file; bind `local {lib} = global.{lib}`",
        ))

    return findings


# ---- Rule 2: Echo-Suppression Audit ----------------------------------------------------------------------

def check_echo_guards(
    lua_files: dict[str, str],
    stripped_cache: dict[str, str] | None = None,
) -> list[Finding]:
    """Audit outgoing mutation send sites against Rule 2 (g_IsApplyingRemoteAction / Bridge.IsApplying)."""
    findings: list[Finding] = []
    cache = stripped_cache if stripped_cache is not None else {}

    # 1. Verify Bridge.SendPacket keeps its core s.bApplying guard.
    bridge_rel = "src/ovl_mod/pz2coop.bridge.lua"
    bridge_src = lua_files.get(bridge_rel)
    if bridge_src is not None:
        code = cache.get(bridge_rel) or strip_lua(bridge_src)
        funcs = parse_lua_functions(code)
        lines = code.splitlines()
        sp = next(((s, e) for n, s, e in funcs if n == "Bridge.SendPacket"), None)
        if sp is None:
            findings.append(Finding(bridge_rel, 1, "ECHO_GUARD", "ERROR", "Bridge.SendPacket definition not found"))
        else:
            body = "\n".join(lines[sp[0] - 1 : sp[1]])
            if "s.bApplying" not in body and "IsApplying" not in body:
                findings.append(Finding(
                    bridge_rel, sp[0], "ECHO_GUARD", "ERROR",
                    "Bridge.SendPacket missing s.bApplying echo-suppression guard (Rule 2)",
                ))

    # 2. Audit every production Lua module (skip autotest drivers, bridge itself, database registration).
    for rel, raw in sorted(lua_files.items()):
        name = rel.rsplit("/", 1)[-1]
        if ".at_" in name or name in (
            "pz2coop.autotest.lua", "pz2coop.bridge.lua", "database.pz2coopluadatabase.lua",
        ):
            continue
        code = cache.get(rel) or strip_lua(raw)
        if "SendPacket(" not in code:
            continue
        raw_lines = raw.splitlines()
        code_lines = code.splitlines()
        funcs = parse_lua_functions(code)

        # Build function map and intra-file caller graph (use outermost enclosing named function for inner helpers).
        bodies: dict[str, tuple[int, int, str, str]] = {}
        for fname, start, end in funcs:
            bodies[fname] = (
                start,
                end,
                "\n".join(code_lines[start - 1 : end]),
                "\n".join(raw_lines[max(0, start - 2) : end]),
            )

        ident_sets = {cname: set(_IDENT_RE.findall(ccode)) for cname, (_, _, ccode, _) in bodies.items()}
        short_names = {target: target.rsplit(".", 1)[-1].rsplit(":", 1)[-1] for target in bodies}
        callers: dict[str, set[str]] = {fn: set() for fn in bodies}
        for cname, (cs, ce, _, _) in bodies.items():
            words = ident_sets[cname]
            for target, (ts, te, _, _) in bodies.items():
                if target == cname:
                    continue
                if (cs <= ts and te <= ce) or short_names[target] in words:
                    callers[target].add(cname)

        def _has_guard_up(fn: str, depth: int = 0, seen: set[str] | None = None) -> bool:
            if seen is None:
                seen = set()
            if fn in seen or depth > 5:
                return False
            seen.add(fn)
            info = bodies.get(fn)
            if info is None:
                return False
            _, _, _, rbody = info
            if _GUARD_RE.search(rbody):
                return True
            return any(_has_guard_up(c, depth + 1, seen) for c in callers.get(fn, ()))

        # Find innermost enclosing function for each SendPacket call.
        for lineno, cln in enumerate(code_lines, 1):
            if not _SEND_CALL_RE.search(cln):
                continue
            ctx_raw = "\n".join(raw_lines[max(0, lineno - 3) : min(len(raw_lines), lineno + 3)])
            if "lint:allow-no-echo-guard" in ctx_raw:
                continue
            if _EXEMPT_SEND_RE.search(ctx_raw):
                continue
            # Find enclosing named function (prefer innermost; also check all enclosing functions)
            enclosing = [fn for fn, s, e in funcs if s <= lineno <= e]
            if any(_has_guard_up(fn) for fn in enclosing):
                continue
            enc_label = enclosing[-1] if enclosing else "<top-level>"
            findings.append(Finding(
                rel, lineno, "ECHO_GUARD", "ERROR",
                f"SendPacket in `{enc_label}` lacks IsApplying/remote-apply guard "
                "(add guard or `-- lint:allow-no-echo-guard`)",
            ))

    return findings


# ---- Rule 3: Wire Schema Key Consistency -----------------------------------------------------------------

def _extract_lua_table_literal(src: str, open_brace_idx: int) -> str | None:
    """Extract balanced `{ ... }` content starting at open_brace_idx (ignoring strings)."""
    depth = 0
    in_str: str | None = None
    i = open_brace_idx
    n = len(src)
    while i < n:
        ch = src[i]
        if in_str is not None:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_str:
                in_str = None
        else:
            if ch in ('"', "'"):
                in_str = ch
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return src[open_brace_idx + 1 : i]
        i += 1
    return None


def _top_level_table_keys(body: str) -> set[str]:
    """Extract top-level `key = ...` identifiers from a Lua table literal body (depth 0 only)."""
    keys: set[str] = set()
    depth = 0
    in_str: str | None = None
    i = 0
    n = len(body)
    buf: list[str] = []
    while i < n:
        ch = body[i]
        if in_str is not None:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_str:
                in_str = None
            buf.append(" ")
        else:
            if ch in ('"', "'"):
                in_str = ch
                buf.append(" ")
            elif ch in "{([":
                depth += 1
                buf.append(" ")
            elif ch in "})]":
                depth = max(0, depth - 1)
                buf.append(" ")
            elif depth == 0:
                buf.append(ch)
            else:
                buf.append(" ")
        i += 1
    flat = "".join(buf)
    for m in re.finditer(r'(?<![\w.])([A-Za-z_]\w*)\s*=(?!=)', flat):
        keys.add(m.group(1))
    return keys


def _find_enclosing_brace(src: str, pos: int) -> int | None:
    """Walk backward from pos (at depth 0) to find the opening `{` of the table containing pos."""
    depth = 0
    i = pos - 1
    limit = max(0, pos - 2000)
    while i >= limit:
        ch = src[i]
        if ch == "}":
            depth += 1
        elif ch == "{":
            if depth == 0:
                return i
            depth -= 1
        i -= 1
    return None


def _extract_lua_wire_schemas(lua_files: dict[str, str]) -> tuple[
    dict[str, dict[str, tuple[str, int]]],
    dict[str, dict[str, tuple[str, int]]],
]:
    """Return (sent_keys, read_keys) mapping kind -> {key -> (file, line)} across production Lua."""
    sent: dict[str, dict[str, tuple[str, int]]] = {}
    read: dict[str, dict[str, tuple[str, int]]] = {}

    for rel, raw in sorted(lua_files.items()):
        name = rel.rsplit("/", 1)[-1]
        if ".at_" in name or name in ("pz2coop.autotest.lua", "database.pz2coopluadatabase.lua"):
            continue
        # Strip only comments (keep string literals so we see k = "X", op = "Y")
        no_cmt = re.sub(r'--\[(=*)\[.*?\]\1\]|--[^\n]*', _blank_match, raw, flags=re.S)

        # 1) Sent keys from table literals containing k = "..." (anchor on `k = "..."` for O(N) speed).
        seen_braces: set[int] = set()
        for km in re.finditer(r'(?<![\w.])k\s*=\s*"([a-zA-Z0-9_]+)"', no_cmt):
            brace = _find_enclosing_brace(no_cmt, km.start())
            if brace is None or brace in seen_braces:
                continue
            seen_braces.add(brace)
            body = _extract_lua_table_literal(no_cmt, brace)
            if body is None:
                continue
            k = km.group(1)
            opm = re.search(r'(?<![\w.])op\s*=\s*"([a-zA-Z0-9_]+)"', body)
            kind = f"{k}:{opm.group(1)}" if opm else k
            lineno = no_cmt.count("\n", 0, brace) + 1
            keys = _top_level_table_keys(body) - _META_WIRE_KEYS
            bucket = sent.setdefault(kind, {})
            for key in keys:
                bucket.setdefault(key, (rel, lineno))

            # Also check if this table literal is assigned to a local variable (`local tData = {k = ...}`)
            # and augmented with `tData.foo = ...` in the next 25 lines.
            line_start = no_cmt.rfind("\n", 0, brace) + 1
            prefix = no_cmt[line_start:brace]
            vm = re.search(r'\blocal\s+([A-Za-z_]\w*)\s*=\s*$', prefix)
            if vm:
                var = vm.group(1)
                after_lines = no_cmt[brace + len(body) + 2 :].splitlines()[:25]
                for offset, aln in enumerate(after_lines, 1):
                    if re.match(r'^\s*end\b', aln):
                        break
                    for am in re.finditer(rf'(?<![\w.]){re.escape(var)}\.([A-Za-z_]\w*)\s*=(?!=)', aln):
                        key = am.group(1)
                        if key not in _META_WIRE_KEYS:
                            bucket.setdefault(key, (rel, lineno + offset))

        # 2) Read keys from `if/elseif ... <var>.k == "X" [and <var>.op == "Y"] then ...` branches.
        lines = no_cmt.splitlines()
        nlines = len(lines)
        for i, ln in enumerate(lines):
            if '.k == "' not in ln:
                continue
            # Look across 2 lines in case the condition wraps (as in pz2coop.bridge.lua:1636-1637)
            cond = ln + (" " + lines[i + 1] if i + 1 < nlines and "then" not in ln else "")
            if not re.search(r'\b(?:if|elseif)\b', cond):
                continue
            km = re.search(r'([A-Za-z_][\w.]*)\.k\s*==\s*"([a-zA-Z0-9_]+)"', cond)
            if not km:
                continue
            var, k = km.group(1), km.group(2)
            opm = re.search(rf'{re.escape(var)}\.op\s*==\s*"([a-zA-Z0-9_]+)"', cond)
            kind = f"{k}:{opm.group(1)}" if opm else k
            # Scan branch body until matching `elseif`/`else`/`end` at <= branch indent.
            indent = len(ln) - len(ln.lstrip())
            start_j = i + (2 if "then" not in ln and i + 1 < nlines else 1)
            bucket = read.setdefault(kind, {})
            for j in range(start_j, min(nlines, start_j + 60)):
                bln = lines[j]
                stripped = bln.lstrip()
                if stripped and (len(bln) - len(stripped)) <= indent and re.match(r'^(?:elseif|else|end)\b', stripped):
                    break
                for rm in re.finditer(rf'(?<![\w.]){re.escape(var)}\.([A-Za-z_]\w*)\b(?!\s*=(?!=))', bln):
                    key = rm.group(1)
                    if key not in _META_WIRE_KEYS:
                        bucket.setdefault(key, (rel, j + 1))

    return sent, read


def _extract_cpp_wire_keys(cpp_files: dict[str, str]) -> tuple[
    dict[str, dict[str, tuple[str, int]]],
    dict[str, dict[str, tuple[str, int]]],
]:
    """Extract C++ JSON command/event/packet keys from src/proxy_dll/*.{hpp,cpp}."""
    sent: dict[str, dict[str, tuple[str, int]]] = {}
    read: dict[str, dict[str, tuple[str, int]]] = {}

    for rel, raw in sorted(cpp_files.items()):
        no_cmt = strip_cpp_comments(raw)
        lines = no_cmt.splitlines()
        # Track emitted JSON events (`"event":"<name>"`) and parsed commands (`cmd == "<name>"`).
        for idx, ln in enumerate(lines, 1):
            em = re.search(r'"event"\s*:\s*"([a-zA-Z0-9_]+)"', ln)
            if em:
                kind = f"cpp_event:{em.group(1)}"
                bucket = sent.setdefault(kind, {})
                for km in re.finditer(r'"([a-zA-Z_]\w*)"\s*:', ln):
                    if km.group(1) != "event":
                        bucket.setdefault(km.group(1), (rel, idx))

            cm = re.search(r'if\s*\(\s*cmd\s*==\s*"([a-zA-Z0-9_]+)"\s*\)', ln)
            if cm:
                kind = f"cpp_cmd:{cm.group(1)}"
                bucket = read.setdefault(kind, {})
                depth = ln.count("{") - ln.count("}")
                # Scan strictly inside the matching `{ ... }` block of this `if (cmd == "...")`.
                for off, bln in enumerate(lines[idx : idx + 30], 1):
                    if depth <= 0:
                        break
                    for gm in re.finditer(r'jsonGet(?:String|Number|Bool|Int)\s*\([^,]+,\s*"([a-zA-Z_]\w*)"', bln):
                        bucket.setdefault(gm.group(1), (rel, idx + off))
                    depth += bln.count("{") - bln.count("}")

    return sent, read


def check_wire_schemas(lua_files: dict[str, str], cpp_files: dict[str, str]) -> list[Finding]:
    """Check wire schema key consistency across Lua and C++."""
    findings: list[Finding] = []
    sent_lua, read_lua = _extract_lua_wire_schemas(lua_files)
    sent_cpp, read_cpp = _extract_cpp_wire_keys(cpp_files)

    # Also extract Lua Bridge.SendCommand("cmd", { ... }) -> cpp_cmd:<cmd> to cross-check Lua <-> C++.
    for rel, raw in sorted(lua_files.items()):
        name = rel.rsplit("/", 1)[-1]
        if ".at_" in name or name == "pz2coop.autotest.lua":
            continue
        no_cmt = re.sub(r'--\[(=*)\[.*?\]\1\]|--[^\n]*', _blank_match, raw, flags=re.S)
        for m in re.finditer(r'SendCommand\s*\(\s*"([a-zA-Z0-9_]+)"\s*,\s*\{', no_cmt):
            cmd = m.group(1)
            brace = no_cmt.find("{", m.start())
            body = _extract_lua_table_literal(no_cmt, brace)
            if body is None:
                continue
            lineno = no_cmt.count("\n", 0, m.start()) + 1
            bucket = sent_lua.setdefault(f"cpp_cmd:{cmd}", {})
            for key in _top_level_table_keys(body):
                bucket.setdefault(key, (rel, lineno))

    # Build union of sub-op keys (`X:*`) so receivers checking `k == "X"` without narrowing `op`
    # see every key sent by any sub-op of `X` (e.g. `terrain` + `terrain:shapestamp`/`terrain:heightstamp`).
    sent_with_subops: dict[str, dict[str, tuple[str, int]]] = {k: dict(v) for k, v in sent_lua.items()}
    for kind, keys in sent_lua.items():
        if ":" in kind:
            parent = kind.split(":", 1)[0]
            pb = sent_with_subops.setdefault(parent, {})
            for key, loc in keys.items():
                pb.setdefault(key, loc)

    # 1. For every Lua packet kind that has BOTH literal sender(s) and explicit receiver reads,
    #    flag keys read by a receiver that are never written by any sender for that kind.
    #    (Skip kinds whose sender builds keys dynamically via helper functions like RegionFields/PackPart.)
    dynamic_kinds = {"p", "fence", "path", "ground", "vehicle", "action", "plumb:junction"}
    for kind in sorted(set(sent_with_subops) & set(read_lua)):
        if kind in dynamic_kinds:
            continue
        s_keys = sent_with_subops[kind]
        r_keys = read_lua[kind]
        if not s_keys:
            continue
        for key, (rel, lineno) in sorted(r_keys.items()):
            if key not in s_keys:
                findings.append(Finding(
                    rel, lineno, "WIRE_SCHEMA", "WARN",
                    f"packet `{kind}` reads key `{key}` which no sender sets "
                    f"(sent keys: {', '.join(sorted(s_keys))})",
                ))

    # 2. Cross-check Lua SendCommand -> C++ handleCommand keys (keys C++ reads that Lua never sends).
    for kind in sorted(set(sent_lua) & set(read_cpp)):
        s_keys = sent_lua[kind]
        r_keys = read_cpp[kind]
        if not s_keys:
            continue
        for key, (rel, lineno) in sorted(r_keys.items()):
            if key == "cmd" or key in s_keys:
                continue
            # Some commands are also sent from JS UI (CoopMenu.js); warn rather than hard-fail.
            findings.append(Finding(
                rel, lineno, "WIRE_SCHEMA", "WARN",
                f"C++ `{kind}` reads `{key}` not found in Lua SendCommand (may come from UI JS; "
                f"Lua sends: {', '.join(sorted(s_keys))})",
            ))

    # 3. Cross-packet semantic asymmetry check (e.g., session:base uses `htags` while session:hostflags uses `tags`).
    for kind_a, kind_b, pairs in _PAIRED_SCHEMAS:
        keys_a = sent_lua.get(kind_a, {})
        keys_b = sent_lua.get(kind_b, {})
        for ka, kb in pairs:
            if ka in keys_a and kb in keys_b and ka not in keys_b and kb not in keys_a:
                rel_a, ln_a = keys_a[ka]
                rel_b, ln_b = keys_b[kb]
                findings.append(Finding(
                    rel_b, ln_b, "WIRE_SCHEMA", "WARN",
                    f"asymmetric wire key: `{kind_b}` uses `{kb}` while `{kind_a}` "
                    f"({rel_a}:{ln_a}) uses `{ka}` for the same room flag",
                ))

    # Keep sent_cpp referenced for completeness (can be extended for JS UI checks later).
    _ = sent_cpp
    return findings


# ---- Driver & Self-Test ----------------------------------------------------------------------------------

def lint_workspace(root: pathlib.Path = ROOT) -> tuple[list[Finding], int, int]:
    """Run all rules on the workspace; returns (findings, lua_file_count, cpp_file_count)."""
    lua_files: dict[str, str] = {}
    mod_dir = root / "src" / "ovl_mod"
    if mod_dir.is_dir():
        for p in sorted(mod_dir.glob("*.lua")):
            lua_files[p.relative_to(root).as_posix()] = p.read_text(encoding="utf-8", errors="replace")

    cpp_files: dict[str, str] = {}
    proxy_dir = root / "src" / "proxy_dll"
    if proxy_dir.is_dir():
        for p in sorted(proxy_dir.glob("*.[ch]pp")):
            if p.name == "selftest.cpp":
                continue
            cpp_files[p.relative_to(root).as_posix()] = p.read_text(encoding="utf-8", errors="replace")

    stripped_cache = {rel: strip_lua(src) for rel, src in lua_files.items()}
    findings: list[Finding] = []
    for rel, src in sorted(lua_files.items()):
        findings.extend(check_cobra_globals(rel, src, stripped=stripped_cache[rel]))
    findings.extend(check_echo_guards(lua_files, stripped_cache=stripped_cache))
    findings.extend(check_wire_schemas(lua_files, cpp_files))
    findings.sort(key=lambda f: (f.path, f.line, f.rule))
    return findings, len(lua_files), len(cpp_files)


def run_selftests() -> None:
    """Negative & positive unit tests verifying every rule catches real bugs without false positives."""
    # 1. COBRA_GLOBAL: bare pairs() and table.insert() fail; global.pairs & comments/strings pass.
    bad_global = (
        "local M = module(...)\n"
        "local function F(t)\n"
        "  for k in pairs(t) do table.insert(t, k) end\n"
        "end\n"
    )
    f1 = check_cobra_globals("bad.lua", bad_global)
    assert len(f1) == 2 and all(f.rule == "COBRA_GLOBAL" for f in f1), f"expected 2 COBRA_GLOBAL, got {f1}"

    bad_post_mod = (
        "local M = module(...)\n"
        "local pairs = pairs\n"
        "local function F(t) for k in pairs(t) do end end\n"
    )
    f1b = check_cobra_globals("bad2.lua", bad_post_mod)
    assert any(f.rule == "COBRA_GLOBAL" and "captures nil" in f.message for f in f1b), f"expected post-module capture error, got {f1b}"

    good_global = (
        "local global = _G\n"
        "local pairs = global.pairs\n"
        "local table = global.table\n"
        "local M = module(...)\n"
        "-- ipairs(t) math.floor(1) in comment\n"
        'local s = "tostring(x) string.format()"\n'
        "local function F(t)\n"
        "  local n = global.tonumber('1')\n"
        "  for k in pairs(t) do table.insert(t, n) end\n"
        "end\n"
    )
    assert check_cobra_globals("good.lua", good_global) == [], "false positive on clean Cobra module"

    # 2. ECHO_GUARD: unguarded SendPacket fails; guarded or allow-listed passes.
    fake_bridge = (
        "local Bridge = module(...)\n"
        "Bridge.SendPacket = function(nType, sFile, tData)\n"
        "  if nType >= 0x20 and s.bApplying then return false end\n"
        "end\n"
    )
    bad_echo = (
        "local Sync = module(...)\n"
        "local function OnPlace(x)\n"
        "  Bridge.SendPacket(c_nPlaceObject, nil, {k = 'p', x = x})\n"
        "end\n"
    )
    f2 = check_echo_guards({"src/ovl_mod/pz2coop.bridge.lua": fake_bridge, "src/ovl_mod/pz2coop.fake.lua": bad_echo})
    assert len(f2) == 1 and f2[0].rule == "ECHO_GUARD", f"expected 1 ECHO_GUARD, got {f2}"

    good_echo = (
        "local Sync = module(...)\n"
        "local function OnPlace(x)\n"
        "  if Bridge.IsApplying() then return end\n"
        "  Bridge.SendPacket(c_nPlaceObject, nil, {k = 'p', x = x})\n"
        "end\n"
        "local function HostTick()\n"
        "  -- lint:allow-no-echo-guard\n"
        "  Bridge.SendPacket(c_nEventPacket, nil, {k = 'custom'})\n"
        "end\n"
    )
    assert check_echo_guards({"src/ovl_mod/pz2coop.bridge.lua": fake_bridge, "src/ovl_mod/pz2coop.good.lua": good_echo}) == []

    # 3. WIRE_SCHEMA: receiver reading unsent key fails; paired asymmetry warns.
    sender = (
        'local A = module(...)\n'
        'local function Send()\n'
        '  Bridge.SendPacket(0x12, nil, {k = "session", op = "base", htags = true, wspd = 100})\n'
        '  Bridge.SendPacket(0x12, nil, {k = "session", op = "hostflags", tags = true, wspd = 100})\n'
        'end\n'
    )
    receiver = (
        'local B = module(...)\n'
        'local function Recv(tMsg)\n'
        '  if tMsg.tData.k == "session" and tMsg.tData.op == "hostflags" then\n'
        '    local x = tMsg.tData.missing_key\n'
        '  end\n'
        'end\n'
    )
    f3 = check_wire_schemas({"src/ovl_mod/a.lua": sender, "src/ovl_mod/b.lua": receiver}, {})
    assert any(f.rule == "WIRE_SCHEMA" and "missing_key" in f.message for f in f3), f"expected missing_key finding, got {f3}"
    assert any(f.rule == "WIRE_SCHEMA" and "asymmetric" in f.message for f in f3), f"expected asymmetry warn, got {f3}"


def main() -> int:
    parser = argparse.ArgumentParser(description="Zero-dependency Cobra Lua static quality gate")
    parser.add_argument("--strict", action="store_true", help="Treat warnings as errors (non-zero exit)")
    parser.add_argument("--quiet", action="store_true", help="Print findings only (suppress OK summary)")
    parser.add_argument("--no-selftest", action="store_true", help="Skip built-in linter self-tests")
    args = parser.parse_args()

    if not args.no_selftest:
        run_selftests()

    findings, n_lua, n_cpp = lint_workspace(ROOT)
    errors = [f for f in findings if f.severity == "ERROR"]
    warns = [f for f in findings if f.severity == "WARN"]

    for f in findings:
        print(f.format())

    failed = bool(errors) or (args.strict and bool(warns))
    if not failed and not args.quiet:
        warn_note = f", {len(warns)} warning(s)" if warns else ""
        print(f"OK: {n_lua} Lua + {n_cpp} C++ files clean{warn_note}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
