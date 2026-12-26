"""Offline test for src/ovl_mod/pz2coop.parksync.lua (run: python tools/test_parksync.py).

Verifies:
  1) The first poll of a zoo only learns its prices and opening hours (nothing sent).
  2) A local change is sent once, with only the changed fields; a shop sends its position, goods and prices.
  3) A remote change applies (shop found by position and goods) and is never sent back.
  4) A strict guest's own change is undone and not sent.
  5) Invalid packets and shops nobody has change nothing; without a role nothing is sent.
  6) The host repeats the park settings while a friend is connected, a guest never does.
  7) That repeat, arriving before the next poll, does not swallow a change just made here; a new value still wins.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import test_opensync  # noqa: E402  (its harness: engine and Bridge stand-ins)

SOURCES = {
    "PZ2Coop.BuildSync": test_opensync.SOURCES["PZ2Coop.BuildSync"],
    "PZ2Coop.OpenSync": test_opensync.SOURCES["PZ2Coop.OpenSync"],
    "PZ2Coop.ParkSync": (ROOT / "src" / "ovl_mod" / "pz2coop.parksync.lua").read_text(encoding="utf-8"),
}

SETUP = r"""
ParkSync = require("PZ2Coop.ParkSync")
local Bridge = require("PZ2Coop.Bridge")
role, connected = "host", false
Bridge.GetRole = function() return role end
Bridge.IsPeerConnected = function() return connected end
prices = {a = 1500, c = 800, o = 480 / 1440, e = 1080 / 1440}
shops = {
  [31] = {x = 5, y = 0, z = 5, items = {{sItem = "Cola", nCost = 300, nDefaultCost = 300}, {sItem = "Water", nCost = 200, nDefaultCost = 200}}},
  [32] = {x = 5, y = 4, z = 5, items = {{sItem = "Burger", nCost = 700, nDefaultCost = 700}}},
}
local w = api.world.GetWorldAPIs()
local set = function(k) return function(_, v) prices[k] = v table.insert(sets, k .. "=" .. tostring(v)) end end
w.park.GetParkEntranceAdultTicketPrice = function() return prices.a end
w.park.GetParkEntranceChildTicketPrice = function() return prices.c end
w.park.GetOpeningClosingProps = function() return prices.o, prices.e end
w.park.SetParkEntranceAdultTicketPrice, w.park.SetParkEntranceChildTicketPrice = set("a"), set("c")
w.park.SetOpeningProp, w.park.SetClosingProp = set("o"), set("e")
w.facilities.GetAllShopEntityIDs = function() local t = {} for id in pairs(shops) do table.insert(t, id) end table.sort(t) return t end
w.facilities.GetShopInventoryEntityID = function(_, id) return id + 1000 end
w.facilities.GetShopInventory = function(_, id) return shops[id - 1000].items end
w.facilities.SetShopItemPrice = function(_, id, i, n)
  shops[id - 1000].items[i].nCost = n
  table.insert(sets, id .. "/" .. i .. "=" .. n)
end
local fnOld = w.transform.CalculateWorldTransform
w.transform.CalculateWorldTransform = function(_, id)
  local t = shops[id]
  if t == nil then return fnOld(_, id) end
  return {GetPos = function() return {GetX = function() return t.x end, GetY = function() return t.y end, GetZ = function() return t.z end} end}
end
"""

CHECKS = r"""
local function dump() return table.concat(log, "\n") end
local function tick(n, bSending)
  for _ = 1, n or 1 do BuildSync.Update(0.25, true) ParkSync.Update(0.25, bSending ~= false) end
end
local function remote(d) assert(ParkSync.OnPacket({nType = 0x30, tData = d}) == true, "packet not taken: " .. d.k) end

BuildSync.Install(function() end)
ParkSync.Install()
tick(8)
assert(#packets == 0, "the first poll must only learn:\n" .. dump())

-- 2) local changes
prices.a = 2000
tick(8)
assert(#packets == 1 and packets[1].d.k == "parkset" and packets[1].d.a == 2000 and packets[1].d.c == nil and
  packets[1].d.o == nil, "ticket price packet:\n" .. dump())
