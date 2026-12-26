#!/usr/bin/env python3
"""Building cases of tools/pair_test.py: terrain and ready-made habitats. Importing this adds them to pair_cases.CASES."""
from __future__ import annotations

from pair_cases import CASES, PRELUDE, SPOT, UNDO

GROUND_CM = 5  # c_nGroundTolCm in pz2coop.at_mirror_place.lua
EDIT_CM = 30  # a real edit moves the ground at least this far

# Ground height in cm at 5 x 5 points, %(step)d m apart.
GROUND = PRELUDE + """
local H = require("PZ2Coop.AT_Helpers")
local t = List({})
for i = -2, 2 do
  for j = -2, 2 do
    t[#t + 1] = math.floor(H.RaycastGroundY(%(x)f + i * %(step)d, %(z)f + j * %(step)d, 0) * 100 + 0.5)
  end
end
return t
"""

# The player's brush stroke (a 1 m pit) as in at_mirror_place.lua (StrokeTerrainPit).
DIG = PRELUDE + """
local TerrainSync = require("PZ2Coop.TerrainSync")
local Vector3 = require("Vector3")
local tMode = {bMouseHeld = true}
local bCan, bDone
require("PZ2Coop.BuildSync").QueueJob(function()
  local undo = api.undo
  local gtp = TerrainSync.TestToolProxy(tMode)
  local clh = W.editors:CreateTerrainUndoOperationsHierarchy()
  local vDir, vPlane = Vector3:new(0, 1, 0), Vector3:new(%(x)f, %(y)f - 1, %(z)f)
  for i = -1, 1 do
    gtp:AddLowerToPlaneWithLakeSupportToChangeList(clh, nil, Vector3:new(%(x)f + i * 2, %(y)f, %(z)f), 5, 1, vDir, vPlane, 0)
  end
  local busy, preview = undo.PreviewChangeList(clh:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do
    coroutine.yield()
  end
  bCan = undo.CanCommitPreview(preview)
  while bCan == nil do
    coroutine.yield()
    bCan = undo.CanCommitPreview(preview)
  end
  local wait = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
  while not undo.IsOperationComplete(wait) do
    coroutine.yield()
  end
  tMode.bMouseHeld = false
  bDone = true
end)
return function(nT)
  if bDone then
    if not bCan then
      global.error("the game refused the stroke")
    end
    return true
  elseif nT > 20 then
    global.error("the stroke never finished")
  end
end
"""
RELEASE_TOOL = PRELUDE + 'require("PZ2Coop.TerrainSync").TestToolProxy(nil)\nreturn true\n'

# The player's own shape stamp, journaled by the stamp mode's hook, as in at_mirror_place.lua (RunStampUndo).
STAMP = PRELUDE + """
local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
local tq = TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(%(x)f, %(y)f, %(z)f))
local bDone
require("PZ2Coop.BuildSync").QueueJob(function()
  local undo = api.undo
  local clh = W.editors:CreateUndoOperationsHierarchy()
  clh:CreateTerrainShapeStamp("cube", Vector3:new(6, 4, 6), true, 0):SetTransform(tq, {})
  local busy, preview = undo.PreviewChangeList(clh:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) or undo.CanCommitPreview(preview) == nil do
    coroutine.yield()
  end
  local wait = undo.CommitPreview(preview)
  while not undo.IsOperationComplete(wait) do
    coroutine.yield()
  end
  undo.Checkpoint({sMode = "Terrain"})
  bDone = true
end)
return function(nT)
  if bDone then
    -- The second GetX is the vanilla method's (after the hook's own): it stops there, before its telemetry send.
    local nReads = 0
    local vSize = {GetY = function() return 4 end, GetZ = function() return 6 end}
    vSize.GetX = function()
      nReads = nReads + 1
      global.assert(nReads == 1, "stop before vanilla")
      return 6
    end
    pcall(require("Editors.Terrain.TerrainShapeStampMode").FeaturePlaced,
      {sShapeType = "cube", bFill = true, nWedgeAngle = 0, vSize = vSize, lastCommittedTransform = tq})
    return true
  elseif nT > 20 then
    global.error("the stamp never finished")
  end
end
"""

