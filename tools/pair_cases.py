#!/usr/bin/env python3
"""Cases of tools/pair_test.py. A case acts on one PC, measures on both and compares: it never trusts the acting side.

Each case is fn(t) with t.host / t.guest (.step(name, lua) -> value) and t.check(name, ok, detail). The Lua runs in the
game (pz2coop.at_pair.lua): it returns a value, or a function polled every frame until it returns one.
"""
from __future__ import annotations

import math

PART = "pl_waterbutt"
SAME_CM = 5  # positions travel rounded to 1 cm

PRELUDE = """
local global = _G
local api, require = global.api, global.require
local pcall, type, tostring, pairs, ipairs = global.pcall, global.type, global.tostring, global.pairs, global.ipairs
local math, string, table, coroutine = global.math, global.string, global.table, global.coroutine
local Bridge = require("PZ2Coop.Bridge")
local W = api.world.GetWorldAPIs()
-- The game writes a plain Lua list as {"1": ...}; only a marked one becomes a JSON array.
local List = function(t) return global.setmetatable(t, api.json.GetArrayMetatable()) end
"""

SESSION = PRELUDE + """
local tPlayers, nSelf = Bridge.GetPlayers()
local t = {}
for nSlot, p in pairs(tPlayers) do
  t[#t + 1] = nSlot .. ":" .. tostring(p.sRole)
end
table.sort(t)
return {role = Bridge.GetRole(), connected = Bridge.IsPeerConnected() == true, park = Bridge.IsSyncedPark(),
  players = table.concat(t, ","), self = nSelf}
"""

SPOT = PRELUDE + """
local H = require("PZ2Coop.AT_Helpers")
local v = W.CameraModeManager:GetPosYPRZoom()
local x, z = math.floor(v:GetX() + %(dx)d), math.floor(v:GetZ() + %(dz)d)
return {x = x, y = H.RaycastGroundY(x, z, 0), z = z}
"""

# The player's own edit through the active editor, as in at_build_queue.lua (StepOwn).
PLACE = PRELUDE + """
local BaseEditMode = require("Editors.Shared.BaseEditMode")
local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
local bAsked, bDone = false, false
return function(nT)
  if not bAsked then
    local mode = W.ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
    bAsked = mode ~= nil and mode:RequestUndoOperation(function(clh)
      local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, "%(part)s")
      mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(%(x)f, %(y)f, %(z)f)), {})
    end, true, function() bDone = true end) == true
  end
  if bDone then
    return true
  elseif nT > 20 then
    global.error(bAsked and "the editor never finished the part" or "the editor took no edit")
  end
end
"""

LIST = PRELUDE + """
local BuildSync = require("PZ2Coop.BuildSync")
local tOut, bCut
local co = coroutine.create(function()
  tOut, bCut = BuildSync.Yielding_ListNear(%(x)f * 100, %(y)f * 100, %(z)f * 100, 300)
end)
return function()
  local bOk, sErr = coroutine.resume(co)
  if not bOk then
    global.error(sErr)
  end
  if coroutine.status(co) == "dead" then
    if bCut then
      global.error("too many objects here to compare")
    end
    local t = List({})
    for _, o in ipairs(tOut) do
      t[#t + 1] = List({o.sName, math.floor(o.x + 0.5), math.floor(o.y + 0.5), math.floor(o.z + 0.5)})
    end
    return {n = #t, objects = t}
  end
end
"""

# Ctrl+Z / Ctrl+Y as in at_mirror_place.lua (RequestUndoRedo).
UNDO = PRELUDE + """
local MainHUD = require("Windows.MainHUD")
if global.rawget(MainHUD, "__PZ2CoopUndoHook") == nil then
  global.error("Ctrl+Z hook not installed")
end
MainHUD.RequestUndoRedo({ModeHelperComponentAPI = W.ModeHelperComponent}, %(undo)s)
return true
"""

GET_PRICE = PRELUDE + "return math.floor(W.park:GetParkEntranceAdultTicketPrice() + 0.5)\n"
SET_PRICE = PRELUDE + "W.park:SetParkEntranceAdultTicketPrice(%(price)d)\nreturn true\n"
KICK = PRELUDE + """
local tPlayers = Bridge.GetPlayers()
for nSlot, p in pairs(tPlayers) do
  if nSlot ~= 0 then
    Bridge.SendCommand("kick", {id = p.sId})
    return true
  end
end
global.error("no guest to kick")
"""
MAKE_BUILDER = PRELUDE + """
for nSlot, p in pairs((Bridge.GetPlayers())) do
  if nSlot ~= 0 then
    Bridge.SendCommand("set_role", {id = p.sId, role = "builder"})
    return true
  end
end
global.error("no guest in the room")
"""
LEAVE = PRELUDE + 'Bridge.SendCommand("leave")\nreturn true\n'


