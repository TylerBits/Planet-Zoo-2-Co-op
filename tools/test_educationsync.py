"""Offline test for src/ovl_mod/pz2coop.educationsync.lua (run: python tools/test_educationsync.py).

Verifies: first poll learns only; local board edit sent once by position; remote edit applies and is not echoed;
strict guest edit undone; invalid packets change nothing.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCES = {
    "PZ2Coop.BuildSync": (ROOT / "src" / "ovl_mod" / "pz2coop.buildsync.lua").read_text(encoding="utf-8"),
    "PZ2Coop.EducationSync": (ROOT / "src" / "ovl_mod" / "pz2coop.educationsync.lua").read_text(encoding="utf-8"),
}

HARNESS = r"""
log, packets, sets = {}, {}, {}
local Vec = function(x, y, z) return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end} end
boards = {[7] = {sp = "", un = true, ci = 0, x = 10, y = 0, z = 20, nType = 1}, [8] = {sp = "", un = true, ci = 0, x = 60, y = 0, z = 20, nType = 1}}
local tWorldAPIs = {
  education = {
    EducationSourceType_AudioGuide = 90, EducationSourceType_AnimalTalk = 91, EducationSourceType_RoamingTalk = 92,
    GetEducationSourceUIData = function() local t = {} for id, b in pairs(boards) do t[id] = {nType = b.nType} end return t end,
    GetEducationSourceData = function(_, id) local b = boards[id] return {sSpecies = b.sp ~= "" and b.sp or nil, bContentTypeUnset = b.un, nContentTypeIndex = b.ci} end,
    SetEducationSourceSpecies = function(_, id, sp) boards[id].sp = sp or "" table.insert(sets, id .. " sp=" .. tostring(sp)) end,
    SetEducationSourceContentTypeIndex = function(_, id, n) boards[id].ci = n boards[id].un = false table.insert(sets, id .. " ci=" .. n) end,
    UnsetEducationSourceContentType = function(_, id) boards[id].un = true table.insert(sets, id .. " unset") end,
  },
  transform = {CalculateWorldTransform = function(_, id)
    local t = boards[id]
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
EducationSync = require("PZ2Coop.EducationSync")
"""

CHECKS = r"""
local function dump() return table.concat(log, "\n") end
local function tick(n, bSending)
  for _ = 1, n or 1 do BuildSync.Update(0.25, true) EducationSync.Update(0.25, bSending ~= false) end
end

BuildSync.Install(function() end)
EducationSync.Install()
tick(8)
assert(#packets == 0, "the first poll must only learn the boards:\n" .. dump())

-- local edit sent once, by position
boards[7].sp, boards[7].un, boards[7].ci = "Lion", false, 3
tick(8)
assert(#packets == 1, "expected 1 packet, got " .. #packets .. ":\n" .. dump())
local d = packets[1].d
assert(packets[1].n == 0x30 and d.k == "edu" and d.x == 1000 and d.z == 2000 and d.sp == "Lion" and d.un == false and d.ci == 3, "edu packet")

-- remote edit applies by position, not echoed
sets = {}
assert(EducationSync.OnPacket({nType = 0x30, tData = {k = "edu", x = 6030, y = 0, z = 1970, sp = "Zebra", un = false, ci = 5}}) == true)
tick(12)
assert(boards[8].sp == "Zebra" and boards[8].ci == 5 and boards[8].un == false, "remote edit not applied:\n" .. dump())
assert(#packets == 1, "a remote edit was sent back:\n" .. dump())

-- strict guest edit undone
strictGuest = true
boards[8].sp = "Wolf"
tick(8)
assert(boards[8].sp == "Zebra" and #packets == 1, "guest edit not undone or was sent")
strictGuest = false

-- invalid packets, unknown board
sets = {}
assert(EducationSync.OnPacket({nType = 0x30, tData = {k = "edu", x = 1000.5, y = 0, z = 2000, sp = "x", un = false, ci = 1}}) == true)
assert(EducationSync.OnPacket({nType = 0x30, tData = {k = "edu", x = 90000, y = 0, z = 2000, sp = "x", un = false, ci = 1}}) == true)
assert(EducationSync.OnPacket({nType = 0x30, tData = {k = "parkopen", o = true}}) == false)
tick(12)
assert(#sets == 0, "an invalid or unmatched packet changed the zoo: " .. table.concat(sets, " "))
return "ok: education sync"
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