# Database name of each blueprint ID in a range, to find the ready-made habitats.
BLUEPRINTS = PRELUDE + """
local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
local t = {}
for i = %(first)d, %(last)d do
  local bOk, s = pcall(Mode._GetBlueprintFileFromDatabase, nil, i)
  if bOk and type(s) == "string" then
    t["i" .. i] = s
  end
end
return t
"""

# A ready-made habitat committed the way BlueprintPlacementMode does it, as in at_mirror_place.lua (CommitRotatedPremade).
HABITAT = PRELUDE + """
local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
local BuildSync = require("PZ2Coop.BuildSync")
local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
local sWhy, bDone
local Place = function()
  local undo = api.undo
  local sFile = Mode._GetBlueprintFileFromDatabase(nil, %(id)d)
  local h = W.editors:CreateUndoOperationsHierarchy()
  h:SetPerformTerrainModificationsModifyVolumes(false)
  local op = h:GetTerrainEditOperation()
  W.gameterrain:SetTerrainEditOpCollisionFlags(op, false, false, false, false, false, W.gameterrain.CheckLakesMode_Off or 0,
    false)
  W.gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
  local LSM = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
  if type(sFile) ~= "string" or not LSM:LoadBlueprintFromFile(sFile) then
    return "blueprint %(id)d does not load"
  end
  while not h:IsLoadedBlueprintReadyForEditing() do
    coroutine.yield()
  end
  local mo = h:CreateCompositeObject({})
  h:AddBlueprintToCompositeObject(mo)
  pcall(function()
    mo:DecayCompositeAlignmentType(mo:ContainsHabitatBoundary() and mo.CompositeAlignmentType_HabitatGate or
      mo.CompositeAlignmentType_ItemAligned)
  end)
  pcall(require("Editors.Scenery.Utils.SceneryUtils").SetInitialBoundingBoxPlacement, mo)
  mo:SetCompositeOriginToOBBCentre()
  pcall(function() mo:AlignCompositeRotation() end)
  local nY = %(y)f
  local vCtl, vCur = mo:GetControlPoint(Vector3:new(0, -1, 0)), mo:GetPosition()
  if vCtl ~= nil and vCur ~= nil then
    nY = nY + vCur:GetY() - vCtl:GetY()
  end
  -- With water in it the height snaps to the ground's own steps (BlueprintPlacementMode, bApplyVerticalSnapping).
  if h:GetLoadedBlueprintLakeCount() > 0 then
    local nStep = W.voxelterrain:GetVoxelSpanSizeInWorldUnits(W.voxelterrain:GetPrimaryVoxelTerrainEntityID())
    local nOffset = vCur:GetY() %% nStep
    nY = math.floor((nY - nOffset) / nStep + 0.5) * nStep + nOffset
  end
  local tq = TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(%(yaw)f, 0, 0)), Vector3:new(%(x)f, nY, %(z)f))
  mo:SetTransform(tq, {})
  local busy, preview = undo.PreviewChangeList(h:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do
    coroutine.yield()
  end
  pcall(function() h:SetCanCommitResultModifyVolumes(true) end)
  mo:SetTransform(tq, {})
  BuildSync.VanillaPlacementCommitStep(h, mo)
  local bCan = undo.CanCommitPreview(preview)
  while bCan == nil do
    coroutine.yield()
    bCan = undo.CanCommitPreview(preview)
  end
  local sRefused
  if bCan then
    BuildSync.NotePremadeCommit({blueprintID = %(id)d}, mo)
  else
    local t = {}
    for k, v in pairs(undo.GetCommitFailReasons(preview) or {}) do
      if v then t[#t + 1] = tostring(k) end
    end
    sRefused = "the game refused it: " .. table.concat(t, ",")
  end
  local wait = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
  while not undo.IsOperationComplete(wait) do
    coroutine.yield()
  end
  -- The water comes in changes of its own (SingleFeatureUndoablePlacementModeBase).
  for _, op in pairs(bCan and h:CreateAdditionalPostOpChangelists() or {}) do
    local exBusy, exPreview = undo.PreviewChangeList(op)
    while not undo.IsOperationComplete(exBusy) or undo.CanCommitPreview(exPreview) == nil do
      coroutine.yield()
    end
    local exWait = undo.CanCommitPreview(exPreview) and undo.CommitPreview(exPreview) or undo.CancelPreview(exPreview)
    while not undo.IsOperationComplete(exWait) do
      coroutine.yield()
    end
  end
  undo.Checkpoint({sMode = "PZ2CoopTest"})
  if bCan then
    BuildSync.SendPremade()
  end
  return sRefused
end
BuildSync.QueueJob(function()
  -- No pcall around the yields: the job runner reports an error in the log, and the time limit below fails the step.
  sWhy = Place()
  bDone = true
end)
return function(nT)
  if bDone then
    if sWhy ~= nil then
      global.error(sWhy)
    end
    return true
  elseif nT > 45 then
    global.error("the habitat never finished")
  end
end
"""