def objects_differ(a: dict, b: dict, tol: int = SAME_CM) -> str | None:
    """None when both lists hold the same objects at the same places, else the first difference."""
    left = list(b["objects"])
    if len(a["objects"]) != len(left):
        return f"{len(a['objects'])} objects here, {len(left)} there"
    for name, x, y, z in a["objects"]:
        hit = next((o for o in left if o[0].lower() == name.lower() and math.dist((x, y, z), o[1:]) <= tol), None)
        if hit is None:
            return f"{name or 'building'} at {x},{y},{z} cm has no match"
        left.remove(hit)
    return None


def session(t) -> None:
    """Both PCs stand in one room and agree who is in it; the guest may build."""
    t.host.step("builder", MAKE_BUILDER)

    def both():
        h, g = t.host.step("session", SESSION), t.guest.step("session", SESSION)
        ok = (h["role"] == "host" and g["role"] == "client" and h["connected"] and g["connected"] and h["park"] and
              g["park"] and h["players"] == g["players"] == "0:host,1:builder")
        return ok, f"host={h} guest={g}"

    t.check("session", *t.wait(both, 15))


def _part(t, name: str, me, friend, dx: int) -> None:
    spot = me.step("spot", SPOT % {"dx": dx, "dz": -40})

    def lists():
        return me.step("list", LIST % spot), friend.step("list", LIST % spot)

    before, before_f = lists()
    t.check(f"{name}_clear", before["n"] == before_f["n"] == 0, f"before: own={before['n']} friend={before_f['n']}")

    def same(count: int):
        def look():
            a, b = lists()
            diff = objects_differ(a, b)
            return a["n"] == b["n"] == count and diff is None, f"own={a} friend={b} diff={diff}"
        return look

    me.step("place", PLACE % {**spot, "part": PART})
    t.check(f"{name}_place", *t.wait(same(1), 20))
    me.step("undo", UNDO % {"undo": "true"})
    t.check(f"{name}_undo", *t.wait(same(0), 20))
    me.step("redo", UNDO % {"undo": "false"})
    t.check(f"{name}_redo", *t.wait(same(1), 20))
    me.step("undo", UNDO % {"undo": "true"})
    t.check(f"{name}_undo_again", *t.wait(same(0), 20))


def parts(t) -> None:
    """A part placed, undone and redone by either player stands (or not) at the same spot on both PCs."""
    _part(t, "part_host", t.host, t.guest, -60)
    _part(t, "part_guest", t.guest, t.host, -90)  # +60 has a building of the flat zoo


def prices(t) -> None:
    """The adult ticket price follows on both PCs, whoever changes it (SYNC-16)."""
    old = t.host.step("price", GET_PRICE)
    for name, me, friend, price in (("price_host", t.host, t.guest, old + 100), ("price_guest", t.guest, t.host, old + 200)):
        me.step("set_price", SET_PRICE % {"price": price})

        def same(me=me, friend=friend, price=price):
            a, b = me.step("price", GET_PRICE), friend.step("price", GET_PRICE)
            return a == b == price, f"own={a} friend={b} wanted={price}"

        t.check(name, *t.wait(same, 20))
        t.settle(3)  # and it stays: the other side must not put its old price back
        t.check(f"{name}_stays", *same())
    t.host.step("set_price", SET_PRICE % {"price": old})


def _gone(t, name: str) -> None:
    def alone():
        h, g = t.host.step("session", SESSION_ANYWHERE), t.guest.step("session", SESSION_ANYWHERE)
        return h["role"] == "host" and not h["connected"] and g["role"] == "none", f"host={h} guest={g}"
    t.check(name, *t.wait(alone, 30))


# At the main menu there is no zoo to ask, so no world API here.
SESSION_ANYWHERE = """
local Bridge = _G.require("PZ2Coop.Bridge")
return {role = Bridge.GetRole(), connected = Bridge.IsPeerConnected() == true}
"""


def rejoin(t) -> None:
    """The guest leaves, comes back, is kicked, and comes back again: same room, both agree each time."""
    for name, side, code in (("leave", t.guest, LEAVE), ("kick", t.host, KICK)):
        t.expect_loss()
        side.step(name, code)
        _gone(t, f"rejoin_{name}")
        t.settle(8)  # the guest is on its way to the main menu
        t.join()
        session(t)


# In this order: every case needs the guest in the room, and rejoin puts it back.
CASES = {"session": session, "parts": parts, "prices": prices, "rejoin": rejoin}
