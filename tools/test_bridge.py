"""Offline test for the Lua -> DLL ring writer in src/ovl_mod/pz2coop.bridge.lua (run: python tools/test_bridge.py).

A fake DLL reads the shared table. Checks that a batch larger than the 64 KB ring still arrives complete and in order.
Needs: pip install lupa.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.bridge.lua").read_text(encoding="utf-8")

HARNESS = r"""
local function esc(v) return '"' .. tostring(v) .. '"' end
api = {
  time = {GetTotalTimeUnscaled = function() return 1 end},
  json = {Stringify = function(t)
    local out = {}
    for k, v in pairs(t) do table.insert(out, esc(k) .. ":" .. esc(v)) end
    return true, "{" .. table.concat(out, ",") .. "}"
  end, Parse = function() return true, {} end},
}
local Bridge = {}
module = function() return Bridge end
assert(load(SOURCE, "bridge"))("PZ2Coop.Bridge")
assert(Bridge.Open())
local t = rawget(_G, "__PZ2CoopBridgeState").t
t[5] = 1 -- claimed by the DLL
local read = {}
local function dll()
  while t[10] < t[9] do
    local v = t[16 + 1 + t[10] % 8192]
    for _ = 1, 8 do
      local n = v % 256
      table.insert(read, string.char(n))
      v = (v - n) // 256
    end
    t[10] = t[10] + 1
  end
end
local N = 110
for i = 1, N do Bridge.SendCommand("diag", {msg = "L" .. i .. "." .. string.rep("x", 900)}) end
for _ = 1, 200 do Bridge.Update(0.03) dll() end
local text = table.concat(read)
local last = 0
for n in string.gmatch(text, "L(%d+)%.x") do
  assert(tonumber(n) == last + 1, "line " .. n .. " after " .. last)
  last = last + 1
end
assert(last == N, "only " .. last .. " of " .. N .. " lines reached the DLL")
assert(string.find(string.match(text, "^([^\n]*)\n"), "hello", 1, true), "hello is not the first line")
assert(string.sub(text, -1) == "\n", "stream does not end on a line")
Bridge.SendCommand("after")
for _ = 1, 5 do Bridge.Update(0.03) dll() end
assert(string.find(table.concat(read), '"after"', 1, true), "nothing sent after the big batch")
return "ok: " .. N .. " lines (" .. #text .. " bytes) through a 65536 byte ring"
"""


def main() -> int:
    lua = lupa.LuaRuntime()
    lua.globals().SOURCE = SOURCE
    try:
        print(lua.execute(HARNESS))
    except lupa.LuaError as error:
        print("FAIL:", error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