# What stands around a point: scenery and buildings, distinct walls by kind, lakes, all within %(r)d m.
AREA = PRELUDE + """
local BuildSync = require("PZ2Coop.BuildSync")
local Vector3 = require("Vector3")
local tOut, bCut
local co = coroutine.create(function()
  tOut, bCut = BuildSync.Yielding_ListNear(%(x)f * 100, %(y)f * 100, %(z)f * 100, %(r)d * 100)
end)
local Walls = function()
  local tSeen, tN = {}, {posts = 0, panels = 0, other = 0}
  for _, e in ipairs(W.spatial:SphereQuery(Vector3:new(%(x)f, %(y)f, %(z)f), %(r)d, W.spatial.Flag_HabitatBoundary, 0, 8000) or {}) do
    local bUp, nUp = pcall(BuildSync.ParentOf, e)
    local nOwner, sKind = e, "other"
    for _, nTry in ipairs({bUp and nUp or e, e}) do
      local bOk, panel, post = pcall(function() return W.habitatboundary:GetBoundaryObjectFromEntity(nTry) end)
      if bOk and sKind == "other" and (panel ~= nil or post ~= nil) then
        nOwner, sKind = nTry, panel ~= nil and "panels" or "posts"
      end
    end
    if not tSeen[nOwner] then
      tSeen[nOwner] = true
      tN[sKind] = tN[sKind] + 1
    end
  end
  return tN
end
return function()
  local bOk, sErr = coroutine.resume(co)
  if not bOk then
    global.error(sErr)
  end
  if coroutine.status(co) == "dead" then
    if bCut then
      global.error("too many objects here to compare")
    end
    -- The full list is too long for one log line: names with counts, and the sum of the places.
    local tNames, nX, nY, nZ = {}, 0, 0, 0
    for _, o in ipairs(tOut) do
      local s = string.lower(o.sName)
      tNames[s] = (tNames[s] or 0) + 1
      nX, nY, nZ = nX + o.x, nY + o.y, nZ + o.z
    end
    local n = math.max(1, #tOut)
    local tWalls = Walls()
    return {n = #tOut, names = tNames, centre = List({math.floor(nX / n + 0.5), math.floor(nY / n + 0.5), math.floor(nZ / n + 0.5)}),
      posts = tWalls.posts, panels = tWalls.panels, lakes = #(W.gameterrain:GetAllLakes() or {}),
      idle = BuildSync.IsIdle() == true}
  end
end
"""


