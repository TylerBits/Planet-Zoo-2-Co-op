"""Offline smoke test for src/ovl_mod/pz2coop.regionsync.lua (run: python tools/test_regionsync.py).

Loads BuildSync + RegionSync in a stock Lua (lupa) with fake game APIs and drives one path edit and one
fence edit end to end: spatial change message -> settle -> query -> blueprint / fence data -> 0x22 packet,
then the same packets applied on the "friend's" side (shifted 50 m like solo mode): own content removed,
new content placed / rebuilt. Catches runtime errors the syntax check cannot. Needs: pip install lupa.
"""
import json
import pathlib
import re
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCES = {
    "PZ2Coop.BuildSync": (ROOT / "src" / "ovl_mod" / "pz2coop.buildsync.lua").read_text(encoding="utf-8"),
    "PZ2Coop.RegionSync": (ROOT / "src" / "ovl_mod" / "pz2coop.regionsync.lua").read_text(encoding="utf-8"),
    "PZ2Coop.RegionSync_Logic": (ROOT / "src" / "ovl_mod" / "pz2coop.regionsync_logic.lua").read_text(encoding="utf-8"),
}



def retail_flags(text: str) -> dict[str, int]:
    """spatial.Flag_* values as documented (verified in retail) in regionsync.lua; the fakes must use these.
    No fallback: a constant that cannot be parsed fails the test."""
    flags = {}
    for name in ("Flag_Path", "Flag_HabitatBoundary"):
        m = re.search(rf"\b{name} = (\d+)\b", text)
        if m is None:
            raise SystemExit(f"FAIL: {name} = <int> not found in pz2coop.regionsync.lua")
        flags[name] = int(m.group(1))
    return flags


FLAGS = retail_flags(SOURCES["PZ2Coop.RegionSync"])
assert FLAGS["Flag_Path"] == 1, f"Flag_Path parsed as {FLAGS['Flag_Path']}, retail is 1"
assert FLAGS["Flag_HabitatBoundary"] == 524288, f"Flag_HabitatBoundary parsed as {FLAGS['Flag_HabitatBoundary']}"

HARNESS = r"""
log, packets, calls = {}, {}, {}
local function call(name, ...) table.insert(calls, {name = name, args = {...}}) end
local function vec(x, y, z)
  return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end,
    PlusY = function(self, d) return vec(x, y + d, z) end}
end
FLAG_PATH, FLAG_FENCE = @FLAG_PATH@, @FLAG_FENCE@
-- world content: path chunks 11, 12 near x=10; a fence: posts 21, 22 joined by panel 31
local boxes = {[11] = {vec(9, 0, 0), vec(11, 0.2, 2)}, [12] = {vec(11, 0, 0), vec(13, 0.2, 2)},
  [13] = {vec(59, 0, 0), vec(61, 0.2, 2)}, [14] = {vec(61, 0, 0), vec(75, 0.2, 2)},
  -- 15: a short chunk just past the change box (x 9..13), inside the grown area
  [15] = {vec(13.8, 0, 0), vec(14.3, 0.2, 2)}, [21] = {vec(5, 0, 5), vec(5.2, 2, 5.2)}, [22] = {vec(9, 0, 5), vec(9.2, 2, 5.2)}, [31] = {vec(5, 0, 5), vec(9, 2, 5.2)},
  -- 131: where panel 31's box is moved for friend-side steps (queries only return hits inside their box)
  [131] = {vec(55, 0, 5), vec(59, 2, 5.2)}}
local box31Local = boxes[31]
local post21 = {data = {nEntityID = 21, vPos = vec(5.1, 0, 5.1), vDir = vec(1, 0, 0), nWorldHeight = 2, sBoundaryType = "Glass"}}
local post22 = {data = {nEntityID = 22, vPos = vec(9.1, 0, 5.1), vDir = vec(1, 0, 0), nWorldHeight = 2, sBoundaryType = "Glass"}}
local panel31 = {data = {nEntityID = 31, oStartControlPost = post21, oEndControlPost = post22,
  vBasePosStart = vec(5.1, 0, 5.1), vDirStart = vec(1, 0, 0), vBasePosEnd = vec(9.1, 0, 5.1), vDirEnd = vec(1, 0, 0),
  nWorldHeightStart = 2, nWorldHeightEnd = 2, nPanelMode = 1, sBoundaryType = "Glass", tSegmentData = {}}}
for _, o in ipairs({post21, post22, panel31}) do o.GetAllData = function(self) return self.data end end
local queryResult = {}
local tWorldAPIs = {
  spatial = {Flag_Path = FLAG_PATH, Flag_HabitatBoundary = FLAG_FENCE,
    CylinderQuery = function(_, b, t, r, flag)
      call("CylinderQuery", flag, b:GetX(), b:GetY(), t:GetY())
      local list = queryResult[flag] or {}
      if not filterCylinderY then return list end
      local y0, y1 = b:GetY(), t:GetY()
      local out = {}
      for _, e in ipairs(list) do
        local bx = boxes[e]
        if bx == nil or (bx[2]:GetY() >= y0 and bx[1]:GetY() <= y1) then
          table.insert(out, e)
        end
      end
      return out
    end,
    GetShapeAABB = function(_, e) if boxes[e] then return boxes[e][1], boxes[e][2] end end},
  -- path hits resolve to a parent that is NOT a chunk (as in retail): the raw hit must be used
  PlayerInteractionHandler = {HasParentEntityID = function() return false end,
    HasPlayerInteractionHandlerComponent = function(_, e) return not (e >= 11 and e <= 15) end},
  transform = {GetParent = function(_, e) return e + 1000 end},
  volumes = {GetVolumeIDFromEntityID = function(_, e) return (e >= 111 and e <= 115) and 1 or nil end,
    IsPool = function() return false end, IsEditableChunk = function() return true end},
  editors = {
    CreateMultiSelection = function()
      local ms = {list = {}, SelectionCategory_PathVolumeChunks = 7}
      ms.SetCanSelectPathVolumeChunks = function() end
      ms.GetSelectableAncestor = function(_, e) return e == 14 and 113 or (((e >= 11 and e <= 13) or e == 15) and e + 100 or nil) end
      ms.AddEntity = function(self, e) table.insert(self.list, e) end
      ms.CountCategory = function(self, c) return c == 7 and #self.list or 0 end
      ms.GetPathVolumeChunkEntity = function(self, i) return self.list[i] end
      return ms
    end,
    CreateUndoOperationsHierarchy = function()
      local cl = {bLimbo = false,
        AddControlPost = function(_, p) call("AddControlPost", p) end,
        AddPanel = function(_, p) call("AddPanel", p) end,
        RefreshAdjacentPosts = function() call("RefreshAdjacentPosts") end,
        RemoveRoof = function(_, id) call("RemoveRoof", id) end,
        IsLakesInLimboEnabled = function(self) return self.bLimbo end,
        SetLakesInLimboEnabled = function(self, b) self.bLimbo = b call("SetLakesInLimboEnabled", b) end}
      local h = {}
      h.SetBoundaryEditPreviewModeModifyVolumes = function(_, b) call("SetBoundaryEditPreviewModeModifyVolumes", b) end
      h.SetPerformTerrainModificationsModifyVolumes = function(_, b) call("SetPerformTerrainModificationsModifyVolumes", b) end
      for _, n in ipairs({
          "BeginVolumeModificationsBlock", "EndVolumeModificationsBlock", "SetCanCommitResultModifyVolumes",
          "AddBlueprintToCompositeObject"}) do
        h[n] = function() end
      end
      h.GetTerrainEditOperation = function() return {} end
      h.GetFullUndoChangeList = function() return {} end
      h.GetHabitatBoundaryChangeList = function() return cl end
      h.IsLoadedBlueprintReadyForEditing = function() return true end
      h.CreateCompositeObject = function() return {Destroy = function() end,
        SetCompositeOriginToOBBCentre = function() end,
        -- A loaded blueprint sits where it was saved (off the content centre, to tell the two apart).
        GetPosition = function() return vec(11.2, 0.4, 3) end,
        SetTransform = function(_, t) call("SetTransform", t) end} end
      return h
    end,
    SetTerrainActionOnMoveObject = function(_, _, nTa) call("SetTerrainActionOnMoveObject", nTa) end,
  },
  worldserialisation = {CreateSaveSelection = function()
    return {AddEntityID = function(_, e) call("AddEntityID", e) end} end},
  habitatboundary = {
    GetBoundaryObjectFromEntity = function(_, e)
      if e == 21 then return true, nil, post21 elseif e == 22 then return true, nil, post22
      elseif e == 31 then return true, panel31, nil
      -- roof nets: 41 belongs to a neighbour habitat (9) whose fences are not replaced, 42 to habitat 5
      elseif e == 41 then return true, nil, nil, nil, nil, 900 elseif e == 42 then return true, nil, nil, nil, nil, 901 end
      return false
    end,
    GetPanelsConnectedToControlPost = function(_, p) return {panel31} end,
    GetHabitatsFromBoundaryObject = function() if openFence then return {} end return {[5] = true} end,
    GetRoof = function() return nil end,
    GetRoofHabitat = function(_, r) return r == 900 and 9 or 5 end,
    GetBoundaryObjectsForHabitat = function(_, id)
      if id == 99 then return {} end -- step 17's premade habitat: its walls lie in the premade, none here
      if id == 88 then return {tPanels = {[panelWide] = true}} end -- step 18's 120 m wide premade habitat
      return {tPanels = {[panel31] = true}, tControlPosts = {[post21] = true, [post22] = true}, tAttachableProps = {}}
    end,
    CreateNewControlPost = function() local o = {} o.FillData = function(self, t) self.t = t end return o end,
    CreateNewPanel = function() local o = {} o.FillData = function(self, t) self.t = t end return o end,
    DeleteMultiSelection = function(_, sel, data) call("DeleteMultiSelection", sel, data) end,
    AddCashDeltaOperation = function() end,
    GetMinHeight = function() return 0.5 end,
    IsLakesInLimboEnabled = function() return true end,
    NewFlexiColourDataForBoundaryType = function(_, sHabitat, sType) return {habitat = sHabitat, type = sType} end,
  },
  gameterrain = {SetTerrainEditOpCollisionFlags = function() end, SetTerrainEditOpGridRenderingEnabled = function() end,
    AddHabitatBoundaryLakesInLimboToChangeList = function() call("AddHabitatBoundaryLakesInLimboToChangeList") end,
    CheckLakesMode_WhenTerrainCollisionEnabled = 2},
  scenery_group = {TryGetBuildingGroupForPart = function() end, CalculateBuildingGroupAABB = function() error("x") end},
  placement = {GetPartResourceName = function() end},
  habitat = {GetEntityIDFromHabitatID = function(_, id) return id * 100 end,
    GetHabitatIDFromEntityID = function(_, e) return e // 100 end},
  -- the active editor runs requested undo operations at once (editors.shared.baseeditmode.lua:155)
  ModeHelperComponent = {GetCurrentMode = function() return {
    HasRequestedChange = function() return false end,
    RequestUndoOperation = function(_, fn, _, post)
      call("RequestUndoOperation")
      fn(api.world.GetWorldAPIs().editors:CreateUndoOperationsHierarchy())
      if post then post() end
      return true
    end} end},
  -- habitats in the zoo (entity 500 = habitat 5, the fence above), there since the park loaded
  facilities = {GetAllHabitatsEntityIDs = function() return zooHabitats end},
}
zooHabitats = {500}
local token = {}
local receivers = {}
api = {
  world = {GetWorldAPIs = function() return tWorldAPIs end},
  json = {GetArrayMetatable = function() return {} end},
  undo = {PreviewChangeList = function() return token, token end, IsOperationComplete = function() return true end,
    CanCommitPreview = function() return true end, CommitPreview = function() call("CommitPreview") return token end,
    CancelPreview = function() return token end, Checkpoint = function() end, ClearHistory = function() end,
    GetCommitFailReasons = function() return {} end,
    IsPreviewingChangeList = function() return false end, IsBusy = function() return false end},
  messaging = setmetatable({RegisterReceiver = function(n, fn)
      receivers[n] = receivers[n] or {} table.insert(receivers[n], fn) end,
    UnregisterReceiver = function() end}, {__index = function(_, k) return k end}),
  game = {GetEnvironment = function() return {RequireInterface = function() return {
    SaveBlueprintToFile = function(_, f) call("SaveBlueprintToFile", f) return true end,
    LoadBlueprintFromFile = function(_, f) call("LoadBlueprintFromFile", f) return true end} end} end},
}
applying = false
PZ2COOP_TEST_FENCES = true
local Bridge = {
  Log = function(s) table.insert(log, s) end, Flush = function() end,
  IsApplying = function() return applying end,
  GetBase = function() return nil end,
  BeginApply = function() applying = true end, EndApply = function() applying = false end,
  GetPrefix = function() return "/run/PZ2Coop/" end,
  SendPacket = function(n, f, d) table.insert(packets, {n = n, f = f, d = d}) end,
}
local stubs = {
  Vector3 = {new = function(_, x, y, z) return vec(x, y, z) end},
  TransformQ = {Identity = {WithPos = function(_, v) return v end}},
  Quaternion = {},
  ["PZ2Coop.Bridge"] = Bridge,
  ["Editors.Scenery.SceneryEditHelper"] = {},
  ["Editors.Scenery.Utils.SceneryUtils"] = {StartDeletePathVolumeChunks = function(h, c, ms)
    call("StartDeletePathVolumeChunks", ms) end},
  ["Editors.Shared.BaseEditMode"] = {GetModeHelperEntity = function() return 1 end},
  ["Editors.HabitatBoundary.HabitatBoundaryEditMode"] = {NewBoundarySelection = function()
    return {tPanels = {}, tControlPosts = {}, tAttachableProps = {}, tRoofPillars = {}, tRoofs = {}} end},
}
local loaded = {}
require = function(name)
  if stubs[name] then return stubs[name] end
  if loaded[name] then return loaded[name] end
  if SOURCES[name] then
    local captured
    local prevModule = module -- a nested require (RegionSync -> RegionSync_Logic) must not steal this one
    module = function() captured = {} return captured end
    load(SOURCES[name], name)(name)
    module = prevModule
    loaded[name] = captured
    return captured
  end
  error("module not stubbed: " .. name)
end
local BuildSync = require("PZ2Coop.BuildSync")
local RegionSync = require("PZ2Coop.RegionSync")
"""

