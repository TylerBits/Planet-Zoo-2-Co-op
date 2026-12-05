"""Offline test for src/ovl_mod/pz2coop.opensync.lua (run: python tools/test_opensync.py).

Verifies:
  1) The first poll of a zoo only learns its states (nothing sent).
  2) A local park / spawn point toggle is sent once as 0x30 {k="parkopen"} / {k="spawnopen", x, y, z (cm)}.
  3) A remote toggle applies (spawn point found by position within 1 m) and is never sent back.
  4) A strict guest's own toggle is undone and not sent.
  5) Invalid packets and spawn points nobody has change nothing; without a role nothing is sent.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCES = {
    "PZ2Coop.BuildSync": (ROOT / "src" / "ovl_mod" / "pz2coop.buildsync.lua").read_text(encoding="utf-8"),
    "PZ2Coop.OpenSync": (ROOT / "src" / "ovl_mod" / "pz2coop.opensync.lua").read_text(encoding="utf-8"),
}

HARNESS = r"""
log, packets, sets = {}, {}, {}
parkOpen = true
spawns = {[7] = {open = true, x = 10, y = 0, z = 20}, [8] = {open = true, x = 60, y = 0, z = 20}}
local Vec = function(x, y, z) return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end} end
local tWorldAPIs = {
  park = {
    IsParkOpenForGuests = function() return parkOpen end,
    SetParkOpenForGuests = function(_, b) parkOpen = b table.insert(sets, "park=" .. tostring(b)) end,
    GetSpawnPoints = function() local t = {} for id in pairs(spawns) do table.insert(t, id) end return t end,
    IsSpawnPointOpen = function(_, id) return spawns[id].open end,
    SetSpawnPointOpen = function(_, id, b) spawns[id].open = b table.insert(sets, id .. "=" .. tostring(b)) end,
  },
  transform = {CalculateWorldTransform = function(_, id)
    local t = spawns[id]
    return {GetPos = function() return Vec(t.x, t.y, t.z) end}
  end},
  scenery_group = {TryGetBuildingGroupForPart = function() end, CalculateBuildingGroupAABB = function() end},
  placement = {GetPartResourceName = function() end},
  facilities = {GetAllHabitatsEntityIDs = function() return {} end},
  editors = {CreateUndoOperationsHierarchy = function() return {} end},
}
api = {
  world = {GetWorldAPIs = function() return tWorldAPIs end},
  undo = {
    PreviewChangeList = function() return {}, {} end, IsOperationComplete = function() return true end,
    CanCommitPreview = function() return true end, CommitPreview = function() return {} end,
    CancelPreview = function() return {} end, Checkpoint = function() end, ClearHistory = function() end,
    IsPreviewingChangeList = function() return false end, IsBusy = function() return false end,
  },
  messaging = setmetatable({RegisterReceiver = function() end, UnregisterReceiver = function() end},
    {__index = function(_, k) return k end}),
}
applying, strictGuest = false, false
local Bridge = {
  Log = function(s) table.insert(log, s) end,
  Flush = function() end,
  IsApplying = function() return applying end,
  BeginApply = function() applying = true end,
  EndApply = function() applying = false end,
  IsStrictGuest = function() return strictGuest end,
  GetPrefix = function() return "/run/PZ2Coop/" end,
  SendPacket = function(n, f, d)
    if applying then return false end -- as the real Bridge: nothing leaves while a remote edit applies
    table.insert(packets, {n = n, f = f, d = d})
    return true
  end,
}
local stubs = {
  Vector3 = {new = function(_, x, y, z) return {x=x,y=y,z=z} end},
  TransformQ = {},
  Quaternion = {},
  ["PZ2Coop.Bridge"] = Bridge,
  ["Editors.Scenery.SceneryEditHelper"] = {},
}
local loaded = {}
require = function(name)
  if stubs[name] then return stubs[name] end
  if loaded[name] then return loaded[name] end
  if SOURCES[name] then
    local mod
    local prev = module
    module = function() mod = {} return mod end
    load(SOURCES[name], name)()
    module = prev
    loaded[name] = mod
    return mod
  end
  error("module not stubbed: " .. name)
end
BuildSync = require("PZ2Coop.BuildSync")
OpenSync = require("PZ2Coop.OpenSync")
"""

CHECKS = r"""
local function dump() return table.concat(log, "\n") end
local function tick(n, bSending)
  for _ = 1, n or 1 do BuildSync.Update(0.25, true) OpenSync.Update(0.25, bSending ~= false) end
end

BuildSync.Install(function() end)
OpenSync.Install()
tick(8)
assert(#packets == 0, "the first poll must only learn the states:\n" .. dump())

-- 2) local toggles are sent once
parkOpen = false
spawns[7].open = false
tick(8)
assert(#packets == 2, "expected 2 packets, got " .. #packets .. ":\n" .. dump())
local tPark, tSpawn = packets[1].d, packets[2].d
assert(packets[1].n == 0x30 and tPark.k == "parkopen" and tPark.o == false, "park packet")
assert(tSpawn.k == "spawnopen" and tSpawn.x == 1000 and tSpawn.y == 0 and tSpawn.z == 2000 and tSpawn.o == false,
  "spawn packet")

-- 3) remote toggles apply by position and are not sent back
sets = {}
assert(OpenSync.OnPacket({nType = 0x30, tData = {k = "spawnopen", x = 6030, y = 0, z = 1970, o = false}}) == true)
assert(OpenSync.OnPacket({nType = 0x30, tData = {k = "parkopen", o = true}}) == true)
tick(12)
assert(spawns[8].open == false and spawns[7].open == false and parkOpen == true, "remote toggles not applied:\n" .. dump())
assert(#packets == 2, "a remote toggle was sent back:\n" .. dump())

-- 4) a strict guest's own toggle is undone, not sent
strictGuest = true
parkOpen = false
spawns[8].open = true
tick(8)
assert(parkOpen == true and spawns[8].open == false, "guest toggle not undone")
assert(#packets == 2, "guest toggle was sent")
strictGuest = false

-- 5) invalid packets, unknown spawn points, no role
sets = {}
assert(OpenSync.OnPacket({nType = 0x30, tData = {k = "parkopen", o = "no"}}) == true)
assert(OpenSync.OnPacket({nType = 0x30, tData = {k = "spawnopen", x = 1000.5, y = 0, z = 2000, o = true}}) == true)
assert(OpenSync.OnPacket({nType = 0x30, tData = {k = "spawnopen", x = 90000, y = 0, z = 2000, o = true}}) == true)
assert(OpenSync.OnPacket({nType = 0x30, tData = {k = "research", topic = "x", tier = 1}}) == false)
tick(12)
assert(#sets == 0, "an invalid or unmatched packet changed the zoo: " .. table.concat(sets, " "))
parkOpen = false
tick(8, false)
assert(#packets == 2, "sent without a role")
tick(8)
assert(#packets == 2, "a change made without a role was sent later")
return "ok: open sync"
"""


def main() -> int:
    lua = lupa.LuaRuntime()
    sources = lua.table()
    for name, text in SOURCES.items():
        sources[name] = text
    lua.globals().SOURCES = sources
    try:
        print(lua.execute(HARNESS + CHECKS))
    except lupa.LuaError as error:
        print("FAIL:", error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