def off(a: list, b: list) -> int:
    """The largest height difference between two ground grids, in cm."""
    return max(abs(p - q) for p, q in zip(a, b, strict=True))


def _ground(t, name: str, me, friend, dx: int, code: str) -> None:
    spot = {**me.step("spot", SPOT % {"dx": dx, "dz": -40}), "step": 3}

    def grids():
        return me.step("ground", GROUND % spot), friend.step("ground", GROUND % spot)

    flat, flat_f = grids()
    t.check(f"{name}_same_before", off(flat, flat_f) <= GROUND_CM, f"differ by {off(flat, flat_f)} cm")
    me.step("edit", code % spot)

    def edited():
        a, b = grids()
        ok = off(a, flat) >= EDIT_CM and off(b, flat_f) >= EDIT_CM and off(a, b) <= GROUND_CM
        return ok, f"own moved {off(a, flat)} cm, friend {off(b, flat_f)} cm, differ by {off(a, b)} cm"

    t.check(name, *t.wait(edited, 20))
    t.settle(2)
    shape, _ = grids()

    def back_to(want: list):
        def look():
            a, b = grids()
            return max(off(a, want), off(b, want)) <= GROUND_CM, f"own off by {off(a, want)} cm, friend by {off(b, want)} cm"
        return look

    for what, undo, want in (("undo", "true", flat), ("redo", "false", shape), ("undo_again", "true", flat)):
        me.step(what.split("_")[0], UNDO % {"undo": undo})
        t.check(f"{name}_{what}", *t.wait(back_to(want), 20))
        t.settle(1)
    me.step("release", RELEASE_TOOL)


# A path the player drew: the solo plan's saved path stands in for the stroke (at_mirror_place.lua, StartMPCase "path").
PATH = PRELUDE + """
-- at z %(z)f
local RegionSync, BuildSync = require("PZ2Coop.RegionSync"), require("PZ2Coop.BuildSync")
local Cm = function(v) return math.floor(v * 100 + 0.5) end
local x, y, z = Cm(%(x)f), Cm(%(y)f), Cm(%(z)f)
RegionSync.TakeLastPathDy()
global.rawset(global, "PZ2COOP_TEST_KEEP_UNDO", true)
RegionSync.OnPacket({nType = 0x22, sFile = Bridge.GetPrefix() .. "test_path.bin", tData = {k = "path", n = 1,
  cx = x, cy = y + 50, cz = z, by0 = y, bReseat = true, ta = 3, x0 = x - 1500, y0 = y - 300, z0 = z - 1500,
  x1 = x + 1500, y1 = y + 600, z1 = z + 1500}})
local nDone
return function(nT)
  if nDone == nil and RegionSync.TakeLastPathDy() ~= nil then
    nDone = nT
  end
  if nDone ~= nil and nT > nDone + 1 then
    global.rawset(global, "PZ2COOP_TEST_KEEP_UNDO", nil)
    RegionSync.TestSendPath({x0 = %(x)f - 15, y0 = %(y)f - 3, z0 = %(z)f - 15, x1 = %(x)f + 15, y1 = %(y)f + 6,
      z1 = %(z)f + 15})
    return true
  elseif nT > 20 then
    global.rawset(global, "PZ2COOP_TEST_KEEP_UNDO", nil)
    global.error("the path never landed (is test_path.bin in the game folder?)")
  end
end
"""
# Path pieces and their lowest height per 4 m square; a gap or a path on another height shows as a different square.
PATHS = PRELUDE + """
-- at z %(z)f
local RegionSync = require("PZ2Coop.RegionSync")
local t, n = {}, 0
for i = -5, 4 do
  for j = -5, 4 do
    local x, z = %(x)f + i * 4, %(z)f + j * 4
    local nBottom, nHits = RegionSync.TestPathBottom({x0 = x, x1 = x + 4, z0 = z, z1 = z + 4, y0 = %(y)f - 5, y1 = %(y)f + 8})
    if nHits > 0 then
      n = n + 1
      t[i .. "," .. j] = nBottom
    end
  end
end
return {n = n, squares = t, idle = require("PZ2Coop.BuildSync").IsIdle() == true}
"""