CHECKS = r"""
local function has(p) for _, l in ipairs(log) do if string.find(l, p, 1, true) then return true end end return false end
local function count(name) local n = 0 for _, c in ipairs(calls) do if c.name == name then n = n + 1 end end return n end
local function dump() return table.concat(log, "\n") end
local function tick(n) for _ = 1, n or 1 do BuildSync.Update(0.1, true) RegionSync.Update(0.1, true) end end
local function spatial(flags, x0, x1)
  for _, fn in ipairs(receivers.MsgType_SpatialVolumeChangedMessage) do
    fn({{sType = "SpatialDatabase", nFlags = flags, vAABBMin = vec(x0, 0, 0), vAABBMax = vec(x1, 1, 6)}})
  end
end
local function lastCall(name) local r = nil for _, c in ipairs(calls) do if c.name == name then r = c end end return r end
BuildSync.Install(function() end)
RegionSync.Install()
assert(has("spatial flags Path=" .. FLAG_PATH .. " HabitatBoundary=" .. FLAG_FENCE), dump())
tick(60) -- past the startup window

-- 1) local path edit: render-piece hits -> chunks via the selectable ancestor -> blueprint + packet
queryResult[FLAG_PATH] = {11, 12}
spatial(FLAG_PATH + 2, 9, 13)
receivers.MsgType_UndoRedoCompletedMessage[1]()  -- something settles
tick(12)
assert(#packets == 1, "path packet missing:\n" .. dump())
assert(has("found{ancestor=2}"), "chunks not found through the selectable ancestor:\n" .. dump())
local pp = packets[1]
assert(pp.n == 0x22 and pp.d.k == "path" and pp.d.n == 2 and pp.f ~= nil, "path packet wrong")
assert(pp.d.wp == 1, "path packet must ask to keep the saved position")
do
local L = _G.__PZ2CoopRegionSyncLogic
-- BLD-07: a packet's path terrain action is passed on only when it is a known volumes TerrainActionType (0-4)
assert(L.PathTerrainAction(1) == 1 and L.PathTerrainAction(4) == 4 and L.PathTerrainAction(0) == 0, "valid ta dropped")
assert(L.PathTerrainAction(5) == nil and L.PathTerrainAction(-1) == nil and L.PathTerrainAction(1.5) == nil and
  L.PathTerrainAction("1") == nil and L.PathTerrainAction(nil) == nil, "bad ta accepted")
-- BLD-07: the sender's ground under its path (tg) decodes onto the receiver's grid, shifted by the loopback ox
local g = L.GroundTarget({x0 = 1000, z0 = -200, nx = 3, nz = 2, c = {1, -25, 6, 40}}, 5000, 1)
assert(g ~= nil and g.x0 == 60 and g.z0 == -2 and g.tH[1] == false and g.tH[2] == true and g.tH[6] == false, "tg grid")
assert(L.GroundTargetY(g, 60.2, -2.3) == -0.25 and L.GroundTargetY(g, 62, -1) == 0.4, "tg height lookup")
assert(L.GroundTargetY(g, 61, -2) == nil and L.GroundTargetY(g, 59, -2) == nil and L.GroundTargetY(g, 63, -2) == nil,
  "tg must give no height off its cells")
for _, bad in ipairs({{x0 = 0, z0 = 0, nx = 3, nz = 2, c = {7, 0}}, {x0 = 0, z0 = 0, nx = 3, nz = 2, c = {1}},
    {x0 = 0, z0 = 0, nx = 3, nz = 2, c = {1, 0 / 0}}, {x0 = 0, z0 = 0, nx = 60, nz = 60, c = {1, 0}},
    {x0 = 0, z0 = 0, nx = 3, nz = 2, c = {}}, {x0 = "0", z0 = 0, nx = 3, nz = 2, c = {1, 0}}, "tg"}) do
  assert(L.GroundTarget(bad, 0, 1) == nil, "malformed tg accepted")
end
-- only the centre of a full 3 x 3 block keeps its target (edge cells spill past the path)
local gi = L.GroundTargetInterior(L.GroundTarget({x0 = 0, z0 = 0, nx = 3, nz = 3,
  c = {1, 0, 2, 0, 3, 0, 4, 0, 5, 10, 6, 0, 7, 0, 8, 0, 9, 0}}, 0, 1))
assert(gi.tH[5] == false and gi.tH[1] == true and gi.tH[4] == true and gi.tWant[4] == 0, "interior filter")
local gh = L.GroundTargetInterior(L.GroundTarget({x0 = 0, z0 = 0, nx = 3, nz = 3,
  c = {2, 0, 4, 0, 5, 10, 6, 0}}, 0, 1))
assert(gh.tH[5] == true, "cell with a missing neighbour kept")
end
assert(pp.d.cx == 1100 and pp.d.x0 == 850, "path content/region wrong " .. pp.d.cx .. " " .. pp.d.x0)
assert(lastCall("AddEntityID").args[1] == 112, "path blueprint must hold the chunk entities")
-- 1b) a chunk lying inside the grown area but off the change box is sent too: the receiver replaces every chunk
--     in the area, so one left out was deleted there and never came back (loop gaps, 2026-11-27)
calls = {}
queryResult[FLAG_PATH] = {11, 12, 15}
spatial(FLAG_PATH + 2, 9, 13)
receivers.MsgType_UndoRedoCompletedMessage[1]()
tick(12)
assert(#packets == 2 and packets[2].d.n == 3 and lastCall("AddEntityID").args[1] == 115,
  "chunk inside the grown area not sent: " .. dump())
table.remove(packets)

-- 2) local fence edit: the touched habitat (entity 500) is saved as a boundary blueprint, area covers it
calls = {}
queryResult[FLAG_FENCE] = {31}
boxes[31] = box31Local
spatial(FLAG_FENCE, 5, 9)
tick(20)
assert(#packets == 2, "fence packet missing:\n" .. dump())
local fp = packets[2]
assert(fp.d.k == "fence" and fp.d.n == 1 and fp.f ~= nil, "fence packet wrong:\n" .. dump())
assert(count("AddEntityID") == 1 and lastCall("AddEntityID").args[1] == 500, "habitat entity not saved")
assert(fp.d.cx == 710 and fp.d.cz == 510, "fence content centre wrong " .. fp.d.cx .. "," .. fp.d.cz)

-- 3) friend side, path: shifted 50 m, own chunks there removed, blueprint placed on the content centre
calls = {}
queryResult[FLAG_PATH] = {13}
pp.d.ox = 5000
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/" .. pp.f, tData = pp.d})
tick(30)
assert(count("StartDeletePathVolumeChunks") == 1 and count("LoadBlueprintFromFile") == 1 and count("CommitPreview") == 1,
  "path apply incomplete:\n" .. dump())
assert(math.abs(lastCall("SetTransform").args[1]:GetX() - 61.2) < 1e-9, "path not kept at its saved x = 11.2 + 50")
-- 3b) a friend chunk reaching far outside the area (hit 14 belongs to chunk 113) is kept, not deleted
calls = {}
queryResult[FLAG_PATH] = {13, 14}
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/" .. pp.f, tData = pp.d})
tick(30)
assert(count("StartDeletePathVolumeChunks") == 0 and has("kept 1 own chunk"), "chunk reaching outside the area was deleted:\n" .. dump())
-- 3c) right after a remote apply: an echo inside the applied area is dropped, but the player's own stroke
--     elsewhere is still sent (a global ignore window lost half a path circle)
calls = {}
queryResult[FLAG_PATH] = {13}
local nApplied = select(2, dump():gsub("remote path region", ""))
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/" .. pp.f, tData = pp.d})
for _ = 1, 30 do
  tick(1)
  if select(2, dump():gsub("remote path region", "")) > nApplied then break end
end
local nPackets = #packets
spatial(FLAG_PATH, 59, 61)
tick(5)
assert(#packets == nPackets, "echo of the applied area was sent back:\n" .. dump())
queryResult[FLAG_PATH] = {11, 12}
spatial(FLAG_PATH, 9, 13)
tick(20) -- unsettled changes wait c_nQuietUnsettled (1.5 s) before they are sent
assert(#packets == nPackets + 1, "own stroke right after a remote apply was dropped:\n" .. dump())

-- 4) friend side, fence: own fence demolished (first commit), habitat blueprint placed (second commit)
calls = {}
boxes[31] = boxes[131]
boxes[41], boxes[42] = boxes[131], boxes[131]
queryResult[FLAG_FENCE] = {31, 41, 42}
fp.d.ox = 5000
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/" .. fp.f, tData = fp.d})
tick(30)
queryResult[FLAG_FENCE] = {31}
-- only the net of the habitat being replaced is removed; a neighbour's net hit by the area query stays
-- (the solo mirror deleted the host's aviary net)
assert(count("RemoveRoof") == 1 and lastCall("RemoveRoof").args[1] == 5 and has("kept 1 roof"),
  "wrong roofs removed:\n" .. dump())
assert(count("DeleteMultiSelection") == 1 and count("LoadBlueprintFromFile") == 1 and count("CommitPreview") == 2,
  "fence apply incomplete:\n" .. dump())
assert(count("AddControlPost") == 0 and count("AddPanel") == 0, "fences must not be built by hand")
assert(math.abs(lastCall("SetTransform").args[1]:GetX() - 61.2) < 1e-9, "fence not kept at its saved x = 11.2 + 50 (BLD-23)")
-- a packet without wp (older sender) is still placed at its cx
fp.d.wp = nil
queryResult[FLAG_FENCE] = {31, 41, 42}
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/" .. fp.f, tData = fp.d})
tick(30)
queryResult[FLAG_FENCE] = {31}
assert(math.abs(lastCall("SetTransform").args[1]:GetX() - 57.1) < 1e-9, "fence blueprint not placed at x = 7.1 + 50")
-- 5) open fence (no habitat record): pieces sent with vanilla new-piece fields, rebuilt via prepared fence change list
--    with LakesInLimbo + unshifted unit direction vectors (regression test for 2026-11-12 hang!)
calls = {}
openFence = true
queryResult[FLAG_FENCE] = {31}
boxes[31] = box31Local
spatial(FLAG_FENCE, 5, 9)
tick(20)
local op = packets[#packets]
assert(op.d.k == "fence" and op.d.mode == "pieces" and #op.d.posts == 2 and #op.d.panels == 1, "open fence packet wrong:" .. dump())
local pk = op.d.panels[1]
assert(pk.s and pk.e and pk.s ~= pk.e and pk.f.nEntityID == nil and pk.v.vBasePosStart[1] == 5.1, "panel packing wrong")
calls = {}
boxes[31] = boxes[131]
op.d.ox = 5000
RegionSync.OnPacket({nType = 0x22, tData = op.d})
tick(30)
assert(count("SetBoundaryEditPreviewModeModifyVolumes") == 1, "missing boundary preview volume mode:\n" .. dump())
assert(count("SetLakesInLimboEnabled") == 1 and count("AddHabitatBoundaryLakesInLimboToChangeList") == 1,
  "missing LakesInLimbo handling:\n" .. dump())
assert(count("DeleteMultiSelection") == 1 and count("AddControlPost") == 2 and count("AddPanel") == 1 and count("CommitPreview") == 1,
  "open fence rebuild wrong: del=" .. count("DeleteMultiSelection") .. " posts=" .. count("AddControlPost") ..
  " panels=" .. count("AddPanel") .. " commits=" .. count("CommitPreview") .. " | " .. dump())
local postCall = lastCall("AddControlPost").args[1]
assert(math.abs(postCall.t.vDir:GetX() - 1.0) < 1e-6 and math.abs(postCall.t.vDir:GetZ()) < 1e-6,
  "regression: vDir was corrupted by loopback shift! got x=" .. tostring(postCall.t.vDir:GetX()))
local np = lastCall("AddPanel").args[1]
assert(np.t.oStartControlPost and np.t.oStartControlPost.t and np.t.vBasePosStart:GetX() == 55.1, "rebuilt panel wrong")
assert(math.abs(np.t.vDirStart:GetX() - 1.0) < 1e-6 and math.abs(np.t.vDirEnd:GetX() - 1.0) < 1e-6,
  "regression: panel vDirStart/vDirEnd corrupted by loopback shift! got " .. tostring(np.t.vDirStart:GetX()))
assert(np.t.tFlexiColours and np.t.tFlexiColours.habitat == "Standard", "Glass panel must use Standard flexi colours, got " .. tostring(np.t.tFlexiColours and np.t.tFlexiColours.habitat))
assert(fp.d.by0 == 0, "fence packet must carry exact base Y (by0), got " .. tostring(fp.d.by0))
-- 6) acrylic open fence uses Aquarium habitat type
calls = {}
post21.data.sBoundaryType, post22.data.sBoundaryType, panel31.data.sBoundaryType = "acrylic", "acrylic", "acrylic"
queryResult[FLAG_FENCE] = {31}
boxes[31] = box31Local
spatial(FLAG_FENCE, 5, 9)
tick(20)
local ap = packets[#packets]
ap.d.ox = 5000
boxes[31] = boxes[131]
RegionSync.OnPacket({nType = 0x22, tData = ap.d})
tick(30)
local anp = lastCall("AddPanel").args[1]
assert(anp.t.tFlexiColours and anp.t.tFlexiColours.habitat == "Aquarium", "acrylic panel must use Aquarium flexi colours")
-- 7) refused fence blueprint commit restores walls from backup so wall-type swap never leaves missing walls
openFence = false
post21.data.sBoundaryType, post22.data.sBoundaryType, panel31.data.sBoundaryType = "Glass", "Glass", "Glass"
calls = {}
local savedCanCommit = api.undo.CanCommitPreview
local nCommitCalls = 0
api.undo.CanCommitPreview = function()
  nCommitCalls = nCommitCalls + 1
  -- 1st commit = demolish existing walls (succeeds); 2nd & 3rd = new blueprint + no-placement retry (refused); 4th = backup restore (succeeds)
  return nCommitCalls == 1 or nCommitCalls >= 4
end
boxes[31] = boxes[131]
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/" .. fp.f, tData = fp.d})
tick(15)
api.undo.CanCommitPreview = savedCanCommit
assert(count("SaveBlueprintToFile") >= 1 and count("LoadBlueprintFromFile") >= 3 and count("CommitPreview") == 2,
  "fence backup restore failed: saves=" .. count("SaveBlueprintToFile") .. " loads=" .. count("LoadBlueprintFromFile") .. " commits=" .. count("CommitPreview") .. "\n" .. dump())
tick(40)
assert(count("LoadBlueprintFromFile") >= 4 and has("placed (removed"), "a refused fence is not tried again")
-- premade blueprint (sent whole as BuildSync k = "bp"): its fences/paths are not sent as regions
local nPk = #packets
local mo = {GetTransform = function() return {GetPosition = function() return vec(10, 0, 0) end,
  GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end}
BuildSync.NotePremadeCommit({blueprintID = 42}, mo)
queryResult[FLAG_PATH] = {11, 12}
boxes[31] = box31Local
spatial(FLAG_PATH, 9, 13)
spatial(FLAG_FENCE, 5, 9)
tick(40)
assert(#packets == nPk and has("premade blueprint sent whole, not sent as regions"),
  "premade pieces sent as regions:\n" .. dump())
spatial(FLAG_PATH, 9, 13) -- window over: edits are sent again
tick(25)
assert(#packets == nPk + 1 and packets[#packets].d.k == "path", "edit after the premade window not sent:\n" .. dump())
-- 8) BLD-08 regression: elevated path (y=27.21 m) above an unrelated lower ground chunk (y=0.38 m, dy=-2683 cm)
-- must NOT catch the lower chunk, must NOT climb +26.83 m, and must NOT ping-pong / re-emit a path packet.
local Logic = _G.__PZ2CoopRegionSyncLogic
assert(Logic.ShouldCorrectPathHeight(-2683, 15, false, 2721) == false, "BLD-08: sanity clamp must reject dy=-2683")
assert(Logic.ShouldCorrectPathHeight(-80, 15, false, 2721) == true, "BLD-08: sane dy=-80 must be allowed")
assert(Logic.ShouldCorrectPathHeight(-80, 15, true, 2721) == false, "BLD-08: reseat must never re-trigger")
calls = {}
local nPktBeforeElev = #packets
boxes[201] = {vec(135, 0.38, -165), vec(145, 0.60, -155)} -- pre-existing unrelated ground chunk 26.83 m below
boxes[202] = {vec(135, 27.21, -165), vec(145, 27.50, -155)} -- newly placed elevated path (appears on commit)
filterCylinderY = true
queryResult[FLAG_PATH] = {201}
local savedCommit = api.undo.CommitPreview
api.undo.CommitPreview = function()
  if onCommitSpawn then
    table.insert(queryResult[FLAG_PATH], onCommitSpawn)
    onCommitSpawn = nil
  end
  return savedCommit()
end
onCommitSpawn = 202
local elevPkt = {k = "path", n = 1, wp = 1, x0 = 13160, x1 = 17900, y0 = 2670, y1 = 4130, z0 = -17140, z1 = -12710,
  cx = 15500, cy = 2750, cz = -14900, by0 = 2721}
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/rx_elev.bin", tData = elevPkt})
tick(30)
filterCylinderY = false
assert(count("LoadBlueprintFromFile") == 1,
  "BLD-08: elevated path above lower ground chunk triggered runaway re-place (loads=" .. count("LoadBlueprintFromFile") .. "):\n" .. dump())
assert(RegionSync.TakeLastPathDy() == 0,
  "BLD-08: MeasurePathDy caught unrelated lower chunk instead of elevated path")
-- Even with an unfiltered query returning the lower chunk as "new", PathMeasureHitFits rejects it (outside +-3m Y).
calls = {}
boxes[203] = {vec(135, 0.38, -165), vec(145, 0.60, -155)}
queryResult[FLAG_PATH] = {}
onCommitSpawn = 203
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/rx_elev2.bin", tData = elevPkt})
tick(30)
assert(count("LoadBlueprintFromFile") == 1,
  "BLD-08: lower chunk outside +-3m band triggered re-place (loads=" .. count("LoadBlueprintFromFile") .. "):\n" .. dump())
-- Legitimate height correction (dy = -80 cm): re-places ONCE, and spatial change at the shifted Y (+80 cm) is ignored (zero echo).
calls = {}
nPktBeforeElev = #packets
boxes[204] = {vec(135, 26.41, -165), vec(145, 26.80, -155)} -- landed 80 cm low
queryResult[FLAG_PATH] = {}
onCommitSpawn = 204
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/rx_elev3.bin", tData = elevPkt})
tick(30)
api.undo.CommitPreview = savedCommit
assert(count("LoadBlueprintFromFile") == 2,
  "BLD-08: legitimate -80 cm offset should re-place once (loads=" .. count("LoadBlueprintFromFile") .. "):\n" .. dump())
-- Spatial event at the shifted Y (+80 cm above original y1=41.3 -> 42.1) must be ignored by expanded IgnoreArea.
receivers.MsgType_SpatialVolumeChangedMessage[1]({{sType = "SpatialDatabase", nFlags = FLAG_PATH,
  vAABBMin = vec(135, 41.5, -165), vAABBMax = vec(145, 42.2, -155)}})
tick(30)
assert(#packets == nPktBeforeElev, "BLD-08: reseated path echoed back as a new local path edit:\n" .. dump())
-- 9) PERF-01: RegionSync.OnSpatialChanged O(1) bitmask early-out before reading vAABBMin/vAABBMax
local nVecReads = 0
local trackedVec = function(x, y, z)
  return {
    GetX = function() nVecReads = nVecReads + 1 return x end,
    GetY = function() nVecReads = nVecReads + 1 return y end,
    GetZ = function() nVecReads = nVecReads + 1 return z end,
  }
end
local tNoise = {}
for i = 1, 200 do
  tNoise[i] = {sType = "SpatialDatabase", nFlags = 0x100, vAABBMin = trackedVec(i, 0, i), vAABBMax = trackedVec(i + 1, 1, i + 1)}
end
for _, fn in ipairs(receivers.MsgType_SpatialVolumeChangedMessage) do
  fn(tNoise)
end
assert(nVecReads == 0, "PERF-01: OnSpatialChanged read AABB vectors " .. nVecReads .. " times for non-path/non-fence SpatialDatabase messages")
-- 10) BLD-12: premade scenery set with embedded path chunks: no duplicate path packet on place,
--     but Ctrl+Z removes embedded path (and broadcasts) and Ctrl+Y restores it (and broadcasts).
for _ = 1, 15 do tick(1) end
local nPktPreSet0 = #packets
local moSet = {GetTransform = function() return {GetPosition = function() return vec(80, 0, 3) end,
  GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end}
boxes[11] = {vec(79, 0, 1), vec(83, 0.2, 5)}
queryResult[FLAG_PATH] = {}
BuildSync.NotePremadeCommit({blueprintID = 107}, moSet)
-- Premade creates embedded path chunk 11 while inside premade quiet window
queryResult[FLAG_PATH] = {11}
spatial(FLAG_PATH, 79, 83)
BuildSync.SendPremade()
tick(25)
-- Must NOT have sent a separate path packet on initial premade placement (premade travels whole as k="bp")
local nPathOnPlace = 0
for i = nPktPreSet0 + 1, #packets do
  if packets[i].n == 0x22 and packets[i].d.k == "path" then nPathOnPlace = nPathOnPlace + 1 end
end
assert(nPathOnPlace == 0, "BLD-12: premade embedded path sent duplicate path packet on initial place:\n" .. dump())
-- Now press Ctrl+Z -> must remove the embedded path locally AND broadcast path update (n = 0)
local nPktUndo0 = #packets
calls = {}
local savedUndoDel = api.undo.CommitPreview
api.undo.CommitPreview = function()
  queryResult[FLAG_PATH] = {}
  return savedUndoDel()
end
BuildSync.HandleUndoRedo(true)
tick(25)
api.undo.CommitPreview = savedUndoDel
local bSentUndoPath = false
for i = nPktUndo0 + 1, #packets do
  if packets[i].n == 0x22 and packets[i].d.k == "path" then bSentUndoPath = true end
end
assert(bSentUndoPath and count("StartDeletePathVolumeChunks") >= 1,
  "BLD-12: Ctrl+Z on premade scenery set did not undo/broadcast embedded path:\n" .. dump())
-- Press Ctrl+Y -> must restore the embedded path locally AND broadcast path update
local nPktRedo0 = #packets
calls = {}
local savedRedoAdd = api.undo.CommitPreview
api.undo.CommitPreview = function()
  queryResult[FLAG_PATH] = {11}
  return savedRedoAdd()
end
BuildSync.HandleUndoRedo(false)
tick(25)
api.undo.CommitPreview = savedRedoAdd
local bSentRedoPath = false
for i = nPktRedo0 + 1, #packets do
  if packets[i].n == 0x22 and packets[i].d.k == "path" then bSentRedoPath = true end
end
assert(bSentRedoPath and count("LoadBlueprintFromFile") >= 1,
  "BLD-12: Ctrl+Y on premade scenery set did not redo/broadcast embedded path:\n" .. dump())
-- 11) BLD-12: fast Ctrl+Z before c_nQuiet expires flushes pending path edit and undoes IT cleanly
for _ = 1, 15 do tick(1) end
queryResult[FLAG_PATH] = {11}
boxes[11] = {vec(9, 0, 1), vec(13, 0.2, 5)}
spatial(FLAG_PATH, 9, 13)
tick(1) -- only 0.1 s elapsed: STILL inside c_nQuiet (0.6 s), s.tAcc.path has NOT flushed yet!
local nFastUndoPkt0 = #packets
calls = {}
local savedFastDel = api.undo.CommitPreview
api.undo.CommitPreview = function()
  queryResult[FLAG_PATH] = {}
  return savedFastDel()
end
BuildSync.HandleUndoRedo(true)
tick(25)
api.undo.CommitPreview = savedFastDel
local bFastUndoSent = false
for i = nFastUndoPkt0 + 1, #packets do
  if packets[i].n == 0x22 and packets[i].d.k == "path" and packets[i].d.n == 0 then bFastUndoSent = true end
end
assert(bFastUndoSent, "BLD-12: fast Ctrl+Z while path was still in s.tAcc did not flush & undo that path:\n" .. dump())
-- 11b) BLD-17: redo clears the joined area of both states, so the file it restores must hold every chunk in there
do
  for _ = 1, 15 do tick(1) end
  local b11, b12, fnCan = boxes[11], boxes[12], BuildSync.CanNativeStep
  boxes[11] = {vec(309, 0, 1), vec(313, 0.2, 5)}
  boxes[12] = {vec(314, 0, 1), vec(319, 0.2, 5)}
  queryResult[FLAG_PATH] = {11, 12}
  BuildSync.CanNativeStep = function() return false end
  spatial(FLAG_PATH, 309, 319)
  tick(25)
  calls = {}
  spatial(FLAG_PATH, 309, 312) -- the player's next edit touches only the first chunk
  tick(25)
  local bNeighbour = false
  for _, c in ipairs(calls) do
    if c.name == "AddEntityID" and c.args[1] == 112 then bNeighbour = true end
  end
  BuildSync.CanNativeStep = fnCan
  boxes[11], boxes[12] = b11, b12
  assert(bNeighbour, "BLD-17: redo would clear the neighbour path chunk without having it saved:\n" .. dump())
end
-- 12) BLD-15a: sloped path move — adjacent re-tessellated lower seam chunk must NOT trigger CorrectPathHeight jump
do
  local L = _G.__PZ2CoopRegionSyncLogic
  assert(L.ConsistentPathDy(-85, 0, 15) == 0, "BLD-15: lower seam neighbor (dy0=-85, dy1=0) must return 0")
  assert(L.ConsistentPathDy(0, 85, 15) == 0, "BLD-15: upper seam neighbor (dy0=0, dy1=+85) must return 0")
  assert(L.ConsistentPathDy(-85, 60, 15) == 0, "BLD-15: opposite-sign seam drift must return 0")
  assert(L.ConsistentPathDy(-60, -55, 15) == -60, "BLD-15: uniform vertical shift must preserve dy0")
  assert(L.ConsistentPathDy(-80, nil, 15) == -80, "BLD-15: legacy packet without by1 must preserve dy0")
  local actions = L.PathRetryActions(2)
  assert(#actions == 2 and actions[1] == 3 and actions[2] == 0, "BLD-15: Tunnel(2) retry actions must be {3, 0}")
  assert(#L.PathRetryActions(3) == 1 and L.PathRetryActions(3)[1] == 0, "BLD-15: JoinPart(3) retry actions must be {0}")
  assert(#L.PathRetryActions(0) == 0, "BLD-15: None(0) has no further retries")
  assert(L.IsValidRegion({x0 = 0, y0 = 0, z0 = 0, x1 = 10, y1 = 5, z1 = 10}), "BLD-15: valid region rejected")
  assert(not L.IsValidRegion({x0 = 0, y0 = 0, z0 = 0, x1 = 0/0, y1 = 5, z1 = 10}), "BLD-15: NaN region accepted")
  local normR = L.RegionFromData({x0 = 500, x1 = 100, y0 = 300, y1 = 100, z0 = 200, z1 = -200})
  assert(normR.x0 == 1 and normR.x1 == 5 and normR.y0 == 1 and normR.y1 == 3 and normR.z0 == -2 and normR.z1 == 2,
    "BLD-15: inverted region bounds must normalize min<=max")
  -- Deduplicate chunk IDs in PlanPathChunks
  local selDup = L.PlanPathChunks({x0 = 0, y0 = 0, z0 = 0, x1 = 10, y1 = 5, z1 = 10}, nil, {111, 111},
    {[111] = {x0 = 1, y0 = 0, z0 = 1, x1 = 3, y1 = 1, z1 = 3}},
    {[111] = {x0 = 1, y0 = 0, z0 = 1, x1 = 3, y1 = 1, z1 = 3}}, function() return nil end)
  assert(#selDup == 1, "BLD-15: PlanPathChunks must deduplicate chunk IDs")
end
-- Live-harness sloped path move: packet carries by0=140, by1=1085; placed upper chunk lands at 1.40..10.85 while
-- re-tessellated lower seam chunk appears at 0.55..5.25 -> dy0=-85, dy1=0 -> NO bogus re-place!
for _ = 1, 15 do tick(1) end
calls = {}
boxes[210] = {vec(10, 1.40, 36), vec(14, 10.85, 56)} -- moved sloped chunks landed at exact height
boxes[211] = {vec(10, 0.55, 32), vec(14, 5.25, 36)}  -- lower seam chunk re-tessellated at joint
queryResult[FLAG_PATH] = {}
local savedCommit15 = api.undo.CommitPreview
api.undo.CommitPreview = function()
  queryResult[FLAG_PATH] = {210, 211}
  return savedCommit15()
end
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/rx_slope_move.bin", tData = {
  k = "path", n = 4, wp = 1, ta = 1,
  x0 = 950, x1 = 1450, y0 = 135, y1 = 1090, z0 = 3150, z1 = 5650,
  cx = 1200, cy = 610, cz = 4400, by0 = 140, by1 = 1085,
}})
tick(30)
api.undo.CommitPreview = savedCommit15
assert(count("LoadBlueprintFromFile") == 1,
  "BLD-15: sloped path move with re-tessellated lower seam chunk triggered bogus vertical re-place (loads=" ..
  count("LoadBlueprintFromFile") .. "):\n" .. dump())

-- 13) BLD-15b: commit refused with bMalformedPathPart,bMalformedPathPart_Tunnel retries with fallback terrain action
for _ = 1, 15 do tick(1) end
calls = {}
queryResult[FLAG_PATH] = {}
local nPathAttempt = 0
local savedCan15 = api.undo.CanCommitPreview
local savedReas15 = api.undo.GetCommitFailReasons
api.undo.CanCommitPreview = function()
  nPathAttempt = nPathAttempt + 1
  return nPathAttempt >= 2 -- 1st attempt (ta=2 Tunnel) refused; 2nd attempt (ta=3 PathJoinPartFlatten) succeeds
end
api.undo.GetCommitFailReasons = function()
  return {bGeneric = true, bMalformedPathPart = true, bMalformedPathPart_Tunnel = true}
end
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/rx_slope_retry.bin", tData = {
  k = "path", n = 2, wp = 1, ta = 2,
  x0 = 2000, x1 = 2600, y0 = 0, y1 = 600, z0 = 0, z1 = 600,
  cx = 2300, cy = 300, cz = 300, by0 = 0, by1 = 600,
}})
tick(30)
api.undo.CanCommitPreview = savedCan15
api.undo.GetCommitFailReasons = savedReas15
assert(nPathAttempt == 2 and count("CommitPreview") == 1,
  "BLD-15: bMalformedPathPart_Tunnel refusal did not retry with fallback terrain action (attempts=" ..
  nPathAttempt .. ", commits=" .. count("CommitPreview") .. "):\n" .. dump())
local tTaCalls = {}
for _, c in ipairs(calls) do
  if c.name == "SetTerrainActionOnMoveObject" then table.insert(tTaCalls, c.args[1]) end
end
assert(#tTaCalls == 2 and tTaCalls[1] == 2 and tTaCalls[2] == 3,
  "BLD-15: expected terrain action fallback 2 -> 3, got " .. table.concat(tTaCalls, ","))

-- 14) BLD-16a: Null barrier pack/unpack/apply (nMaxDurability=0, flexi=nil, bHabitatWall default, panel height clamp,
--     no forced SetPerformTerrainModificationsModifyVolumes(true))
do
  local L = _G.__PZ2CoopRegionSyncLogic
  assert(L.IsSafeBoundaryType("Null") and L.IsNullBoundaryType("Null") and L.IsNullBoundaryType("null"),
    "BLD-16: Null boundary type must be recognized")
  assert(not L.IsNullBoundaryType("Brick_Red"), "BLD-16: Brick_Red must not be Null")
  local tNullPkt = {
    k = "fence", mode = "pieces", n = 3, ox = 5000,
    x0 = 500, y0 = -100, z0 = 500, x1 = 1000, y1 = 300, z1 = 600,
    posts = {
      {f = {sBoundaryType = "Null", nWorldHeight = 0.1}, v = {vPos = {5.0, 0.0, 5.0}, vDir = {1, 0, 0}}},
      {f = {sBoundaryType = "Null", nWorldHeight = 0.1}, v = {vPos = {9.0, 0.0, 5.0}, vDir = {1, 0, 0}}},
    },
    panels = {
      {s = 1, e = 2, f = {sBoundaryType = "Null", nWorldHeightStart = 0.1, nWorldHeightEnd = 0.1, nPanelMode = 1,
        nMaxDurability = 0.0}, v = {vBasePosStart = {5.0, 0.0, 5.0}, vBasePosEnd = {9.0, 0.0, 5.0}}},
    },
  }
  assert(L.IsAllNullFence(tNullPkt), "BLD-16: IsAllNullFence must be true for Null-only pieces")
  for _ = 1, 15 do tick(1) end
  calls = {}
  queryResult[FLAG_FENCE] = {}
  local savedFlexi = tWorldAPIs.habitatboundary.NewFlexiColourDataForBoundaryType
  local nFlexiCalls = 0
  tWorldAPIs.habitatboundary.NewFlexiColourDataForBoundaryType = function()
    nFlexiCalls = nFlexiCalls + 1
    return nil
  end
  RegionSync.OnPacket({nType = 0x22, tData = tNullPkt})
  tick(25)
  tWorldAPIs.habitatboundary.NewFlexiColourDataForBoundaryType = savedFlexi
  assert(nFlexiCalls == 0, "BLD-16: Null barriers should skip NewFlexiColourDataForBoundaryType (calls=" .. nFlexiCalls .. ")")
  assert(count("AddControlPost") == 2 and count("AddPanel") == 1,
    "BLD-16: Null barrier did not add 2 posts + 1 panel:\n" .. dump())
  local pAdded = lastCall("AddPanel").args[1].t
  assert(pAdded.sBoundaryType == "Null" and pAdded.bHabitatWall == true,
    "BLD-16: Null panel must have sBoundaryType='Null' and bHabitatWall=true")
  assert(pAdded.nWorldHeightStart >= 0.5 and pAdded.nWorldHeightEnd >= 0.5,
    "BLD-16: Null panel heights must clamp above baseY + GetMinHeight()")
  local bForcedTerrain = false
  for _, c in ipairs(calls) do
    if c.name == "SetPerformTerrainModificationsModifyVolumes" and c.args[1] == true then
      bForcedTerrain = true
    end
  end
  assert(not bForcedTerrain, "BLD-16: Null barrier must not force SetPerformTerrainModificationsModifyVolumes(true)")
end

-- 15) BLD-16b: bDisruptsLakePlacement refusal on fence demolish (Job_ApplyFence) and pieces (Job_ApplyFencePieces)
--     must retry with forced LakesInLimbo and relaxed terrain modification flags!
for _ = 1, 15 do tick(1) end
calls = {}
openFence = false
boxes[31] = boxes[131]
queryResult[FLAG_FENCE] = {31}
local savedLimboEn = tWorldAPIs.habitatboundary.IsLakesInLimboEnabled
local savedCan16 = api.undo.CanCommitPreview
local savedReas16 = api.undo.GetCommitFailReasons
tWorldAPIs.habitatboundary.IsLakesInLimboEnabled = function() return false end
local nFenceAttempt = 0
api.undo.CanCommitPreview = function()
  nFenceAttempt = nFenceAttempt + 1
  if nFenceAttempt == 1 then return false end -- demolish refused with bDisruptsLakePlacement
  return true
end
api.undo.GetCommitFailReasons = function()
  return {bDisruptsLakePlacement = true, bGeneric = true}
end
RegionSync.OnPacket({nType = 0x22, sFile = "/run/PZ2Coop/rx_lake_fence.bin", tData = {
  k = "fence", n = 1, ox = 5000, x0 = 400, y0 = -100, z0 = 400, x1 = 1000, y1 = 300, z1 = 600,
  cx = 700, cy = 100, cz = 500, by0 = 0,
}})
tick(30)
tWorldAPIs.habitatboundary.IsLakesInLimboEnabled = savedLimboEn
api.undo.CanCommitPreview = savedCan16
api.undo.GetCommitFailReasons = savedReas16
boxes[31] = box31Local
assert(nFenceAttempt == 3 and count("AddHabitatBoundaryLakesInLimboToChangeList") >= 1 and count("CommitPreview") == 2,
  "BLD-16: Job_ApplyFence demolish refused with bDisruptsLakePlacement did not retry with forced LakesInLimbo (attempts=" ..
  nFenceAttempt .. ", limbo=" .. count("AddHabitatBoundaryLakesInLimboToChangeList") .. ", commits=" .. count("CommitPreview") .. "):\n" .. dump())

-- 16) BLD-19: a premade habitat's walls are not sent on place (the premade travels whole), but they join its undo
--     step: Ctrl+Z sends the walls' previous state, Ctrl+Y sends the saved walls back.
for _ = 1, 40 do tick(1) end
openFence = false
boxes[31] = box31Local
queryResult[FLAG_FENCE] = {31}
local function fencePackets(_n0)
  local t = {}
  for i = _n0 + 1, #packets do
    if packets[i].n == 0x22 and packets[i].d.k == "fence" then table.insert(t, packets[i]) end
  end
  return t
end
local nPk19 = #packets
BuildSync.NotePremadeCommit({blueprintID = 108}, {GetTransform = function() return {GetPosition = function() return vec(7, 0, 5) end,
  GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
spatial(FLAG_FENCE, 5, 9)
BuildSync.SendPremade()
for _ = 1, 60 do tick(1) end
assert(#fencePackets(nPk19) == 0, "BLD-19: premade walls sent as a region:\n" .. dump())
assert(has("journaled premade fence"), "BLD-19: premade walls not journaled for undo:\n" .. dump())
local nPkU19 = #packets
assert(BuildSync.HandleUndoRedo(true) == true, "BLD-19: undo not handled")
tick(25)
local tU19 = fencePackets(nPkU19)
local nPkR19 = #packets
assert(BuildSync.HandleUndoRedo(false) == true, "BLD-19: redo not handled")
tick(25)
do
  -- BLD-23: re-targeted by the centre of its box, an uneven aviary came back 1.1 m beside its place (live).
  local tKeep = fencePackets(nPkR19)
  assert(#tKeep == 1 and tKeep[1].d.wp == 1, "BLD-23: habitat fence must ask to keep the saved position")
end
local tR19 = fencePackets(nPkR19)
assert(#tU19 == 1 and #tR19 == 1 and tR19[1].d.n == 1 and tR19[1].f ~= nil and
  (tU19[1].d.n == 0 or tU19[1].f ~= tR19[1].f),
  "BLD-19: Ctrl+Z/Ctrl+Y of a premade habitat did not send its walls (undo " .. #tU19 .. ", redo " .. #tR19 .. "):\n" .. dump())

-- 16b) two PCs, 2026-12-26: the ground of a habitat stayed cut on the friend's PC after Ctrl+Z. The friend had removed
--      walls there before, that left an "unknown" state, and the premade's walls became an undo step of their own.
--      And what the player's own undo left behind is the "before" of the next edit, not the walls it removed.
do
  local function premade()
    BuildSync.NotePremadeCommit({blueprintID = 108}, {GetTransform = function() return {GetPosition = function() return vec(7, 0, 5) end,
      GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
    spatial(FLAG_FENCE, 5, 9)
    BuildSync.SendPremade()
    for _ = 1, 60 do tick(1) end
  end
  local function undone(_sWhat)
    local n0 = #packets
    assert(BuildSync.HandleUndoRedo(true) == true, _sWhat .. ": left to the game's own undo:\n" .. dump())
    tick(25)
    local t = fencePackets(n0)
    assert(#t == 1 and t[1].d.n == 0 and t[1].f == nil, _sWhat .. ": Ctrl+Z must leave the place empty (" .. #t ..
      " packets, n=" .. tostring(t[1] and t[1].d.n) .. ")")
  end
  BuildSync.HandleUndoRedo(true) -- step 16's habitat; what stood there before it is an earlier step's fence
  tick(25)
  local d = packets[#packets].d
  RegionSync.OnPacket({nType = 0x22, tData = {k = "fence", n = 0, x0 = d.x0, y0 = d.y0, z0 = d.z0, x1 = d.x1, y1 = d.y1, z1 = d.z1}})
  for _ = 1, 40 do tick(1) end
  premade()
  undone("habitat where the friend removed walls")
  premade()
  undone("second habitat on the same place")
end

-- 16c) two PCs, 2026-12-26: the friend's ready-made habitat arrives, and the player places one 140 m away a second later.
--      The late changes of the friend's walls went back to the friend as an own fence edit, and one box around both
--      became the player's undo step, so Ctrl+Z put the friend's removed walls back.
do
  for _ = 1, 60 do tick(1) end
  local n0 = #packets
  stubs["Editors.Blueprint.BlueprintPlacementMode"] = {_GetBlueprintFileFromDatabase = function() return "Blueprints/Hab.bp" end}
  require("Quaternion").FromYawPitchRoll = function() return {} end
  require("TransformQ").FromOrPos = function(_, v) return v end
  stubs["Editors.Scenery.Utils.SceneryUtils"] = {SetInitialBoundingBoxPlacement = function() end}
  BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {k = "bp", id = 42, x = 14700, y = 0, z = 500, yaw = 0, pitch = 0, roll = 0}})
  for _ = 1, 4 do tick(1) end
  assert(BuildSync.IsPremadeRemote() and BuildSync.IsPremadeQuiet(), "no remote premade window:\n" .. dump())
  BuildSync.NotePremadeCommit({blueprintID = 108}, {GetTransform = function() return {GetPosition = function() return vec(7, 0, 5) end,
    GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
  spatial(FLAG_FENCE, 5, 9)
  BuildSync.SendPremade()
  for _ = 1, 12 do tick(1) end
  spatial(FLAG_FENCE, 145, 149) -- the friend's roof net, late
  spatial(FLAG_FENCE, 5, 149) -- one box around both
  log = {}
  for _ = 1, 60 do tick(1) end
  assert(#fencePackets(n0) == 0, "the friend's walls were sent back:\n" .. dump())
  local nX1 = string.match(dump(), "journaled premade[%a ]* fence %([-%d.]+,[-%d.]+,[-%d.]+%)%-%(([-%d.]+),")
  assert(nX1 ~= nil and tonumber(nX1) < 100, "the undo step reaches to the friend's habitat (x1=" .. tostring(nX1) .. "):\n" .. dump())
end

-- 16d) two PCs, 2026-12-26: a second own habitat a second after the first: the first one's walls were never journaled,
--      and stayed standing on both PCs after Ctrl+Z.
do
  for _ = 1, 60 do tick(1) end
  log = {}
  local At = function(_x) return {GetTransform = function() return {GetPosition = function() return vec(_x, 0, 5) end,
    GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end} end
  BuildSync.NotePremadeCommit({blueprintID = 108}, At(7))
  spatial(FLAG_FENCE, 5, 9)
  BuildSync.SendPremade()
  for _ = 1, 4 do tick(1) end
  BuildSync.NotePremadeCommit({blueprintID = 108}, At(147))
  spatial(FLAG_FENCE, 145, 149)
  BuildSync.SendPremade()
  for _ = 1, 60 do tick(1) end
  local tX = {}
  for sX0, sX1 in string.gmatch(dump(), "journaled premade[%a ]* fence %(([-%d.]+),[-%d.]+,[-%d.]+%)%-%(([-%d.]+),") do
    table.insert(tX, {tonumber(sX0), tonumber(sX1)})
  end
  assert(#tX == 2 and tX[1][2] < 100, "the first habitat's walls are not in an undo step of their own:\n" .. dump())
end

-- 17) reports #10/#11: a premade aviary far away forms its habitat; the gate message arrives empty, so the fallback
--     scans the zoo's habitats. Habitat 5 was there since the park loaded and was never edited: it must not be sent
--     (retail sent every loaded habitat's walls as one 374-post pieces packet and froze the host).
for _ = 1, 40 do tick(1) end
queryResult[FLAG_FENCE] = {}
local nPk17 = #packets
zooHabitats = {500, 9900}
BuildSync.NotePremadeCommit({blueprintID = 11104}, {GetTransform = function() return {GetPosition = function() return vec(990, 0, 5) end,
  GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
for _, fn in ipairs(receivers.MsgType_HabitatGateCreatedMessage) do fn({}) end
BuildSync.SendPremade()
for _ = 1, 60 do tick(1) end
assert(#fencePackets(nPk17) == 0 and #packets == nPk17 + 1,
  "a habitat loaded with the zoo was sent when a premade's empty gate message arrived:\n" .. dump())

-- 18) BLD-21 (report #13): a 120 m wide premade habitat has walls outside the footprint guessed from its move object.
--     They were sent as the player's own fence edit, came back from the host and blocked the guest's Ctrl+Z.
for _, bWallsFirst in ipairs({true, false}) do
  for _ = 1, 60 do tick(1) end
  panelWide = {data = {nEntityID = 88, vBasePosStart = vec(1940, 0, 5), vBasePosEnd = vec(2060, 0, 5),
    nWorldHeightStart = 2, nWorldHeightEnd = 2, sBoundaryType = "Glass"}, GetAllData = function(self) return self.data end}
  queryResult[FLAG_FENCE] = {31}
  local nPk18 = #packets
  BuildSync.NotePremadeCommit({blueprintID = 55502}, {GetTransform = function() return {GetPosition = function() return vec(2000, 0, 5) end,
    GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
  if bWallsFirst then spatial(FLAG_FENCE, 1941, 1948) end
  for _, fn in ipairs(receivers.MsgType_HabitatBoundaryUpdatedMessage) do fn({{nHabitatEntityID = 8800}}) end
  if not bWallsFirst then spatial(FLAG_FENCE, 1941, 1948) end
  BuildSync.SendPremade()
  log = {}
  for _ = 1, 60 do tick(1) end
  assert(not has("fence change detected"), "BLD-21: far wall of a wide premade habitat taken for an own edit (walls first: " ..
    tostring(bWallsFirst) .. "):\n" .. dump())
  assert(#fencePackets(nPk18) == 0 and has("journaled premade fence"), "BLD-21: far wall not journaled with the premade:\n" .. dump())
end
-- A habitat elsewhere that reports a change meanwhile does not widen the footprint: an own wall there is still sent.
for _ = 1, 60 do tick(1) end
BuildSync.NotePremadeCommit({blueprintID = 55502}, {GetTransform = function() return {GetPosition = function() return vec(2200, 0, 5) end,
  GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
for _, fn in ipairs(receivers.MsgType_HabitatBoundaryUpdatedMessage) do fn({{nHabitatEntityID = 8800}}) end
assert(not BuildSync.InPremade(194100, 0, 194800, 600), "BLD-21: another habitat widened the premade footprint")

assert(not has("job failed") and not has("error"), dump())
return "ok: " .. BuildSync.Summary()
"""


