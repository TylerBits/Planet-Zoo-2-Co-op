#!/usr/bin/env python3
"""Static reference check for src/ovl_mod/*.lua (run: python tools/test_lua_static_refs.py).

1. Every Bridge.<fn> used anywhere (local aliases, pcall(require, ...) aliases, inline require("PZ2Coop.Bridge").X)
   must be defined in pz2coop.bridge.lua. Catches the Bridge.Diag class of bug: a call to a missing function is a
   silent nil-call error (or a guard that is always false) in game.
2. Every field read from a Bridge.GetSession() result must be set by the bridge (Session() initializer or an
   assignment). Catches the GetSession().nSelfSlot class of bug: a field that never exists reads as nil.

Negative tests prove both checks fire on a fake call / fake field; then the real tree must be clean.
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
MOD = ROOT / "src" / "ovl_mod"
BRIDGE_FILE = "pz2coop.bridge.lua"
BRIDGE_MOD = r"""["']PZ2Coop\.Bridge["']"""

_STRIP_RE = re.compile(r"""--\[(=*)\[.*?\]\1\]|--[^\n]*|\[(=*)\[.*?\]\2\]|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'""", re.S)


def strip(src: str) -> str:
    """Comments and string literals blanked (newlines kept, so line numbers stay right)."""
    return _STRIP_RE.sub(lambda m: re.sub(r"[^\n]", " ", m.group(0)), src)


def bridge_exports(src: str) -> set[str]:
    code = strip(src)
    names = set(re.findall(r"^\s*function\s+Bridge[.:](\w+)", code, re.M))
    names |= set(re.findall(r"^\s*Bridge\.(\w+)\s*=(?!=)", code, re.M))
    return names


def session_fields_set(src: str) -> set[str]:
    code = strip(src)
    fields: set[str] = set()
    m = re.search(r"s\.tSession\s*=\s*s\.tSession\s+or\s*\{(.*?)\}\s*\n", code, re.S)
    if m:
        fields |= set(re.findall(r"(\w+)\s*=(?!=)", m.group(1)))
    fields |= set(re.findall(r"\b(?:tSession|s\.tSession|Session\(\))\.(\w+)\s*=(?!=)", code))
    return fields


def bridge_refs(src: str) -> list[tuple[int, str]]:
    """(line, fn) for every Bridge member used in one file."""
    aliases = set(re.findall(r"\blocal\s+(\w+)\s*=\s*require\s*\(?\s*" + BRIDGE_MOD, src))
    aliases |= set(re.findall(r"\blocal\s+\w+\s*,\s*(\w+)\s*=\s*pcall\s*\(\s*require\s*,\s*" + BRIDGE_MOD, src))
    out: list[tuple[int, str]] = []
    for m in re.finditer(r"require\s*\(\s*" + BRIDGE_MOD + r"\s*\)\s*[.:](\w+)", src):
        out.append((src.count("\n", 0, m.start()) + 1, m.group(1)))
    code = strip(src)
    for alias in aliases:
        for m in re.finditer(r"(?<![\w.])" + re.escape(alias) + r"\s*[.:]\s*(\w+)", code):
            out.append((code.count("\n", 0, m.start()) + 1, m.group(1)))
    return out


def session_reads(src: str) -> list[tuple[int, str]]:
    """(line, field) read from a GetSession() result: direct, or via a local bound to it (indent-scoped)."""
    code = strip(src)
    out: list[tuple[int, str]] = []
    for m in re.finditer(r"GetSession\s*\(\s*\)\s*\.(\w+)\b(?!\s*=(?!=))", code):
        out.append((code.count("\n", 0, m.start()) + 1, m.group(1)))
    lines = code.split("\n")
    for i, line in enumerate(lines):
        m = re.match(r"(\s*)local\s+(\w+)\s*=\s*[\w.]*GetSession\s*\(\s*\)\s*$", line)
        if not m:
            continue
        indent, var = len(m.group(1)), m.group(2)
        for j in range(i + 1, len(lines)):
            ln = lines[j]
            if ln.strip() == "":
                continue
            if len(ln) - len(ln.lstrip()) < indent or re.search(r"\b(local|for)\s+(\w+\s*,\s*)*" + var + r"\b", ln):
                break  # scope closed or the name now means something else
            for r in re.finditer(r"(?<![\w.])" + var + r"\.(\w+)\b(?!\s*=(?!=))", ln):
                out.append((j + 1, r.group(1)))
    return out


def check(files: dict[str, str]) -> list[str]:
    """files: name -> source (must include the bridge). Returns one message per bad reference."""
    bridge = files[BRIDGE_FILE]
    exports, fields = bridge_exports(bridge), session_fields_set(bridge)
    errors = []
    for name in sorted(files):
        if name == BRIDGE_FILE:
            continue
        for line, fn in bridge_refs(files[name]):
            if fn not in exports:
                errors.append(f"{name}:{line}: Bridge.{fn} is not defined in {BRIDGE_FILE}")
        for line, fld in session_reads(files[name]):
            if fld not in fields:
                errors.append(f"{name}:{line}: GetSession().{fld} is never set by {BRIDGE_FILE}")
    return errors


def negative_tests() -> None:
    bridge = (
        "local Bridge = module(...)\n"
        "local s = {}\n"
        "local Session = function()\n"
        "  s.tSession = s.tSession or {sPrivacy = \"friends\", tAvatars = {}}\n"
        "  return s.tSession\n"
        "end\n"
        "Bridge.Log = function(_s) end\n"
        "function Bridge.GetSession() return Session() end\n"
        "local Set = function() local tSession = Session(); tSession.sCode = \"x\" end\n"
    )
    good = (
        "local Bridge = require(\"PZ2Coop.Bridge\")\n"
        "Bridge.Log(\"Bridge.FakeFn() in a string is fine\") -- Bridge.FakeFn() in a comment too\n"
        "local t = Bridge.GetSession()\n"
        "print(t.sCode, t.sPrivacy, Bridge.GetSession().tAvatars)\n"
        "Bridge.GetSession().sNew = 1\n"
    )
    assert check({BRIDGE_FILE: bridge, "good.lua": good}) == [], check({BRIDGE_FILE: bridge, "good.lua": good})

    cases = {
        "missing fn": ("local Bridge = require(\"PZ2Coop.Bridge\")\nBridge.FakeFn()\n", "Bridge.FakeFn"),
        "missing fn via pcall alias": ("local bOk, B = pcall(require, \"PZ2Coop.Bridge\")\nB.FakeFn()\n", "Bridge.FakeFn"),
        "missing fn inline require": ("require(\"PZ2Coop.Bridge\").FakeFn()\n", "Bridge.FakeFn"),
        "missing fn colon call": ("local Bridge = require(\"PZ2Coop.Bridge\")\nBridge:FakeFn()\n", "Bridge.FakeFn"),
        "unknown field direct": ("local Bridge = require(\"PZ2Coop.Bridge\")\nprint(Bridge.GetSession().fakeField)\n",
                                 "GetSession().fakeField"),
        "unknown field via local": ("local Bridge = require(\"PZ2Coop.Bridge\")\nlocal f = function()\n"
                                    "  local tS = Bridge.GetSession()\n  return tS.fakeField\nend\n", "GetSession().fakeField"),
    }
    for label, (src, want) in cases.items():
        errs = check({BRIDGE_FILE: bridge, "bad.lua": src})
        assert len(errs) == 1 and want in errs[0], f"{label}: {errs}"

    # A reused local name in another scope is not a session read.
    scoped = ("local Bridge = require(\"PZ2Coop.Bridge\")\nlocal a = function()\n  local t = Bridge.GetSession()\n"
              "  return t.sCode\nend\nlocal b = function()\n  local t = {id = 1}\n  return t.id\nend\n"
              "local c = function()\n  local t = Bridge.GetSession()\n  for _, t in ipairs({}) do print(t.id) end\nend\n")
    assert check({BRIDGE_FILE: bridge, "scoped.lua": scoped}) == [], check({BRIDGE_FILE: bridge, "scoped.lua": scoped})


def main() -> int:
    negative_tests()
    files = {p.name: p.read_text(encoding="utf-8-sig") for p in sorted(MOD.glob("*.lua"))}
    n_refs = sum(len(bridge_refs(s)) for n, s in files.items() if n != BRIDGE_FILE)
    n_reads = sum(len(session_reads(s)) for n, s in files.items() if n != BRIDGE_FILE)
    errors = check(files)
    for e in errors:
        print("FAIL " + e)
    if errors or n_refs < 100:
        print(f"FAIL lua static refs: {len(errors)} bad of {n_refs} Bridge refs / {n_reads} session reads")
        return 1
    print(f"PASS lua static refs: {n_refs} Bridge refs, {n_reads} session reads, {len(files)} files, 6 negative + 2 clean cases")
    return 0


if __name__ == "__main__":
    sys.exit(main())