# A pit on this PC only (the remote route, not journaled), so both players have one before the lake.
PIT = PRELUDE + """
local Cm = function(v) return math.floor(v * 100 + 0.5) end
local tDabs = {}
for i = 1, 4 do
  tDabs[i] = {op = "chisel", x = Cm(%(x)f), y = Cm(%(y)f - 3), z = Cm(%(z)f), sz = 500, int = 1000, dx = 0, dy = 1000,
    dz = 0, ox0 = Cm(%(x)f), oy0 = Cm(%(y)f - 3), oz0 = Cm(%(z)f)}
end
require("PZ2Coop.TerrainSync").OnPacket({nType = 0x23, tData = {k = "terrain", dabs = List(tDabs)}})
return true
"""
# The player's own lake as TerrainEditMode.AsyncCreateLake makes it (at_build_water.lua, FillOwnLake).
LAKE = PRELUDE + """
-- at z %(z)f
local Vector3 = require("Vector3")
local gt, undo = W.gameterrain, api.undo
local sWhy, bDone
require("PZ2Coop.BuildSync").QueueJob(function()
  gt:PreviewLakeAddition(Vector3:new(%(x)f, %(y)f - 2.5, %(z)f), "Lake", "CalmWaterSurface", "CalmWaterUnderside", 1.0,
    nil, nil, nil)
  while not gt:IsPreviewLakeAdditionDone() do
    coroutine.yield()
  end
  local cl = gt:IsPreviewLakeAdditionCommitableInTheory() and gt:CreateLakeAddOperationFromLakePreview(false) or nil
  if cl == nil then
    sWhy = "the game offers no lake here"
  else
    local busy, preview = undo.PreviewChangeList(cl)
    while not undo.IsOperationComplete(busy) or undo.CanCommitPreview(preview) == nil do
      coroutine.yield()
    end
    local bCan = undo.CanCommitPreview(preview) and gt:IsPreviewLakeAdditionCommitableInPractice() == true
    local wait = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
    while not undo.IsOperationComplete(wait) do
      coroutine.yield()
    end
    undo.Checkpoint({sMode = "PZ2CoopTest"})
    sWhy = not bCan and "the game refused the lake" or nil
  end
  pcall(function() gt:ResetPreviewLakeAddition() end)
  bDone = true
end)
return function(nT)
  if bDone then
    if sWhy ~= nil then
      global.error(sWhy)
    end
    return true
  elseif nT > 20 then
    global.error("the lake never finished")
  end
end
"""
LAKES = PRELUDE + """
-- at z %(z)f
local Vector3 = require("Vector3")
local n = 0
for _ in ipairs(W.gameterrain:FindLakesWithSphereCheck(Vector3:new(%(x)f, %(y)f - 1.5, %(z)f), 6) or {}) do
  n = n + 1
end
return n
"""


def paths(t) -> None:
    """Three paths side by side, undone and redone by either player: the same squares, no gaps (BLD-17)."""
    for name, me, friend, dz in (("host", t.host, t.guest, 20), ("guest", t.guest, t.host, 20)):
        spots = [me.step("spot", SPOT % {"dx": -10, "dz": dz + i * 44}) for i in range(3)]

        def look(want: list, me=me, friend=friend, spots=spots):
            def same():
                for i, spot in enumerate(spots):
                    a, b = me.step("paths", PATHS % spot), friend.step("paths", PATHS % spot)
                    shift = max((abs(a["squares"].get(k, 9999) - b["squares"].get(k, -9999))
                                 for k in {*a["squares"], *b["squares"]}), default=0) if a["n"] and b["n"] else 0
                    if (a["n"] > 0) != want[i] or a["n"] != b["n"] or shift > 5:
                        return False, f"path {i + 1}: {a['n']} squares here, {b['n']} there, up to {shift} cm apart, wanted {want[i]}"
                return True, f"all {len(spots)} the same, last: {a['n']} squares"
            return same

        t.check(f"paths_{name}_empty_before", *look([False] * 3)())
        for i, spot in enumerate(spots):
            me.step("path", PATH % spot)
            t.check(f"paths_{name}_draw_{i + 1}", *t.wait(look([k <= i for k in range(3)]), 30))
        for what, undo, last in (("undo", "true", False), ("redo", "false", True), ("undo_again", "true", False)):
            for _ in spots:
                me.step(what.split("_")[0], UNDO % {"undo": undo})
                t.settle(1)
            t.check(f"paths_{name}_{what}", *t.wait(look([last] * 3), 40))