SNAPSHOT = ROOT / "tools" / "fixtures" / "retail_path_snapshot.json"
SNAP_RE = re.compile(r"PZ2SNAP (area|hit|spatial|meta) (.*)$")


def import_snapshot(diag_log: pathlib.Path) -> dict:
    """Last complete PZ2SNAP block in diag.log (tools/eval_probes/dump_path_snapshot.lua) -> fixture dict."""
    block: list[tuple[str, list[str]]] = []
    done: list[tuple[str, list[str]]] | None = None
    for line in diag_log.read_text(encoding="utf-8", errors="replace").splitlines():
        m = SNAP_RE.search(line)
        if m is None:
            continue
        kind, rest = m.group(1), m.group(2).split()
        if kind == "area" and rest[0] == "ref":
            block = []
        block.append((kind, rest))
        if kind == "meta":
            done = block
    if done is None:
        raise SystemExit(f"FAIL: no complete PZ2SNAP block in {diag_log}")
    snap: dict = {"areas": {}, "hits": [], "spatial": []}
    for kind, rest in done:
        if kind == "area":
            snap["areas"][rest[0]] = [float(v) for v in rest[1:7]]
        elif kind == "hit":
            snap["hits"].append([int(rest[0]), None if rest[1] == "nil" else int(rest[1]), [float(v) for v in rest[2:8]]])
        elif kind == "spatial":
            snap["spatial"].append([int(rest[0]), [float(v) for v in rest[1:7]]])
        else:
            snap["expref"], snap["flag_path"] = int(rest[0]), int(rest[1])
            if (int(rest[2]), int(rest[3])) != (len(snap["hits"]), len(snap["spatial"])):
                raise SystemExit(f"FAIL: PZ2SNAP block incomplete (meta {rest[2:4]}, read {len(snap['hits'])} hits, "
                                 f"{len(snap['spatial'])} spatial): the bridge dropped lines")
    if snap["expref"] < 1 or not snap["hits"] or {"ref", "probe", "mirror"} - set(snap["areas"]):
        raise SystemExit("FAIL: PZ2SNAP block has no expref, hits or areas")
    return snap


