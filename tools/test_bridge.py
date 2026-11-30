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
-- A guest keeps the host's edits while the host's zoo loads and hands them to the new park's handler, in order.
local state = rawget(_G, "__PZ2CoopBridgeState")
local function pump(...)
  local tIn = {...}
  Bridge.Update = function() return tIn end
  Bridge.Pump(0.03)
end
local function packet(nType, tData) return {sKind = "packet", nType = nType, tData = tData or {}, sFile = nType == 3 and "save" or nil} end
local tOld, tNew = {}, {}
state.sRole = "client"
Bridge.SetHandler(function(m) table.insert(tOld, m) end)
pump(packet(0x20, {id = "before"}))
assert(#tOld == 1 and tOld[1].bReplay == nil, "live edit not delivered")
pump(packet(3), packet(0x20, {id = "a"}), packet(0x30, {k = "roster"}))
assert(#tOld == 3 and tOld[2].nType == 3 and tOld[3].nType == 0x30, "edit reached the zoo that is being replaced")
Bridge.SetHandler(nil)
pump(packet(0x21, {id = "b"}))
pump()
assert(#tNew == 0)
Bridge.SetHandler(function(m) table.insert(tNew, m) end)
pump(packet(0x20, {id = "c"}))
assert(#tNew == 3 and tNew[1].tData.id == "a" and tNew[2].tData.id == "b" and tNew[3].tData.id == "c", "edits lost or reordered")
assert(tNew[1].bReplay and tNew[2].bReplay and not tNew[3].bReplay, "replay mark wrong")
-- leaving drops what waits; the next session starts clean
pump(packet(3), packet(0x20, {id = "d"}))
pump({sKind = "event", tData = {event = "left"}})
Bridge.SetHandler(function(m) table.insert(tNew, m) end)
local nNew = #tNew
pump()
assert(#tNew == nNew, "edit of a left session replayed")
-- The host's own edits wait until its save has been sent.
state.sRole = "host"
state.tOutLines = {}
Bridge.HoldEdits()
Bridge.SendPacket(0x20, nil, {id = "h"})
Bridge.SendPacket(0x31, nil, {id = "pose"})
Bridge.SendPacket(2, "save.bin", {})
Bridge.ReleaseEdits()
local sOut = table.concat(state.tOutLines, "|")
local nPose, nSave, nEdit = string.find(sOut, "pose"), string.find(sOut, "save.bin"), string.find(sOut, '"h"')
assert(nPose and nSave and nEdit and nPose < nSave and nSave < nEdit, "edit did not follow the save: " .. sOut)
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