def lakes(t) -> None:
    """A lake filled into a pit both players have, undone and redone by either player (WTR-01)."""
    for name, me, friend, dz in (("host", t.host, t.guest, 60), ("guest", t.guest, t.host, 90)):
        spot = me.step("spot", SPOT % {"dx": -60, "dz": dz})
        me.step("pit", PIT % spot)
        friend.step("pit", PIT % spot)
        t.settle(3)

        def both(n: int, me=me, friend=friend, spot=spot):
            def look():
                a, b = me.step("lakes", LAKES % spot), friend.step("lakes", LAKES % spot)
                return a == b == n, f"{a} here, {b} there, wanted {n}"
            return look

        t.check(f"lake_{name}_none_before", *both(0)())
        me.step("lake", LAKE % spot)
        t.check(f"lake_{name}", *t.wait(both(1), 20))
        for what, undo, n in (("undo", "true", 0), ("redo", "false", 1), ("undo_again", "true", 0)):
            t.settle(1)
            me.step(what.split("_")[0], UNDO % {"undo": undo})
            t.check(f"lake_{name}_{what}", *t.wait(both(n), 20))


def terrain(t) -> None:
    """A brush stroke and a shape stamp, undone and redone by either player, leave the same ground on both (TER-01, TER-03)."""
    for name, code in (("dig", DIG), ("stamp", STAMP)):
        _ground(t, f"{name}_host", t.host, t.guest, -120, code)
        _ground(t, f"{name}_guest", t.guest, t.host, -120, code)


def area_differs(a: dict, b: dict, cm: int = 10) -> str | None:
    for key in ("n", "names", "posts", "panels", "lakes"):
        if a[key] != b[key]:
            return f"{key}: {a[key]} here, {b[key]} there"
    return "the places differ" if max(abs(p - q) for p, q in zip(a["centre"], b["centre"], strict=True)) > cm else None


def _brief(a: dict) -> str:
    return f"objects={a['n']} posts={a['posts']} panels={a['panels']} lakes={a['lakes']}"


HABITATS = (11104,)
WATER = 11106  # HAB_Afri_SemiAqua_M
WIDE = "HAB_Cust_Afri_Hoofstock"  # 118 m, much wider than its move object says (BLD-21)

FIND_BLUEPRINT = PRELUDE + """
local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
local i = 0
return function()
  for _ = 1, 1000 do
    i = i + 1
    local bOk, s = pcall(Mode._GetBlueprintFileFromDatabase, nil, i)
    if bOk and type(s) == "string" and string.find(s, "/%(name)s.", 1, true) then
      return i
    end
  end
  if i >= 100000 then
    global.error("no blueprint named %(name)s")
  end
end
"""


def _look_at(pcs, spot: dict) -> list:
    at = {**spot, "r": spot.get("r", 40), "step": 8}
    return [(pc.step("area", AREA % at), pc.step("ground", GROUND % at)) for pc in pcs]