# Retail geometry replayed through the pure logic exactly as QueryPathChunks feeds it (sender side).
REPLAY = r"""
local snap = SNAP
require = function() return nil end
load(LOGIC_SRC, "PZ2Coop.RegionSync_Logic")()
local L = _G.__PZ2CoopRegionSyncLogic
local function box(a) return {x0 = a[1], y0 = a[2], z0 = a[3], x1 = a[4], y1 = a[5], z1 = a[6]} end
local ref, probe, mirror = box(snap.areas.ref), box(snap.areas.probe), box(snap.areas.mirror)
local q = L.Expand(ref, 20) -- c_nWholeChunkM
local order, byChunk, whole = {}, {}, {}
for i = 1, #snap.hits do
  local h = snap.hits[i]
  local b = box(h[3])
  if h[2] ~= nil and L.Overlaps(b, q) then
    whole[h[2]] = L.BoxUnion(whole[h[2]], b)
    if L.Overlaps(b, ref) then
      if byChunk[h[2]] == nil then
        table.insert(order, h[2])
        byChunk[h[2]] = b
      else
        byChunk[h[2]] = L.BoxUnion(byChunk[h[2]], b)
      end
    end
  end
end
local sel, nAdded = L.PlanPathChunks(ref, nil, order, byChunk, whole, function() return nil end)
local nRef, nMirror = 0, 0
for _, c in ipairs(sel) do
  if L.Inside(whole[c], L.Expand(probe, 1)) then nRef = nRef + 1 end
  if L.Inside(whole[c], L.Expand(mirror, 1)) then nMirror = nMirror + 1 end
end
local nPathMsgs, rAcc = 0, nil
for i = 1, #snap.spatial do
  local m = snap.spatial[i]
  if L.HasFlag(m[1], snap.flag_path) then
    nPathMsgs = nPathMsgs + 1
    local a = m[2]
    local v = function(x, y, z) return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end} end
    rAcc = L.Grow(rAcc, v(a[1], a[2], a[3]), v(a[4], a[5], a[6]))
  end
end
return nRef, nMirror, #sel, nAdded, nPathMsgs, rAcc ~= nil
"""