prices.o = 540 / 1440
tick(8)
assert(#packets == 2 and packets[2].d.o == 540 and packets[2].d.a == nil, "opening time packet")
shops[31].items[2].nCost = 250
tick(8)
local d = packets[3] and packets[3].d
assert(#packets == 3 and d.k == "shopprice" and d.x == 500 and d.y == 0 and d.z == 500 and d.s == "Cola" and
  d.p[1] == 300 and d.p[2] == 250, "shop packet:\n" .. dump())

-- 3) remote changes: applied, not sent back; the burger shop above the drinks shop is told apart
sets = {}
remote({k = "parkset", a = 1200, e = 1200})
remote({k = "shopprice", x = 510, y = 400, z = 495, s = "Burger", p = {650}})
tick(16)
assert(prices.a == 1200 and prices.c == 800 and math.floor(prices.e * 1440 + 0.5) == 1200, "remote park setting:\n" .. dump())
assert(shops[32].items[1].nCost == 650 and shops[31].items[1].nCost == 300, "remote shop price:\n" .. dump())
assert(#packets == 3, "a remote change was sent back:\n" .. dump())

-- a shop placed later: default prices are silent, a copied shop's own prices are sent
shops[33] = {x = 50, y = 0, z = 5, items = {{sItem = "Pizza", nCost = 900, nDefaultCost = 900}}}
tick(8)
assert(#packets == 3, "a new shop at default prices was sent")
shops[34] = {x = 60, y = 0, z = 5, items = {{sItem = "Pizza", nCost = 950, nDefaultCost = 900}}}
tick(8)
assert(#packets == 4 and packets[4].d.x == 6000 and packets[4].d.p[1] == 950, "a copied shop's prices were not sent")

-- 4) strict guest
strictGuest = true
prices.c = 1
shops[31].items[1].nCost = 1
tick(8)
assert(prices.c == 800 and shops[31].items[1].nCost == 300, "guest change not undone:\n" .. dump())
assert(#packets == 4, "guest change was sent")
strictGuest = false
tick(8)
assert(#packets == 4, "an undone guest change was sent later")

-- 5) invalid, unmatched, no role
sets = {}
remote({k = "parkset", a = -1})
remote({k = "parkset", a = 10.5})
remote({k = "parkset", a = 0 / 0})
remote({k = "parkset", o = "8"})
remote({k = "parkset", c = 10001})
remote({k = "shopprice", x = 500, y = 0, z = 500, s = "Cola", p = {"free", 1}})
remote({k = "shopprice", x = 500, y = 0, z = 500, s = "Cola", p = {}})
remote({k = "shopprice", x = 0.5, y = 0, z = 500, s = "Cola", p = {1, 1}})
remote({k = "shopprice", x = 500, y = 0, z = 500, s = "Cola", p = {1}})
remote({k = "shopprice", x = 90000, y = 0, z = 500, s = "Cola", p = {1, 1}})
assert(ParkSync.OnPacket({nType = 0x30, tData = {k = "parkopen", o = true}}) == false)
tick(40)
assert(#sets == 0, "an invalid or unmatched packet changed the zoo: " .. table.concat(sets, " "))
prices.a = 1300
tick(8, false)
tick(8)
assert(#packets == 4, "a change made without a role was sent")

-- 6) the host's repeat
connected = true
tick(130)
local tLast = packets[#packets].d
assert(#packets == 5 and tLast.k == "parkset" and tLast.a == 1300 and tLast.c == 800 and tLast.o == 540 and tLast.e == 1200,
  "host repeat: " .. #packets .. "\n" .. dump())
role = "client"
tick(130)
assert(#packets == 5, "a guest repeated the park settings")

-- 7) live 2026-12-26 (two PCs): the repeat landed 0.4 s after the guest's click and the click was lost
prices.a = 1700
remote({k = "parkset", a = 1300, c = 800, o = 540, e = 1200})
tick(1)
assert(prices.a == 1700, "the host's repeat overwrote a change made since the last poll")
tick(8)
assert(#packets == 6 and packets[6].d.a == 1700 and packets[6].d.c == nil, "the change was not sent:\n" .. dump())
prices.a = 1800
remote({k = "parkset", a = 1900})
tick(9)
assert(prices.a == 1900 and #packets == 6, "a new remote price must win over an unsent one")
return "ok: park sync"
"""


def main() -> int:
    lua = lupa.LuaRuntime()
    sources = lua.table()
    for name, text in SOURCES.items():
        sources[name] = text
    lua.globals().SOURCES = sources
    try:
        print(lua.execute(test_opensync.HARNESS + SETUP + CHECKS))
    except lupa.LuaError as error:
        print("FAIL:", error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