def _agree(pcs, spots: list, states: list | None = None, walls: bool = True):
    """Both PCs show the same at every spot; with states, also what stood there then."""
    def look():
        for i, spot in enumerate(spots):
            (a, ga), (b, gb) = _look_at(pcs, spot)
            diff = area_differs(a, b) or (f"ground differs by {off(ga, gb)} cm" if off(ga, gb) > GROUND_CM else None)
            if diff is None and not (a["idle"] and b["idle"]):
                diff = "still working"
            if diff is None and states is not None:
                was, ground = states[i]
                diff = area_differs(a, was) or (f"ground is {off(ga, ground)} cm off" if off(ga, ground) > GROUND_CM else None)
            if diff is None and states is None and walls and a["posts"] + a["panels"] == 0:
                diff = "no walls"
            if diff:
                return False, f"habitat {i + 1}: {diff} | own {_brief(a)} friend {_brief(b)}"
        return True, f"all {len(spots)} the same, last: own {_brief(a)} friend {_brief(b)}"
    return look


def _habitats(t, name: str, me, friend, habitats=HABITATS) -> None:
    """All placed, all undone one by one, all redone: walls, water, scenery and ground agree on both PCs every time."""
    pcs = (me, friend)
    spots = [me.step("spot", SPOT % {"dx": -170, "dz": -60 + 130 * i}) for i in range(len(habitats))]
    ok, detail = _agree(pcs, spots, walls=False)()
    t.check(f"{name}_same_before", ok, detail)
    before = [_look_at((me,), s)[0] for s in spots]
    for hab, spot in zip(habitats, spots, strict=True):
        me.step("habitat", HABITAT % {**spot, "id": hab, "yaw": 0.0})
    t.check(f"{name}_place", *t.wait(_agree(pcs, spots), 60))
    built = [_look_at((me,), s)[0] for s in spots]
    for what, undo, want in (("undo", "true", before), ("redo", "false", built), ("undo_again", "true", before)):
        for _ in spots:
            me.step(what.split("_")[0], UNDO % {"undo": undo})
            t.settle(2)
        t.check(f"{name}_{what}", *t.wait(_agree(pcs, spots, want), 60))


def habitats(t) -> None:
    """Ready-made habitats placed, undone and redone by either player (BLD-19)."""
    _habitats(t, "habitats_host", t.host, t.guest)
    _habitats(t, "habitats_guest", t.guest, t.host)


def habitats_three(t) -> None:
    """Three habitats, one with water and one 118 m wide, undone and redone by either player (BLD-21, BLD-23)."""
    ids = (11104, WATER, t.host.step("find", FIND_BLUEPRINT % {"name": WIDE}))
    _habitats(t, "three_guest", t.guest, t.host, ids)
    _habitats(t, "three_host", t.host, t.guest, ids)


def habitats_both(t) -> None:
    """Both players place a habitat within seconds; each Ctrl+Z takes back only the player's own."""
    pcs = (t.host, t.guest)
    spots = [t.host.step("spot", SPOT % {"dx": -170, "dz": -60 + 130 * i}) for i in range(2)]
    before = [_look_at((t.host,), s)[0] for s in spots]
    for pc, spot in zip(pcs, spots, strict=True):
        pc.step("habitat", HABITAT % {**spot, "id": HABITATS[0], "yaw": 0.0})
    t.check("both_place", *t.wait(_agree(pcs, spots), 60))
    built = [_look_at((t.host,), s)[0] for s in spots]
    t.settle(4)
    t.guest.step("undo", UNDO % {"undo": "true"})
    t.settle(2)
    t.check("both_guest_undo", *t.wait(_agree(pcs, spots, [built[0], before[1]]), 60))
    t.host.step("undo", UNDO % {"undo": "true"})
    t.settle(2)
    t.check("both_host_undo", *t.wait(_agree(pcs, spots, before), 60))


CASES.update({"terrain": terrain, "habitats": habitats, "habitats_both": habitats_both,
              "habitats_three": habitats_three, "paths": paths, "lakes": lakes})