def replay_snapshot() -> str:
    if not SNAPSHOT.is_file():
        return "replay SKIP (no tools/fixtures/retail_path_snapshot.json yet)"
    snap = json.loads(SNAPSHOT.read_text(encoding="utf-8"))
    lua = lupa.LuaRuntime()
    to_lua = lambda v: lua.table_from(*(to_lua(x) for x in v)) if isinstance(v, list) else (  # noqa: E731
        lua.table_from({k: to_lua(x) for k, x in v.items()}) if isinstance(v, dict) else v)
    lua.globals().SNAP = to_lua(snap)
    lua.globals().LOGIC_SRC = SOURCES["PZ2Coop.RegionSync_Logic"]
    n_ref, n_mirror, n_sel, n_added, n_path_msgs, acc_ok = lua.execute(REPLAY)
    exp = snap["expref"]
    assert n_ref == exp, f"retail replay: sender selects {n_ref} of the {exp} reference chunks ({n_sel} selected)"
    assert n_mirror == 0, f"retail replay: sender also selects {n_mirror} chunk(s) of the mirror copy"
    assert n_path_msgs > 0 and acc_ok, f"retail replay: {n_path_msgs} path-flag spatial messages, region={acc_ok}"
    return f"replay ok: {n_ref}/{exp} ref chunks, {n_added} added by area growth, {n_path_msgs} path msgs"


def main() -> int:
    if "--import-snapshot" in sys.argv:
        sys.path.insert(0, str(ROOT / "tools"))
        from extract_all_lua import find_game_dir
        game = find_game_dir()
        if game is None:
            raise SystemExit("FAIL: game not installed")
        snap = import_snapshot(pathlib.Path(game) / "Win64" / "ovldata" / "PZ2Coop" / "logs" / "diag.log")
        SNAPSHOT.parent.mkdir(parents=True, exist_ok=True)
        SNAPSHOT.write_text(json.dumps(snap, separators=(",", ":")) + "\n", encoding="utf-8")
        print(f"wrote {SNAPSHOT.relative_to(ROOT)}: {len(snap['hits'])} hits, {len(snap['spatial'])} spatial, "
              f"expref={snap['expref']}")
        return 0
    lua = lupa.LuaRuntime()
    sources = lua.table()
    for name, text in SOURCES.items():
        sources[name] = text
    lua.globals().SOURCES = sources
    try:
        harness = HARNESS.replace("@FLAG_PATH@", str(FLAGS["Flag_Path"])).replace(
            "@FLAG_FENCE@", str(FLAGS["Flag_HabitatBoundary"]))
        result = lua.execute(harness + CHECKS)
        replay = replay_snapshot()
    except (lupa.LuaError, AssertionError) as error:
        print("FAIL:", error)
        return 1
    print(f"{result} | {replay}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
