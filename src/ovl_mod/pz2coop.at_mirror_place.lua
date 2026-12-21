-- Autotest plan module (loaded lazily by pz2coop.autotest.lua).
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local rawget = global.rawget
local rawset = global.rawset
local setmetatable = global.setmetatable
local next = global.next
local coroutine = global.coroutine
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Log, Record, SetStage, Finish = ctx.s, ctx.Log, ctx.Record, ctx.SetStage, ctx.Finish
  local RaycastGroundY, CountFenceInBox, Arr, MakePost, MakePanel = H.RaycastGroundY, H.CountFenceInBox, H.Arr, H.MakePost, H.MakePanel
  local SampleBoneRange, RangeSpan = H.SampleBoneRange, H.RangeSpan

local c_nPathTolCm = 2
local c_nMirrorDxM = 50 -- Bridge loopback offset (c_nLoopOffsetCm)
local c_nCellM = 3
-- Probe half size: test_path.bin spans ~38 x 34 m (the sender's grown area, diag.log 2026-11-27 run ba6867ab),
-- wider than the 30 m area the packet names. Probes must hold the whole copy, or its own edge chunks count as
-- missing (ref) and stray (ring). 21 m keeps the reference probe clear of the mirror's 5 m ring.
local c_nProbeHalfM = 21
local c_nRingM = 5
local c_nRingGapM = 1 -- RegionSync c_nInsideTolM: the mirror's own pieces may reach this far past its area
local c_nStablePoll = 0.5
local c_nStableTicks = 3
local c_nStableTimeout = 5.0
local c_tMPCases = {
  {sName = "mp_path_own", sKind = "path"},
  {sName = "mp_path_editor", sKind = "path", bEditor = true},
  {sName = "mp_aquarium_probe", sKind = "aq", bProbe = true}, -- learns the group's real half height
  {sName = "mp_aquarium_own", sKind = "aq"},
  {sName = "mp_aquarium_editor", sKind = "aq", bEditor = true},
  {sName = "mp_path_undo", sKind = "path", bUndo = true},
  {sName = "mp_path_undo_editor", sKind = "path", bUndo = true, bEditor = true},
  -- G1 persistence at 350 ms one-way lag: the mirrored copy must still stand c_nPersistS after it landed, and the
  -- receiver must not keep re-placing it (< 1 apply per object per second). nSpot: own spots south of the base.
  {sName = "mp_path_persist", sKind = "path", nLagMs = 350, bPersist = true, nSpot = -1},
  {sName = "mp_aquarium_persist", sKind = "aq", nLagMs = 350, bPersist = true, nSpot = -2},
  -- G2: the player's brush stroke (a 1 m pit) mirrored, then Ctrl+Z; records mp_terrain_outline as well.
  {sName = "mp_terrain_undo", sKind = "terrain", nSpot = -3},
  -- TER-01: undo / redo of a shape stamp, as the friend (packets fed in) and as the player (packets sent).
  {sName = "mp_terrain_stamp_undo", sKind = "tstamp", nSpot = -8, nDxM = -110},
  -- P0 #2: a group delete takes the group of the sender's size, not the nearest centre (StepGroupDeleteCase).
  {sName = "mp_aquarium_delete_exact", sKind = "gdel", nSpot = -4},
  -- P1-B bug 3: a staff gate (aquariumentrance) added to an acrylic aquarium ring both players already have.
  {sName = "mp_staff_gate_aquarium", sKind = "aqgate", nSpot = -5},
  -- The same gate on a habitat sent as walls + gates (how a ring built with the vanilla tool travels).
  {sName = "mp_staff_gate_aquarium_pieces", sKind = "aqgate", bPieces = true, nSpot = -6},
  -- P1-B bug 2: a blueprint the player placed rotated (yaw 37 deg) must land with the same rotation on the friend's side.
  {sName = "mp_rotated_blueprint", sKind = "rotbp", nSpot = -7},
  -- The same with a game premade (sent as its ID + final transform, BuildSync.NotePremadeCommit / SendPremade).
  {sName = "mp_rotated_premade", sKind = "rotbp", bPremade = true, nSpot = -8},
  -- P1-C a: a guest spawner the friend placed must arrive as an open spawn point (guests spawn from it).
  {sName = "mp_guest_spawner", sKind = "spawner", nSpot = -9},
  -- P0: a part name the scenery database does not know (the scenario editor's Guest_Spawner prefab) crashed the
  -- receiving game in CreateNewPart; it must be skipped while a valid part right after it still lands.
  {sName = "mp_invalid_part", sKind = "spawner", bBadFirst = true, nSpot = -9, nDxM = 12}, -- -10 is off the flat map
  -- The player closes a guest spawner both zoos have, then opens it again: the friend's copy (found by its position,
  -- +50 m) must follow both times, from exactly two packets (OpenSync, nothing bounced back).
  {sName = "mp_spawner_toggle", sKind = "sptoggle", nSpot = -9, nDxM = -24},
  -- Item 1: the player's synced aquarium group moved 10 m travels as one k = "gmove" (StepGroupMoveCase). Spot 0
  -- (the base row) is free; at spot 8 the commit was refused (live 2026-12-06, cause not probed).
  {sName = "mp_group_move", sKind = "gmove", nYaw = 0, nSpot = 0},
  -- Item 2 (own undo): the player's staff gate on the partner's ring (mp_staff_gate_aquarium's route), then Ctrl+Z
  -- and Ctrl+Y. Spot -3: mp_terrain_undo leaves no walls there (30 m beside spot -5's ring, region detection merged
  -- both rings into one pieces send, cold run 2026-12-06).
  {sName = "mp_fence_undo", sKind = "aqgate", bUndo = true, nSpot = -3},
  -- BLD-10 & BLD-11: rotated terrain-modifying aviary habitat premade (HAB_Afri_Avian_L, ID 11104) commits cleanly
  -- on the mirror (no bTerrainEditFailed vanish) and lands at the exact rotated habitat coordinates.
  -- yaw = 1.5708 (90 deg) orients the ~44 m narrow axis along X so original and +50 m mirror do not collide.
  -- BLD-19 (bUndo): then one Ctrl+Z removes the whole habitat (scenery, walls, ground) on both sides.
  {sName = "mp_rotated_aviary_premade", sKind = "rotbp", bPremade = true, tPremadeIDs = {11104}, nYaw = 1.5708,
    nRadiusM = 36, bSplitMidX = true, bGroundSnap = true, nSpot = -1, nDxM = -110, bUndo = true},
  -- BLD-09: scaled premade blueprint (1.4x) syncs uniform scale cleanly to the mirror (both positions and part scales).
  {sName = "mp_scaled_premade", sKind = "rotbp", bPremade = true, nScale = 1.4, nYaw = 0.65, nSpot = -2, nDxM = -110},
  -- BLD-12: scenery-set placement creating embedded path chunks: one Ctrl+Z undoes BOTH scenery + path on sender & mirror,
  -- and one Ctrl+Y redoes BOTH cleanly with zero duplicates or echo loops.
  {sName = "mp_scenery_set_path_undo", sKind = "path", bUndo = true, bScenerySet = true, nSpot = -4, nDxM = -110},
  -- PERF-03: 48 rapid incoming terrain dabs across 12 packets (4 dabs/pkt every 0.10 s) coalesce into a bounded
  -- commit count (<= 5 vs 12 unbatched) while sculpting the full 20 m span within frame-time budget.
  {sName = "mp_terrain_burst_perf", sKind = "terrain_perf", nSpot = -3, nDxM = -110},
  -- BLD-15: 9-chunk continuous sloped path synced to mirror, then upper 4 chunks moved (+0.6 m Y, +1.5 m Z):
  -- mirror must preserve all chunks and match every chunk's Y/Z bounds within <= 15 cm (no vertical jump/disconnect).
  {sName = "mp_sloped_path_move", sKind = "slope_move", nSpot = -6, nDxM = -110},
  -- BLD-16: real local Null barrier (open 3 posts / 2 panels, nMaxDurability = 0.0) detected by RegionSync,
  -- sent via SendFencePieces, and mirrored +50 m with sBoundaryType = "Null" and bHabitatWall = true.
  {sName = "mp_null_barrier", sKind = "null_fence", nSpot = -7, nDxM = -110},
}
local c_nPersistS = 10.0

local GroundGrid = function(_x, _z)
  local t = {}
  for i = -2, 2 do
    for j = -2, 2 do
      table.insert(t, RaycastGroundY(_x + i * 3, _z + j * 3, 0) or 0)
    end
  end
  return t
end

local GridMaxDelta = function(_a, _b)
  local n = 0
  for i = 1, #_a do
    n = math.max(n, math.abs((_b[i] or 0) - _a[i]))
  end
  return math.floor(n * 100 + 0.5)
end

local ShiftX = function(_r, _nDx)
  return {x0 = _r.x0 + _nDx, y0 = _r.y0, z0 = _r.z0, x1 = _r.x1 + _nDx, y1 = _r.y1, z1 = _r.z1}
end

local OverlapsXZ = function(_a, _b)
  return _a.x0 <= _b.x1 and _a.x1 >= _b.x0 and _a.z0 <= _b.z1 and _a.z1 >= _b.z0
end

local GrowXZ = function(_r, _n)
  return {x0 = _r.x0 - _n, y0 = _r.y0, z0 = _r.z0 - _n, x1 = _r.x1 + _n, y1 = _r.y1, z1 = _r.z1 + _n}
end

-- {bPath, nBottom cm} per c_nCellM cell over _r, in a fixed order, so a copy shifted by whole metres maps
-- cell i onto cell i.
local PathGrid = function(_r)
  local RegionSync = require("PZ2Coop.RegionSync")
  local t = {}
  local nX = math.ceil((_r.x1 - _r.x0) / c_nCellM - 1e-6)
  local nZ = math.ceil((_r.z1 - _r.z0) / c_nCellM - 1e-6)
  for i = 0, nX - 1 do
    for j = 0, nZ - 1 do
      local rCell = {x0 = _r.x0 + i * c_nCellM, x1 = math.min(_r.x0 + (i + 1) * c_nCellM, _r.x1), y0 = _r.y0, y1 = _r.y1,
        z0 = _r.z0 + j * c_nCellM, z1 = math.min(_r.z0 + (j + 1) * c_nCellM, _r.z1)}
      local nBottom, nHits = RegionSync.TestPathBottom(rCell)
      table.insert(t, {bPath = nHits > 0, nBottom = nBottom})
    end
  end
  return t
end

-- Cells whose occupancy differs, or whose path bottom differs by more than c_nPathTolCm; -1 = no grid.
local GridDiff = function(_tRef, _tOther)
  if _tRef == nil or _tOther == nil or #_tRef ~= #_tOther then
    return -1
  end
  local n = 0
  for i, a in ipairs(_tRef) do
    local b = _tOther[i]
    if a.bPath ~= b.bPath then
      n = n + 1
    elseif a.bPath and (a.nBottom == nil or b.nBottom == nil or math.abs(a.nBottom - b.nBottom) > c_nPathTolCm) then
      n = n + 1
    end
  end
  return n
end

-- BLD-07: the friend's copy must sit on the same ground as the sender's path. Worst terrain height difference (cm)
-- between the reference area and the mirror (+c_nMirrorDxM), every 2 m under the reference path where the path
-- also covers the points 1 m around (edges of a terrain cut are too steep to compare); nil = no point. Before the
-- fix the mirror kept its own ground: 12 cm off (live 2026-11-29).
local c_nGroundTolCm = 5
local PathGroundDiff = function(_r)
  local RegionSync = require("PZ2Coop.RegionSync")
  local HasPath = function(x, z)
    local _, nHits = RegionSync.TestPathBottom({x0 = x - 0.2, x1 = x + 0.2, z0 = z - 0.2, z1 = z + 0.2, y0 = _r.y0, y1 = _r.y1})
    return nHits > 0
  end
  local nWorst, nCells = nil, 0
  for x = math.floor(_r.x0) + 0.5, _r.x1, 2 do
    for z = math.floor(_r.z0) + 0.5, _r.z1, 2 do
      if HasPath(x, z) and HasPath(x - 1, z) and HasPath(x + 1, z) and HasPath(x, z - 1) and HasPath(x, z + 1) then
        local a, b = RaycastGroundY(x, z, nil), RaycastGroundY(x + c_nMirrorDxM, z, nil)
        if a ~= nil and b ~= nil then
          nCells = nCells + 1
          local nDiff = math.floor((b - a) * 100 + 0.5)
          nWorst = (nWorst == nil or math.abs(nDiff) > math.abs(nWorst)) and nDiff or nWorst
        end
      end
    end
  end
  return nWorst, nCells
end

-- Areas where applying the mirror must change nothing: a 5 m ring outside the mirror area, the reference
-- area, and two transform-bug boxes (world origin, 2x the mirror offset) unless they touch either copy.
local StrayBoxes = function(_rRef, _rMirror)
  local o = GrowXZ(_rMirror, c_nRingM)
  local y0, y1 = _rMirror.y0 - c_nRingM, _rMirror.y1 + c_nRingM
  local g = c_nRingGapM
  local t = {
    {x0 = o.x0, x1 = _rMirror.x0 - g, z0 = o.z0, z1 = o.z1, y0 = y0, y1 = y1},
    {x0 = _rMirror.x1 + g, x1 = o.x1, z0 = o.z0, z1 = o.z1, y0 = y0, y1 = y1},
    {x0 = _rMirror.x0 - g, x1 = _rMirror.x1 + g, z0 = o.z0, z1 = _rMirror.z0 - g, y0 = y0, y1 = y1},
    {x0 = _rMirror.x0 - g, x1 = _rMirror.x1 + g, z0 = _rMirror.z1 + g, z1 = o.z1, y0 = y0, y1 = y1},
    _rRef,
  }
  local rFar = ShiftX(_rRef, 2 * c_nMirrorDxM)
  rFar.y0, rFar.y1 = rFar.y0 - 20, rFar.y1 + 20
  local rOrigin = {x0 = -15, x1 = 15, z0 = -15, z1 = 15, y0 = -200, y1 = 400}
  for _, r in ipairs({rFar, rOrigin}) do
    if not OverlapsXZ(r, GrowXZ(_rRef, c_nRingM)) and not OverlapsXZ(r, o) then
      table.insert(t, r)
    end
  end
  return t
end

local c_nRefStrayBox = 5 -- StrayBoxes index of the reference (sender) area

local StrayCounts = function(_tBoxes)
  local RegionSync = require("PZ2Coop.RegionSync")
  local t = {}
  for i, r in ipairs(_tBoxes) do
    local _, nHits = RegionSync.TestPathBottom(r)
    t[i] = nHits
  end
  return t
end

local StrayDelta = function(_tBase, _tNow)
  local n = 0
  for i, nBase in ipairs(_tBase) do
    n = n + math.abs((_tNow[i] or 0) - nBase)
  end
  return n
end

-- Mirror state: whole chunks, piece hits, lowest bottom (cm), cell diff against the reference, stray delta.
local MeasureMirror = function(_c)
  local RegionSync = require("PZ2Coop.RegionSync")
  local nBottom, nHits = RegionSync.TestPathBottom(_c.rMirror)
  return {nChunks = RegionSync.TestPathChunks(_c.rMirror), nHits = nHits, nBottom = nBottom,
    nDiff = GridDiff(_c.tRefGrid, PathGrid(_c.rMirror)), nStray = StrayDelta(_c.tStray0, StrayCounts(_c.tStrayBoxes))}
end

local MirrorSignature = function(_c)
  local RegionSync = require("PZ2Coop.RegionSync")
  local _, nHits = RegionSync.TestPathBottom(_c.rMirror)
  return tostring(RegionSync.TestPathChunks(_c.rMirror)) .. "/" .. nHits .. "/" .. s.mp.nTerrainEdits .. "/" ..
    s.mp.nVoxelChanges
end

-- The player's Ctrl+Z / Ctrl+Y: MainHUD.RequestUndoRedo only reads self.ModeHelperComponentAPI
-- (windows.mainhud.lua), and BuildSync wraps it with the co-op undo (BuildSync.HandleUndoRedo).
local RequestUndoRedo = function(_bUndo)
  local bReq, MainHUD = pcall(require, "Windows.MainHUD")
  if not bReq or type(MainHUD) ~= "table" or rawget(MainHUD, "__PZ2CoopUndoHook") == nil then
    return false, "Ctrl+Z hook not installed"
  end
  return pcall(MainHUD.RequestUndoRedo, {ModeHelperComponentAPI = api.world.GetWorldAPIs().ModeHelperComponent}, _bUndo)
end

local Stat = function(_sPattern)
  local BuildSync = require("PZ2Coop.BuildSync")
  return tonumber(string.match(BuildSync.Summary(), _sPattern) or "0") or 0
end

local AppliedGroups = function()
  return Stat("applied group=(%d+)")
end

-- Remote applies that (re)place a mirrored object, and queued retries of any remote job.
local PersistCounters = function()
  return {nPath = Stat("applied path region=(%d+)"), nGroup = Stat("applied group=(%d+)"),
    nRetry = Stat("apply retry=(%d+)")}
end

-- Scenery hits of the mirrored aquarium group (test_aquarium.bin: ~465 coral / rock / pipe parts, no habitat or
-- barrier; eval probe 2026-12-04), and a key (count:sum of entity IDs) that changes when any part is re-created.
local AquariumAt = function(_x, _y, _z)
  local Vector3 = require("Vector3")
  local sp = api.world.GetWorldAPIs().spatial
  local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0)
  local n, nSum = 0, 0
  for _, e in ipairs(sp:SphereQuery(Vector3:new(_x, _y + 5, _z), 20, nFlags, 0, 4000) or {}) do
    n, nSum = n + 1, nSum + (tonumber(e) or 0)
  end
  return n, n .. ":" .. nSum
end

local OpenPathTool = function()
  local ModeChangeRequestPathEditUI = require("Editors.Path.ModeChangeRequestPathEditUI")
  local req = ModeChangeRequestPathEditUI:new()
  req:StartPathTool()
  req:PerformModeChange()
end

local CloseTool = function()
  pcall(function() require("Editors.Shared.BaseUIMode").SetNewMode("Select") end)
end

local StepMPSetup = function()
  local tWorld = api.world.GetWorldAPIs()
  local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
  -- 60 m inside the camera spot: the +50 m mirror must stay inside the playable area (round 2: bOutsidePlayableArea).
  s.mp = {cx = vCam:GetX() - 60, cz = vCam:GetZ(), i = 0, nTerrainEdits = 0, nVoxelChanges = 0}
  s.mp.fnTerrain = function() s.mp.nTerrainEdits = s.mp.nTerrainEdits + 1 end
  s.mp.tSpatial = {}
  s.mp.fnVolume = function(_tMessages)
    for _, t in pairs(type(_tMessages) == "table" and _tMessages or {}) do
      if type(t) == "table" and t.sType == "VoxelTerrain" then
        s.mp.nVoxelChanges = s.mp.nVoxelChanges + 1
      elseif type(t) == "table" and t.sType == "SpatialDatabase" and #s.mp.tSpatial < 64 then
        -- Raw retail change messages, kept for tools/eval_probes/dump_path_snapshot.lua.
        pcall(function()
          table.insert(s.mp.tSpatial, {f = t.nFlags, a = {t.vAABBMin:GetX(), t.vAABBMin:GetY(), t.vAABBMin:GetZ(),
            t.vAABBMax:GetX(), t.vAABBMax:GetY(), t.vAABBMax:GetZ()}})
        end)
      end
    end
  end
  pcall(function() api.messaging.RegisterReceiver(api.messaging.MsgType_TerrainEditStatsMessage, s.mp.fnTerrain) end)
  pcall(function() api.messaging.RegisterReceiver(api.messaging.MsgType_SpatialVolumeChangedMessage, s.mp.fnVolume) end)
  Bridge.SetLoopback(false)
  Log(string.format("mirror_place: base (%.1f,%.1f) expRef=%s", s.mp.cx, s.mp.cz, tostring(s.nExpRef)))
  SetStage("mp_case")
end

local FinishMPCase = function(_bPass, _sDetail, _sMeasure)
  local mp = s.mp
  if mp.case.tSpy ~= nil then
    mp.case.tSpy.fnRestore()
    require("PZ2Coop.TerrainSync").TestToolProxy(nil)
  end
  rawset(global, "PZ2COOP_FORCE_EDITOR", nil)
  rawset(global, "PZ2COOP_TEST_KEEP_UNDO", nil)
  rawset(global, "PZ2COOP_TEST_FENCE_PIECES", nil)
  Bridge.SetLoopback(false)
  Bridge.SetLoopLagMs(s.nLagMs or 0)
  CloseTool()
  Bridge.Log("MEASURE " .. mp.case.sName .. " " .. (_sMeasure or _sDetail))
  Record(mp.case.sName, _bPass, _sDetail)
  -- Survives the next Start() (which clears s.mp), so an eval probe in the same game can inspect this case.
  rawset(global, "__PZ2CoopLastMirrorCase", {sName = mp.case.sName, rRef = mp.case.rRef, rProbe = mp.case.rProbe,
    rMirror = mp.case.rMirror, nExpRef = s.nExpRef, tSpatial = mp.tSpatial})
  mp.tSpatial = {}
  mp.nRan = (mp.nRan or 0) + 1
  mp.case = nil
end

local ResetCaseClock = function(_c)
  _c.nT, _c.nT0 = 0, s.nStageTime
end

local StartUndoRedo = function(_c, _bUndo)
  ResetCaseClock(_c)
  _c.sSig0 = MirrorSignature(_c)
  _c.sLastSig, _c.nSame, _c.bChanged, _c.nNextPoll = _c.sSig0, 0, false, c_nStablePoll
  local bOk, sErr = RequestUndoRedo(_bUndo)
  if not bOk then
    _c.sUndoErr = (_bUndo and "undo: " or "redo: ") .. tostring(sErr)
  end
end

local FinishPathUndoCase = function(_c)
  local f, u, r = _c.tFirst, _c.tUndo, _c.tRedo
  local bRefOk = s.nExpRef ~= nil and _c.nRefChunks == s.nExpRef
  local bEmpty0 = _c.nMirHits0 == 0 and _c.nMirChunks0 == 0
  local bApply = f.nChunks == _c.nRefChunks and f.nDiff == 0 and f.nStray == 0
  -- Ground 3 cm (user approved 2026-11-30): since BLD-07 the mirror reshapes its ground to the sender's, and the
  -- dab restore after undo gets that back to 2-3 cm, not to the 2 cm path-height tolerance.
  local bUndo = u.nHits == 0 and u.nChunks == 0 and u.nStray == 0 and u.nRefLeft == 0 and u.nGroundCm <= 3
  local bRedo = r.nChunks == _c.nRefChunks and r.nDiff == 0 and r.nStray == 0
  local bSceneryOk = true
  local sScenery = ""
  if _c.tCase.bScenerySet then
    bSceneryOk = (_c.nSceneryBefore or 0) >= 1 and (_c.nMirSceneryBefore or 0) >= 1 and
      (u.nRefScenery or -1) == 0 and (u.nMirScenery or -1) == 0 and
      (r.nRefScenery or 0) >= 1 and (r.nMirScenery or 0) >= 1
    sScenery = string.format(" sceneryRef=%d->%d->%d sceneryMir=%d->%d->%d",
      _c.nSceneryBefore or -1, u.nRefScenery or -1, r.nRefScenery or -1,
      _c.nMirSceneryBefore or -1, u.nMirScenery or -1, r.nMirScenery or -1)
  end
  local sDetail = string.format("undoHits=%d redoHits=%d redoDiff=%d strayAfterUndo=%d gridMaxDeltaCm=%d " ..
    "expRef=%s ref=%s apply=%s applyDiff=%d undoChunks=%s redoChunks=%s strayAfterRedo=%d mirror0=%d",
    u.nHits, r.nHits, r.nDiff, u.nStray, u.nGroundCm, tostring(s.nExpRef), tostring(_c.nRefChunks),
    tostring(f.nChunks), f.nDiff, tostring(u.nChunks), tostring(r.nChunks), r.nStray, _c.nMirHits0)
  sDetail = sDetail .. " refLeftAfterUndo=" .. tostring(u.nRefLeft) .. sScenery
  local sMeasure = sDetail .. string.format(" applyStray=%d undoTimeout=%s redoTimeout=%s err=%s",
    f.nStray, tostring(u.bTimeout), tostring(r.bTimeout), tostring(_c.sUndoErr))
  FinishMPCase(bRefOk and bEmpty0 and bApply and bUndo and bRedo and bSceneryOk and _c.sUndoErr == nil, sDetail, sMeasure)
end

-- Bounded stability poll after undo/redo: the mirror's chunks, hits and terrain counters changed and then
-- stayed the same for c_nStableTicks polls, or c_nStableTimeout passed.
local StepPathUndoRedo = function(_c)
  if _c.nT < _c.nNextPoll then
    return
  end
  _c.nNextPoll = _c.nT + c_nStablePoll
  local sSig = MirrorSignature(_c)
  _c.bChanged = _c.bChanged or sSig ~= _c.sSig0
  _c.nSame = sSig == _c.sLastSig and _c.nSame + 1 or 0
  _c.sLastSig = sSig
  local bStable = _c.bChanged and _c.nSame >= c_nStableTicks
  if not bStable and _c.nT < c_nStableTimeout then
    return
  end
  local tNow = MeasureMirror(_c)
  tNow.bTimeout = not bStable
  if _c.tCase.bScenerySet then
    local Vector3 = require("Vector3")
    local sp = api.world.GetWorldAPIs().spatial
    local nFl = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0)
    local tRefS = sp:SphereQuery(Vector3:new(_c.x + 11, _c.y, _c.z + 11), 3.0, nFl, 0, 64) or {}
    local tMirS = sp:SphereQuery(Vector3:new(_c.x + c_nMirrorDxM + 11, _c.y, _c.z + 11), 3.0, nFl, 0, 64) or {}
    tNow.nRefScenery, tNow.nMirScenery = #tRefS, #tMirS
  end
  if _c.sPhase == "undo" then
    tNow.nGroundCm = GridMaxDelta(_c.tMirGround0, GroundGrid(_c.x + c_nMirrorDxM, _c.z))
    -- The player's own undo removes their path at home too: the reference area must lose exactly its path
    -- (0 pieces left), and every other stray box must stay unchanged.
    local tCounts = StrayCounts(_c.tStrayBoxes)
    local tBase = {}
    for i, n in ipairs(_c.tStray0) do
      tBase[i] = n
    end
    tBase[c_nRefStrayBox] = tCounts[c_nRefStrayBox]
    tNow.nStray = StrayDelta(tBase, tCounts)
    tNow.nRefLeft = tCounts[c_nRefStrayBox] or -1
    _c.tUndo = tNow
    _c.sPhase = "redo"
    StartUndoRedo(_c, false)
    return
  end
  _c.tRedo = tNow
  FinishPathUndoCase(_c)
end

local FinishPathCase = function(_c, _tRe)
  local mp = s.mp
  local f, r = _c.tFirst, _tRe
  local nDy = (r.nBottom ~= nil and _c.nRefBottom ~= nil) and (r.nBottom - _c.nRefBottom) or nil
  local nDup = math.max(0, math.max(f.nChunks or 0, r.nChunks or 0) - (_c.nRefChunks or 0))
  local nCellDiff = (f.nDiff < 0 or r.nDiff < 0) and -1 or math.max(f.nDiff, r.nDiff)
  local nStray = math.max(f.nStray, r.nStray)
  -- First placement must land: a corrective re-place leaves the first copy's terrain flatten behind.
  local bPass = s.nExpRef ~= nil and _c.nRefChunks == s.nExpRef and f.nChunks == _c.nRefChunks and
    r.nChunks == _c.nRefChunks and f.nDiff == 0 and r.nDiff == 0 and nStray == 0 and r.nHits == f.nHits and
    nDy ~= nil and math.abs(nDy) <= c_nPathTolCm and _c.nFirstDy ~= nil and math.abs(_c.nFirstDy) <= c_nPathTolCm
  local nGround, nGroundCells = PathGroundDiff(_c.rProbe)
  bPass = bPass and nGround ~= nil and math.abs(nGround) <= c_nGroundTolCm
  local sDetail = string.format("expRef=%s ref=%s mir=%s resend=%s cellDiff=%d dup=%d stray=%d firstDy=%s dy=%s ground=%s/%d",
    tostring(s.nExpRef), tostring(_c.nRefChunks), tostring(f.nChunks), tostring(r.nChunks), nCellDiff, nDup, nStray,
    tostring(_c.nFirstDy), tostring(nDy), tostring(nGround), nGroundCells)
  local sMeasure = sDetail .. string.format(" hits=%d->%d refBottom=%s mirBottom=%s terrainEdits=%d voxel=%d t=%.1fs",
    f.nHits, r.nHits, tostring(_c.nRefBottom), tostring(r.nBottom), mp.nTerrainEdits - _c.nEdits0,
    mp.nVoxelChanges - _c.nVox0, _c.nT)
  FinishMPCase(bPass, sDetail, sMeasure)
end

-- G1 persistence window: samples the mirrored copy every c_nStablePoll for c_nPersistS after it settled.
local StartPersist = function(_c, _fnSample)
  _c.fnSample = _fnSample
  _c.tP0 = _fnSample()
  _c.tPMin = {}
  for k, v in pairs(_c.tP0) do
    _c.tPMin[k] = v
  end
  _c.bKeyChanged = false
  _c.nPersistAt, _c.nNextPoll = _c.nT, _c.nT + c_nStablePoll
  _c.tCntP = PersistCounters()
  _c.sPhase = "persist"
end

local StepPersist = function(_c)
  if _c.nT < _c.nNextPoll then
    return
  end
  _c.nNextPoll = _c.nT + c_nStablePoll
  local t = _c.fnSample()
  for k, v in pairs(t) do
    if type(v) == "number" then
      _c.tPMin[k] = math.min(_c.tPMin[k] or v, v)
    end
  end
  _c.bKeyChanged = _c.bKeyChanged or (t.sKey ~= nil and t.sKey ~= _c.tP0.sKey)
  if _c.nT - _c.nPersistAt < c_nPersistS then
    return
  end
  local bPath = _c.tCase.sKind == "path"
  local tCnt = PersistCounters()
  local sKey = bPath and "nPath" or "nGroup"
  -- Re-placements of the one mirrored object: since the send (whole case) and inside the settled window.
  local nApplies, nWindow = tCnt[sKey] - _c.tCnt0[sKey], tCnt[sKey] - _c.tCntP[sKey]
  local nRate, nWindowRate = nApplies / math.max(_c.nT, 1), nWindow / c_nPersistS
  local bRate = nApplies >= 1 and nRate < 1 and nWindowRate < 1
  local sRate = string.format("applies=%d rate=%.2f/s windowApplies=%d retries=%d lagMs=%d persist=%.0fs t=%.1fs",
    nApplies, nRate, nWindow, tCnt.nRetry - _c.tCnt0.nRetry, Bridge.GetLoopLagMs(), c_nPersistS, _c.nT)
  if bPath then
    local f, tEnd, nRef = _c.tFirst, MeasureMirror(_c), _c.nRefChunks
    local bPass = s.nExpRef ~= nil and nRef == s.nExpRef and f.nChunks == nRef and f.nDiff == 0 and f.nStray == 0 and
      tEnd.nChunks == nRef and tEnd.nDiff == 0 and tEnd.nStray == 0 and _c.tPMin.nChunks == nRef and bRate
    FinishMPCase(bPass, string.format("expRef=%s ref=%s first=%s minChunks=%s end=%s endDiff=%d endStray=%d %s",
      tostring(s.nExpRef), tostring(nRef), tostring(f.nChunks), tostring(_c.tPMin.nChunks), tostring(tEnd.nChunks),
      tEnd.nDiff, tEnd.nStray, sRate))
    return
  end
  local p0, pMin = _c.tP0, _c.tPMin
  local bPass = _c.nLanded ~= nil and _c.nLanded <= c_nPathTolCm and p0.nParts > 0 and pMin.nParts == p0.nParts and
    t.nParts == p0.nParts and not _c.bKeyChanged and bRate
  FinishMPCase(bPass, string.format("landed=%s parts=%d->min%d->%d recreated=%s %s", tostring(_c.nLanded), p0.nParts,
    pMin.nParts, t.nParts, tostring(_c.bKeyChanged), sRate))
end

-- ---- G2 terrain undo + outline (mp_terrain_undo, mp_terrain_outline) ----------------------------------------
local c_nPitM = 1.0
local c_nTerrainEditMinCm = 50 -- the stroke must have dug at least this deep on both sides
local c_nTerrainWait = 15.0

-- Outline spy. Vanilla commits turn the terrain-op grid preview off (BaseEditMode.RequestUndoOperation) and tool exits
-- clear the preview geometry (SingleFeatureUndoablePlacementModeBase); a remote terrain commit that does neither leaves
-- the blue grid on the other peer's ground. bDirty: a remote change list was made and no preview clear came after it.
local SpyTerrainPreview = function()
  local tWorld = api.world.GetWorldAPIs()
  local t = {nOps = 0, nOff = 0, nClears = 0, bDirty = false, tOrig = {}}
  local Wrap = function(_tbl, _sKey, _fnSpy)
    local fnOrig = _tbl[_sKey]
    if type(fnOrig) ~= "function" then
      return
    end
    table.insert(t.tOrig, {_tbl, _sKey, rawget(_tbl, _sKey)})
    rawset(_tbl, _sKey, function(...)
      _fnSpy(...)
      return fnOrig(...)
    end)
  end
  local OnHierarchy = function()
    if Bridge.IsApplying() then
      t.nOps, t.bDirty = t.nOps + 1, true
    end
  end
  Wrap(tWorld.editors, "CreateTerrainUndoOperationsHierarchy", OnHierarchy)
  Wrap(tWorld.editors, "CreateUndoOperationsHierarchy", OnHierarchy)
  Wrap(tWorld.gameterrain, "SetTerrainEditOpGridRenderingEnabled", function(_, _op, _bOn)
    if Bridge.IsApplying() and _bOn == false then
      t.nOff = t.nOff + 1
    end
  end)
  Wrap(tWorld.gameterrain, "ClearPreviewRenderGeometry", function()
    t.nClears, t.bDirty = t.nClears + 1, false
  end)
  t.fnRestore = function()
    for i = #t.tOrig, 1, -1 do
      rawset(t.tOrig[i][1], t.tOrig[i][2], t.tOrig[i][3])
    end
    t.tOrig = {}
  end
  return t
end

local SpyLeft = function(_t)
  return _t.nOps == 0 or _t.nOff < _t.nOps or _t.bDirty
end

local SpyText = function(_t)
  return string.format("ops=%d gridOff=%d clears=%d left=%s", _t.nOps, _t.nOff, _t.nClears, tostring(SpyLeft(_t)))
end

local GridSig = function(_t)
  local tCm = {}
  for i, v in ipairs(_t) do
    tCm[i] = math.floor(v * 100 + 0.5)
  end
  return table.concat(tCm, ",")
end

-- The player's brush stroke through the terrain tool's capture proxy: three lower-to-plane dabs (a 1 m pit), committed
-- like the tool commits, then the mouse release (TerrainSync.Update sends the dabs and journals the stroke).
local StrokeTerrainPit = function(_c)
  local TerrainSync = require("PZ2Coop.TerrainSync")
  local Vector3 = require("Vector3")
  local tMode = {bMouseHeld = true}
  require("PZ2Coop.BuildSync").QueueJob(function()
    local undo = api.undo
    local gtp = TerrainSync.TestToolProxy(tMode)
    local clh = api.world.GetWorldAPIs().editors:CreateTerrainUndoOperationsHierarchy()
    local vDir, vPlane = Vector3:new(0, 1, 0), Vector3:new(_c.x, _c.y - c_nPitM, _c.z)
    for i = -1, 1 do
      gtp:AddLowerToPlaneWithLakeSupportToChangeList(clh, nil, Vector3:new(_c.x + i * 2, _c.y, _c.z), 5, 1, vDir, vPlane, 0)
    end
    local busyToken, previewToken = undo.PreviewChangeList(clh:GetFullUndoChangeList())
    while not undo.IsOperationComplete(busyToken) do
      coroutine.yield()
    end
    local bCan = undo.CanCommitPreview(previewToken)
    while bCan == nil do
      coroutine.yield()
      bCan = undo.CanCommitPreview(previewToken)
    end
    local waitToken = bCan and undo.CommitPreview(previewToken) or undo.CancelPreview(previewToken)
    while not undo.IsOperationComplete(waitToken) do
      coroutine.yield()
    end
    tMode.bMouseHeld = false
    _c.bStroked = bCan == true
  end)
end

local StartTerrainCase = function(_c)
  _c.tLoc0, _c.tMir0 = GroundGrid(_c.x, _c.z), GroundGrid(_c.x + c_nMirrorDxM, _c.z)
  _c.tSpy = SpyTerrainPreview()
  Bridge.SetLoopback(true)
  StrokeTerrainPit(_c)
  _c.sPhase = "tstroke"
  _c.nNextPoll, _c.nSame, _c.sLastSig = c_nStablePoll, 0, nil
  ResetCaseClock(_c)
end

-- Polls both grounds every c_nStablePoll; true once they changed from _sSig0 and held for c_nStableTicks polls.
local TerrainSettled = function(_c, _sSig0)
  if _c.nT < _c.nNextPoll then
    return false
  end
  _c.nNextPoll = _c.nT + c_nStablePoll
  local sSig = GridSig(GroundGrid(_c.x, _c.z)) .. "|" .. GridSig(GroundGrid(_c.x + c_nMirrorDxM, _c.z))
  _c.nSame = sSig == _c.sLastSig and _c.nSame + 1 or 0
  _c.sLastSig = sSig
  return sSig ~= _sSig0 and _c.nSame >= c_nStableTicks and require("PZ2Coop.TerrainSync").IsIdle()
end

local StepTerrainCase = function(_c)
  local sSig0 = GridSig(_c.tLoc0) .. "|" .. GridSig(_c.tMir0)
  if _c.sPhase == "tstroke" then
    local bSettled = _c.bStroked ~= nil and TerrainSettled(_c, sSig0)
    if not bSettled and _c.nT < c_nTerrainWait then
      return
    end
    _c.tLocEditGrid, _c.tMirEditGrid = GroundGrid(_c.x, _c.z), GroundGrid(_c.x + c_nMirrorDxM, _c.z)
    _c.nLocEdit = GridMaxDelta(_c.tLoc0, _c.tLocEditGrid)
    _c.nMirEdit = GridMaxDelta(_c.tMir0, _c.tMirEditGrid)
    _c.tSpyEdit = {nOps = _c.tSpy.nOps, nOff = _c.tSpy.nOff, nClears = _c.tSpy.nClears, bDirty = _c.tSpy.bDirty}
    _c.sEditSig, _c.bEditTimeout = _c.sLastSig, not bSettled
    _c.sPhase, _c.nSame = "tundo", 0
    ResetCaseClock(_c)
    _c.nNextPoll = c_nStablePoll
    local bOk, sErr = RequestUndoRedo(true)
    if not bOk then
      _c.sUndoErr = "undo: " .. tostring(sErr)
    end
    return
  end
  -- TER-03: Ctrl+Y after the undo must bring both grounds back to the edited shape.
  if _c.sPhase == "tredo" then
    local bRedoSettled = TerrainSettled(_c, _c.sUndoSig)
    if not bRedoSettled and _c.nT < c_nTerrainWait then
      return
    end
    local nLocR = GridMaxDelta(_c.tLocEditGrid, GroundGrid(_c.x, _c.z))
    local nMirR = GridMaxDelta(_c.tMirEditGrid, GroundGrid(_c.x + c_nMirrorDxM, _c.z))
    Record("mp_terrain_redo", nLocR <= c_nGroundTolCm and nMirR <= c_nGroundTolCm and _c.sRedoErr == nil,
      string.format("redoOffEditCm=host:%d mirror:%d tol=%d timeout=%s err=%s", nLocR, nMirR, c_nGroundTolCm,
        tostring(not bRedoSettled), tostring(_c.sRedoErr)))
    FinishMPCase(_c.bUndoPass, _c.sUndoDetail, _c.sUndoMeasure)
    return
  end
  local bSettled = TerrainSettled(_c, _c.sEditSig)
  if not bSettled and _c.nT < c_nTerrainWait then
    return
  end
  local nLocCm = GridMaxDelta(_c.tLoc0, GroundGrid(_c.x, _c.z))
  local nMirCm = GridMaxDelta(_c.tMir0, GroundGrid(_c.x + c_nMirrorDxM, _c.z))
  local bEdited = _c.bStroked == true and math.min(_c.nLocEdit, _c.nMirEdit) >= c_nTerrainEditMinCm
  local tE = _c.tSpyEdit
  Record("mp_terrain_outline", bEdited and not SpyLeft(tE) and not SpyLeft(_c.tSpy),
    string.format("afterEdit[%s] afterUndo[%s] stroked=%s", SpyText(tE), SpyText(_c.tSpy), tostring(_c.bStroked)))
  local bPass = bEdited and nLocCm <= c_nGroundTolCm and nMirCm <= c_nGroundTolCm and _c.sUndoErr == nil
  local sDetail = string.format("editCm=%d/%d undoLeftCm=host:%d mirror:%d tol=%d stroked=%s err=%s",
    _c.nLocEdit, _c.nMirEdit, nLocCm, nMirCm, c_nGroundTolCm, tostring(_c.bStroked), tostring(_c.sUndoErr))
  _c.bUndoPass, _c.sUndoDetail = bPass, sDetail
  _c.sUndoMeasure = sDetail .. string.format(" editTimeout=%s undoTimeout=%s", tostring(_c.bEditTimeout), tostring(not bSettled))
  _c.sUndoSig, _c.sPhase, _c.nSame = _c.sLastSig, "tredo", 0
  ResetCaseClock(_c)
  _c.nNextPoll = c_nStablePoll
  local bOk, sErr = RequestUndoRedo(false)
  if not bOk then
    _c.sRedoErr = "redo: " .. tostring(sErr)
  end
end

-- ---- TER-01 shape stamp undo / redo (mp_terrain_stamp_undo) -------------------------------------------------
-- One game's history cannot hold both ends of a loopback stamp, so the two roles run one after the other: the friend's
-- stamp, undo and redo packets are fed to TerrainSync; then the player's own stamp is journaled by the stamp mode's
-- hook and Ctrl+Z / Ctrl+Y must change this ground and send the matching packets.
local RunStampUndo = function(_c)
  local TerrainSync = require("PZ2Coop.TerrainSync")
  local Vector3 = require("Vector3")
  local Wait = function()
    local nT0 = _c.nT
    while _c.nT - nT0 < 3 or (not TerrainSync.IsIdle() and _c.nT - nT0 < 12) do
      coroutine.yield()
    end
  end
  local x, y, z = math.floor(_c.x * 100 + 0.5), math.floor(_c.y * 100 + 0.5), math.floor(_c.z * 100 + 0.5)
  local t0 = GroundGrid(_c.x, _c.z)
  local Off = function(_tGrid)
    return GridMaxDelta(_tGrid, GroundGrid(_c.x, _c.z))
  end
  local Feed = function(_tData)
    _tData.k, _tData.x, _tData.y, _tData.z, _tData.id = "terrain", x, y, z, 1
    TerrainSync.OnPacket({nType = 0x23, nSender = 9, tData = _tData})
    Wait()
  end

  Feed({op = "shapestamp", shape = "cube", sx = 600, sy = 400, sz = 600, fill = 1, ang = 0, yaw = 0, pitch = 0, roll = 0})
  local tStamped = GroundGrid(_c.x, _c.z)
  local nEdit = Off(t0)
  Feed({op = "stampundo"})
  local nFriendUndo = Off(t0)
  Feed({op = "stampredo"})
  local nFriendRedo = Off(tStamped)
  Feed({op = "stampundo"})

  local bDone = false
  require("PZ2Coop.BuildSync").QueueJob(function()
    local undo = api.undo
    local clh = api.world.GetWorldAPIs().editors:CreateUndoOperationsHierarchy()
    local oMove = clh:CreateTerrainShapeStamp("cube", Vector3:new(6, 4, 6), true, 0)
    oMove:SetTransform(require("TransformQ").FromOrPos(
      require("Quaternion").FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(_c.x, _c.y, _c.z)), {})
    local busyToken, previewToken = undo.PreviewChangeList(clh:GetFullUndoChangeList())
    while not undo.IsOperationComplete(busyToken) or undo.CanCommitPreview(previewToken) == nil do
      coroutine.yield()
    end
    local waitToken = undo.CommitPreview(previewToken)
    while not undo.IsOperationComplete(waitToken) do
      coroutine.yield()
    end
    undo.Checkpoint({sMode = "Terrain"})
    bDone = true
  end)
  Wait()
  local tSent = {}
  local fnSend = Bridge.SendOwnEdit
  Bridge.SendOwnEdit = function(_, _, _tData)
    table.insert(tSent, _tData.op)
  end
  -- The second GetX is the vanilla method's (after the hook's own): it stops there, before its telemetry send.
  local nReads = 0
  local tFake = {
    sShapeType = "cube",
    bFill = true,
    nWedgeAngle = 0,
    vSize = {
      GetX = function()
        nReads = nReads + 1
        global.assert(nReads == 1, "stop before vanilla")
        return 6
      end,
      GetY = function() return 4 end,
      GetZ = function() return 6 end,
    },
    lastCommittedTransform = require("TransformQ").FromOrPos(
      require("Quaternion").FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(_c.x, _c.y, _c.z)),
  }
  pcall(require("Editors.Terrain.TerrainShapeStampMode").FeaturePlaced, tFake)
  local nOwnEdit = Off(t0)
  local tOwn = GroundGrid(_c.x, _c.z)
  local bUndo, sUndo = RequestUndoRedo(true)
  Wait()
  local nOwnUndo = Off(t0)
  local bRedo, sRedo = RequestUndoRedo(false)
  Wait()
  local nOwnRedo = Off(tOwn)
  Bridge.SendOwnEdit = fnSend
  local sSent = table.concat(tSent, ",")
  local bPass = bDone and bUndo and bRedo and nEdit >= c_nTerrainEditMinCm and nOwnEdit >= c_nTerrainEditMinCm and
    math.max(nFriendUndo, nFriendRedo, nOwnUndo, nOwnRedo) <= c_nGroundTolCm and
    sSent == "shapestamp,stampundo,stampredo"
  FinishMPCase(bPass, string.format("friend edit=%d undoLeft=%d redoOff=%d own edit=%d undoLeft=%d redoOff=%d " ..
    "tol=%d sent=%s err=%s", nEdit, nFriendUndo, nFriendRedo, nOwnEdit, nOwnUndo, nOwnRedo, c_nGroundTolCm, sSent,
    tostring((not bUndo and sUndo) or (not bRedo and sRedo) or nil)))
end

-- ---- PERF-03 terrain burst coalescing benchmark (mp_terrain_burst_perf) -----------------------------------
local c_nTPerfPackets = 12
local c_nTPerfDabsPerPkt = 4
local c_nTPerfInterval = 0.10
local c_nTPerfSpanM = 20.0
local c_nTPerfMaxCommits = 5
local c_nTPerfMaxFrameS = 1.5
local c_nTPerfWait = 12.0

local StartTerrainPerfCase = function(_c)
  local TerrainSync = require("PZ2Coop.TerrainSync")
  _c.x = _c.x + (_c.tCase.nDxM or 0)
  _c.y = RaycastGroundY(_c.x, _c.z, 0)
  _c.tSpanBase = {
    left = RaycastGroundY(_c.x - c_nTPerfSpanM * 0.5, _c.z, 0) or _c.y,
    mid = RaycastGroundY(_c.x, _c.z, 0) or _c.y,
    right = RaycastGroundY(_c.x + c_nTPerfSpanM * 0.5, _c.z, 0) or _c.y,
  }
  local tSt = TerrainSync.GetStats and TerrainSync.GetStats() or {}
  _c.nCommits0 = tSt.nCommits or 0
  _c.nApplied0 = tSt.nDabsApplied or 0
  _c.nCoalesced0 = tSt.nDabsCoalesced or 0
  _c.tSpy = SpyTerrainPreview()
  _c.nSentPkts = 0
  _c.nNextSendAt = 0
  _c.nPrevFrameT = s.nStageTime
  _c.nMaxDt = 0
  _c.nSumDt = 0
  _c.nFrames = 0
  _c.sPhase = "tperf"
  ResetCaseClock(_c)
end

local StepTerrainPerfCase = function(_c)
  local TerrainSync = require("PZ2Coop.TerrainSync")
  local nDt = s.nStageTime - (_c.nPrevFrameT or s.nStageTime)
  _c.nPrevFrameT = s.nStageTime
  if nDt > 0 and nDt < 10 then
    _c.nMaxDt = math.max(_c.nMaxDt or 0, nDt)
    _c.nSumDt = (_c.nSumDt or 0) + nDt
    _c.nFrames = (_c.nFrames or 0) + 1
  end
  local nTotalDabs = c_nTPerfPackets * c_nTPerfDabsPerPkt
  if _c.nSentPkts < c_nTPerfPackets and _c.nT >= _c.nNextSendAt then
    local tDabs = {}
    local nYCm = math.floor(_c.y * 100 + 0.5)
    local nZCm = math.floor(_c.z * 100 + 0.5)
    local nPlaneYCm = math.floor((_c.y - 1.2) * 100 + 0.5)
    for j = 1, c_nTPerfDabsPerPkt do
      local nIdx = _c.nSentPkts * c_nTPerfDabsPerPkt + j
      local nX = _c.x - c_nTPerfSpanM * 0.5 + (nIdx - 1) * (c_nTPerfSpanM / (nTotalDabs - 1))
      local nXCm = math.floor(nX * 100 + 0.5)
      table.insert(tDabs, {
        op = "chisel", x = nXCm, y = nYCm, z = nZCm, sz = 500, int = 1000,
        dx = 0, dy = 1000, dz = 0, ox0 = nXCm, oy0 = nPlaneYCm, oz0 = nZCm,
      })
    end
    TerrainSync.OnPacket({nType = 0x23, nSender = 2, tData = {k = "terrain", dabs = tDabs}})
    _c.nSentPkts = _c.nSentPkts + 1
    _c.nNextSendAt = _c.nT + c_nTPerfInterval
    return
  end
  if _c.nSentPkts < c_nTPerfPackets then
    return
  end
  if not TerrainSync.IsIdle() and _c.nT < c_nTPerfWait then
    return
  end
  if _c.nIdleAt == nil then
    _c.nIdleAt = _c.nT
  end
  if _c.nT - _c.nIdleAt < 0.35 and _c.nT < c_nTPerfWait then
    return
  end
  local tSt = TerrainSync.GetStats and TerrainSync.GetStats() or {}
  local nCommits = (tSt.nCommits or 0) - (_c.nCommits0 or 0)
  local nApplied = (tSt.nDabsApplied or 0) - (_c.nApplied0 or 0)
  local nCoalesced = (tSt.nDabsCoalesced or 0) - (_c.nCoalesced0 or 0)
  local nDropL = math.floor(((_c.tSpanBase.left - (RaycastGroundY(_c.x - c_nTPerfSpanM * 0.5, _c.z, 0) or _c.tSpanBase.left)) * 100) + 0.5)
  local nDropM = math.floor(((_c.tSpanBase.mid - (RaycastGroundY(_c.x, _c.z, 0) or _c.tSpanBase.mid)) * 100) + 0.5)
  local nDropR = math.floor(((_c.tSpanBase.right - (RaycastGroundY(_c.x + c_nTPerfSpanM * 0.5, _c.z, 0) or _c.tSpanBase.right)) * 100) + 0.5)
  local nAvgMs = (_c.nFrames or 0) > 0 and (_c.nSumDt / _c.nFrames * 1000) or 0
  local nMaxMs = (_c.nMaxDt or 0) * 1000
  local bCovered = math.min(nDropL, nDropM, nDropR) >= 40
  local bBounded = nCommits >= 1 and nCommits <= c_nTPerfMaxCommits and (_c.nMaxDt or 0) <= c_nTPerfMaxFrameS
  local bCleanOutline = not SpyLeft(_c.tSpy)
  local bPass = TerrainSync.IsIdle() and bBounded and bCovered and bCleanOutline and (nApplied + nCoalesced) == nTotalDabs
  local sDetail = string.format("pkts=%d dabs=%d applied=%d merged=%d commits=%d/%d dropCm=%d/%d/%d avgMs=%.1f maxMs=%.1f t=%.2fs %s",
    _c.nSentPkts, nTotalDabs, nApplied, nCoalesced, nCommits, c_nTPerfMaxCommits, nDropL, nDropM, nDropR, nAvgMs, nMaxMs, _c.nT, SpyText(_c.tSpy))
  FinishMPCase(bPass, sDetail, sDetail)
end

-- P0 #2 (play test 2026-12-04): a friend deleted one roof piece of their building; the receiver deleted another group
-- whose centre sat nearer the delete packet, and the edited building was re-placed beside the old one (a duplicate).
-- Decoy D: an aquarium whose top piece a remote part delete removed. Target T: a full aquarium c_nGdelOffCm beside D's
-- centre. The delete names T's box size and member count at D's exact centre (a copy that landed off its target).
-- PASS: T gone, D and its missing top piece unchanged, one group fewer, every refund vPos finite and near the spot.
local c_nGdelOffCm = 12
local c_nGdelWait = 30.0
local c_nGdelCashM = 100

local GdelIdle = function(_c, _nCounter0, _sPattern)
  return Stat(_sPattern) > _nCounter0 and require("PZ2Coop.BuildSync").IsIdle() and _c.nT >= 2.0
end

local GdelGroupsNear = function(_tKey)
  local _, n = require("PZ2Coop.BuildSync").FindNear({x = _tKey.x, y = _tKey.y, z = _tKey.z, r = 20000}, true)
  return n or 0
end

local StartGroupDeleteCase = function(_c, _nX, _nY, _nZ)
  _c.tAt = {x = _nX, y = _nY + (s.mp.nAqHalfCm or 690), z = _nZ}
  _c.nCnt0 = AppliedGroups()
  require("PZ2Coop.BuildSync").OnPacket({sKind = "packet", nType = 0x20, sFile = Bridge.GetPrefix() .. "test_aquarium.bin",
    tData = {x = _c.tAt.x, y = _c.tAt.y, z = _c.tAt.z}})
  _c.sPhase = "gd_place"
  ResetCaseClock(_c)
end

local FinishGroupDeleteCase = function(_c, _bPass, _sDetail)
  if _c.fnCash ~= nil then
    pcall(function() api.messaging.UnregisterReceiver(api.messaging.MsgType_CashSpentMessage, _c.fnCash) end)
  end
  FinishMPCase(_bPass, _sDetail)
end

local StepGroupDeleteCase = function(_c)
  local BuildSync = require("PZ2Coop.BuildSync")
  local sg = api.world.GetWorldAPIs().scenery_group
  if _c.sPhase == "gd_place" then
    if not GdelIdle(_c, _c.nCnt0, "applied group=(%d+)") then
      if _c.nT >= c_nGdelWait then
        FinishGroupDeleteCase(_c, false, "decoy aquarium never applied")
      end
      return
    end
    _c.nD = BuildSync.FindNear({x = _c.tAt.x, y = _c.tAt.y, z = _c.tAt.z, r = 2000})
    _c.tD0 = _c.nD ~= nil and BuildSync.KeyOf(_c.nD) or nil
    local bOk, tMembers = pcall(function() return sg:GetGroupMembers(_c.nD) end)
    local tTop = nil
    for _, nPart in ipairs(bOk and type(tMembers) == "table" and tMembers or {}) do
      local tKey = BuildSync.KeyOf("p" .. nPart)
      if tKey ~= nil and (tTop == nil or tKey.y > tTop.tKey.y) then
        tTop = {nPart = nPart, tKey = tKey}
      end
    end
    if _c.tD0 == nil or tTop == nil then
      FinishGroupDeleteCase(_c, false, "decoy group or its top piece not found: group=" .. tostring(_c.nD))
      return
    end
    _c.tTop = tTop
    _c.nCnt0 = Stat("applied part delete=(%d+)")
    BuildSync.OnPacket({sKind = "packet", nType = 0x21, tData = {k = "p", n = tTop.tKey.sName, h = 0, r = 250,
      x = tTop.tKey.x, y = tTop.tKey.y, z = tTop.tKey.z}})
    _c.sPhase = "gd_roof"
    ResetCaseClock(_c)
  elseif _c.sPhase == "gd_roof" then
    if not GdelIdle(_c, _c.nCnt0, "applied part delete=(%d+)") then
      if _c.nT >= c_nGdelWait then
        FinishGroupDeleteCase(_c, false, "top piece delete never applied")
      end
      return
    end
    _c.tD = BuildSync.KeyOf(_c.nD)
    _c.bTopGone = BuildSync.KeyOf("p" .. _c.tTop.nPart) == nil
    if _c.tD == nil then
      FinishGroupDeleteCase(_c, false, "decoy group gone after its top piece was deleted")
      return
    end
    _c.tTAt = {x = _c.tD.x + c_nGdelOffCm, y = _c.tD.y, z = _c.tD.z}
    _c.nCnt0 = AppliedGroups()
    BuildSync.OnPacket({sKind = "packet", nType = 0x20, sFile = Bridge.GetPrefix() .. "test_aquarium.bin",
      tData = {x = _c.tTAt.x, y = _c.tTAt.y, z = _c.tTAt.z}})
    _c.sPhase = "gd_target"
    ResetCaseClock(_c)
  elseif _c.sPhase == "gd_target" then
    if not GdelIdle(_c, _c.nCnt0, "applied group=(%d+)") then
      if _c.nT >= c_nGdelWait then
        FinishGroupDeleteCase(_c, false, "target aquarium never applied")
      end
      return
    end
    local t0 = _c.tD0
    _c.nTg = BuildSync.FindNear({x = _c.tTAt.x, y = _c.tTAt.y, z = _c.tTAt.z, r = 250, ex = t0.ex, ey = t0.ey, ez = t0.ez,
      m = t0.nMembers})
    _c.tT = _c.nTg ~= nil and _c.nTg ~= _c.nD and BuildSync.KeyOf(_c.nTg) or nil
    if _c.tT == nil then
      FinishGroupDeleteCase(_c, false, "target group not found apart from the decoy: " .. tostring(_c.nTg))
      return
    end
    local tDel = {h = 0, x = _c.tD.x, y = _c.tD.y, z = _c.tD.z, r = 250, ex = _c.tT.ex, ey = _c.tT.ey, ez = _c.tT.ez,
      m = _c.tT.nMembers}
    -- The match before the fix (centre only): must be the decoy, or this case does not reproduce the play test.
    _c.nOldPick = BuildSync.FindNear({x = tDel.x, y = tDel.y, z = tDel.z, r = tDel.r})
    _c.nGroups0 = GdelGroupsNear(_c.tD)
    _c.tCash = {}
    _c.fnCash = function(_tMessages)
      for _, t in pairs(type(_tMessages) == "table" and _tMessages or {}) do
        pcall(function()
          if type(t) == "table" and type(t.nDelta) == "number" and t.nDelta > 0 and t.vPos ~= nil then
            table.insert(_c.tCash, {t.vPos:GetX(), t.vPos:GetY(), t.vPos:GetZ()})
          end
        end)
      end
    end
    pcall(function() api.messaging.RegisterReceiver(api.messaging.MsgType_CashSpentMessage, _c.fnCash) end)
    _c.nCnt0 = Stat("applied group delete=(%d+)")
    BuildSync.OnPacket({sKind = "packet", nType = 0x21, tData = tDel})
    _c.sPhase = "gd_delete"
    ResetCaseClock(_c)
  else
    if not GdelIdle(_c, _c.nCnt0, "applied group delete=(%d+)") and _c.nT < c_nGdelWait then
      return
    end
    local nDeleted = Stat("applied group delete=(%d+)") - _c.nCnt0
    local bTGone = BuildSync.KeyOf(_c.nTg) == nil
    local tDNow = BuildSync.KeyOf(_c.nD)
    local bDKept = tDNow ~= nil and tDNow.sSig == _c.tD.sSig
    local bTopGone = _c.bTopGone and BuildSync.KeyOf("p" .. _c.tTop.nPart) == nil
    local bOneLess = (tDNow ~= nil and GdelGroupsNear(_c.tD) or -1) == _c.nGroups0 - 1
    local nBadCash = 0
    for _, v in ipairs(_c.tCash) do
      local bFinite = v[1] == v[1] and v[2] == v[2] and v[3] == v[3] and math.abs(v[1]) < 1e7 and math.abs(v[2]) < 1e7 and
        math.abs(v[3]) < 1e7
      if not bFinite or math.abs(v[1] - _c.tD.x / 100) > c_nGdelCashM or math.abs(v[3] - _c.tD.z / 100) > c_nGdelCashM then
        nBadCash = nBadCash + 1
      end
    end
    local bOldWrong = _c.nOldPick == _c.nD
    local v = _c.tCash[1]
    FinishGroupDeleteCase(_c, bOldWrong and nDeleted == 1 and bTGone and bDKept and bTopGone and bOneLess and
      #_c.tCash >= 1 and nBadCash == 0,
      string.format("oldPickWasDecoy=%s deleted=%d targetGone=%s decoyKept=%s topGone=%s groups=%d->%d refunds=%d badVPos=%d vPos=%s",
        tostring(bOldWrong), nDeleted, tostring(bTGone), tostring(bDKept), tostring(bTopGone), _c.nGroups0,
        tDNow ~= nil and GdelGroupsNear(_c.tD) or -1, #_c.tCash, nBadCash,
        v and string.format("(%.2f,%.2f,%.2f)", v[1], v[2], v[3]) or "nil"))
  end
end

-- P1-B bug 3 (play test): a staff gate placed on an aquarium never showed on the friend's side. The acrylic ring is
-- built on both sides first (loopback off, as if synced long ago), then the player places the aquariumentrance with
-- loopback on. PASS: the mirror ring gains exactly one AquariumEntrance and forms an aquarium habitat.
-- The detail names the failing half: sent=0 is detection (suspect A), sent>0 with no gate is the apply (suspect B).
local c_nAqSizeM, c_nAqWallM = 12, 5.5
local c_nAqSettleS = 6.0 -- past RegionSync's doubt window (3 s) after the remote ring applies
local c_nAqGateWait = 40.0

local AqRing = function(_x, _y, _z)
  local n, h = c_nAqSizeM, c_nAqWallM
  local p1 = MakePost(_x, _y, _z, 1, 0, "Acrylic", h)
  local p2 = MakePost(_x + n, _y, _z, 0, 1, "Acrylic", h)
  local p3 = MakePost(_x + n, _y, _z + n, -1, 0, "Acrylic", h)
  local p4 = MakePost(_x, _y, _z + n, 0, -1, "Acrylic", h)
  require("PZ2Coop.RegionSync").OnPacket({nType = 0x22, tData = {k = "fence", mode = "pieces", n = 8, ox = 0,
    x0 = math.floor((_x - 3) * 100), y0 = math.floor((_y - 5) * 100), z0 = math.floor((_z - 3) * 100),
    x1 = math.floor((_x + n + 3) * 100), y1 = math.floor((_y + h + 3) * 100), z1 = math.floor((_z + n + 3) * 100),
    posts = Arr(p1, p2, p3, p4), panels = Arr(MakePanel(1, 2, p1, p2, "Acrylic"), MakePanel(2, 3, p2, p3, "Acrylic"),
      MakePanel(3, 4, p3, p4, "Acrylic"), MakePanel(4, 1, p4, p1, "Acrylic"))}})
end

-- AquariumEntrance props of habitats inside the ring at _x.._x+size, and whether one of them is an aquarium.
local AqGates = function(_x, _z)
  local tW = api.world.GetWorldAPIs()
  local nGates, bAq = 0, false
  pcall(function()
    for _, nEnt in pairs(tW.facilities:GetAllHabitatsEntityIDs() or {}) do
      local tObjects = tW.habitatboundary:GetBoundaryObjectsForHabitat(tW.habitat:GetHabitatIDFromEntityID(nEnt)) or {}
      for oProp in pairs(tObjects.tAttachableProps or {}) do
        local d = oProp:GetAllData()
        local gx, gz = d.vPos:GetX(), d.vPos:GetZ()
        if gx >= _x - 1 and gx <= _x + c_nAqSizeM + 1 and gz >= _z - 1 and gz <= _z + c_nAqSizeM + 1 then
          if string.lower(tostring(d.sPropName)) == "aquariumentrance" then
            nGates = nGates + 1
          end
          bAq = bAq or tW.habitat:IsAquarium(nEnt) == true
        end
      end
    end
  end)
  return nGates, bAq
end

-- The player's staff gate on the ring's south wall, committed the way HabitatBoundaryEditMode commits one.
local PlaceAqGate = function(_c)
  local Vector3 = require("Vector3")
  require("PZ2Coop.BuildSync").QueueJob(function()
    local tW = api.world.GetWorldAPIs()
    local x, y, z = _c.x + c_nAqSizeM / 2, _c.y, _c.z
    local h = tW.editors:CreateUndoOperationsHierarchy()
    pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
    h:SetPerformTerrainModificationsModifyVolumes(false)
    local cl = h:GetHabitatBoundaryChangeList()
    h:BeginVolumeModificationsBlock()
    local bPlaced, sErr = pcall(function()
      tW.habitatboundary:PlaceAttachableProp("aquariumentrance", {oHabitatBoundaryChangeList = cl,
        vPlacePoint = Vector3:new(x, y, z), vFacingDirection = Vector3:new(0, 0, -1),
        vRayStart = Vector3:new(x, y + 1.5, z - 8), vRayDir = Vector3:new(0, 0, 1),
        nSmoothness = 0, nPanelMode = 0, nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0,
        nWindowCutDistFromTop = 0, nBoundaryExtraFlags = 0, nTopRelativeHeight = c_nAqWallM,
        nTopWorldHeight = y + c_nAqWallM, bTopHeightWorldRelative = false, bBottomHeightWorldRelative = false,
        bUseHeightDeadZones = false, nDeadZoneRange = 0.25, bAlignMultiSelectHeights = false,
        sBoundaryType = "Acrylic", sHabitatType = "Aquarium"})
    end)
    cl:RefreshAdjacentPosts()
    h:EndVolumeModificationsBlock()
    tW.habitatboundary:AddCashDeltaOperation(cl, false)
    local undo = api.undo
    local busyToken, previewToken = undo.PreviewChangeList(h:GetFullUndoChangeList())
    while not undo.IsOperationComplete(busyToken) do
      coroutine.yield()
    end
    h:BeginVolumeModificationsBlock()
    h:SetPerformTerrainModificationsModifyVolumes(true)
    h:EndVolumeModificationsBlock()
    local bCan = undo.CanCommitPreview(previewToken)
    while bCan == nil do
      coroutine.yield()
      bCan = undo.CanCommitPreview(previewToken)
    end
    local waitToken = bCan and undo.CommitPreview(previewToken) or undo.CancelPreview(previewToken)
    while not undo.IsOperationComplete(waitToken) do
      coroutine.yield()
    end
    if bCan then
      undo.Checkpoint({sMode = "PZ2CoopTest"})
    end
    _c.sGate = bPlaced and tostring(bCan) or ("place error " .. tostring(sErr))
  end)
end

local FenceSends = function()
  return Stat("sent fence pieces=(%d+)") + Stat("sent fence region=(%d+)")
end

local FenceApplies = function()
  return Stat("applied fence region=(%d+)") + Stat("applied open fence=(%d+)")
end

-- mp_fence_undo: after the gate stands on both sides, Ctrl+Z must take it off both rings and Ctrl+Y put it back on
-- both; each step ends once both rings show it and the sync went idle, capped at c_nAqGateWait.
local RingLakes = function(_x, _y, _z)
  local Vector3 = require("Vector3")
  local gt = api.world.GetWorldAPIs().gameterrain
  local bOk, tLakes = pcall(gt.FindLakesWithSphereCheck, gt, Vector3:new(_x, _y, _z), 8)
  local n = 0
  for _ in ipairs(bOk and type(tLakes) == "table" and tLakes or {}) do
    n = n + 1
  end
  return n
end

local StepAqGateUndo = function(_c)
  local xm = _c.x + c_nMirrorDxM
  local nGates, nMirGates = AqGates(_c.x, _c.z), AqGates(xm, _c.z)
  local nWant = _c.sPhase == "ag_undo" and 0 or 1
  local bThere = nGates == nWant and nMirGates == _c.nMirGates0 + nWant and require("PZ2Coop.BuildSync").IsIdle() and
    not Bridge.IsApplying()
  if not bThere and _c.nT < c_nAqGateWait then
    return
  end
  table.insert(_c.tSeen, string.format("%s own=%d mirror=%d lakes=%d/%d t=%.1fs", _c.sPhase == "ag_undo" and "undo" or
    "redo", nGates, nMirGates - _c.nMirGates0, RingLakes(_c.x, _c.y, _c.z), RingLakes(xm, _c.y, _c.z), _c.nT))
  _c.bAll = _c.bAll and bThere
  if _c.sPhase == "ag_undo" and _c.bAll then
    local bOk, sErr = RequestUndoRedo(false)
    if not bOk then
      _c.sUndoErr = tostring(sErr)
    end
    _c.sPhase = "ag_redo"
    ResetCaseClock(_c)
    return
  end
  -- Undo/redo replays send their packet without counting it; a counted send after the gate's would be an echo or a
  -- re-detection of the replayed fence.
  local nSent = FenceSends() - _c.nSent0
  FinishMPCase(_c.bAll and _c.sUndoErr == nil and nSent == 1, string.format("%s | %s detectedFenceSends=%d (want 1) err=%s",
    _c.sGateDetail, table.concat(_c.tSeen, " | "), nSent, tostring(_c.sUndoErr)))
end

local StepAqGateCase = function(_c)
  local xm = _c.x + c_nMirrorDxM
  if _c.sPhase == "ag_undo" or _c.sPhase == "ag_redo" then
    StepAqGateUndo(_c)
    return
  end
  if _c.sPhase == "ag_walls" then
    local _, nL = CountFenceInBox(_c.x + c_nAqSizeM / 2, _c.y, _c.z + c_nAqSizeM / 2, c_nAqSizeM + 4)
    local _, nLm = CountFenceInBox(xm + c_nAqSizeM / 2, _c.y, _c.z + c_nAqSizeM / 2, c_nAqSizeM + 4)
    if nL < 4 or nLm < 4 or not require("PZ2Coop.BuildSync").IsIdle() or _c.nT < c_nAqSettleS then
      if _c.nT >= 30.0 then
        FinishMPCase(false, string.format("acrylic rings not built: panels=%d mirror=%d", nL, nLm))
      end
      return
    end
    _c.nMirGates0 = AqGates(xm, _c.z)
    _c.nSent0, _c.nApplied0 = FenceSends(), FenceApplies()
    Bridge.SetLoopback(true)
    if _c.tCase.bPieces then
      rawset(global, "PZ2COOP_TEST_FENCE_PIECES", true)
    end
    PlaceAqGate(_c)
    _c.sPhase = "ag_gate"
    ResetCaseClock(_c)
    return
  end
  local nMirGates, bMirAq = AqGates(xm, _c.z)
  if (_c.sGate == nil or nMirGates <= _c.nMirGates0 or not require("PZ2Coop.BuildSync").IsIdle()) and
      _c.nT < c_nAqGateWait then
    return
  end
  -- mp_fence_undo: the player undoes once the gate edit synced in full, the aquarium's own fill included (it fills
  -- itself a moment after its walls close; that fill is part of the edit's undo step).
  if _c.tCase.bUndo and _c.nT < c_nAqGateWait and (RingLakes(_c.x, _c.y, _c.z) == 0 or
      RingLakes(xm, _c.y, _c.z) ~= RingLakes(_c.x, _c.y, _c.z) or not require("PZ2Coop.WaterSync").IsIdle()) then
    return
  end
  local nGates, bAq = AqGates(_c.x, _c.z)
  local nSent, nApplied = FenceSends() - _c.nSent0, FenceApplies() - _c.nApplied0
  local sStage = nSent == 0 and "A:not sent" or (nApplied == 0 and "B:not applied" or
    (nMirGates == _c.nMirGates0 + 1 and "ok" or "B:applied without gate"))
  local bGate = _c.sGate == "true" and nGates == 1 and bAq and nMirGates == _c.nMirGates0 + 1 and bMirAq
  local sDetail = string.format("committed=%s localGates=%d localAq=%s mirrorGates=%d->%d mirrorAq=%s sent=%d applied=%d stage=%s t=%.1fs",
    tostring(_c.sGate), nGates, tostring(bAq), _c.nMirGates0, nMirGates, tostring(bMirAq), nSent, nApplied, sStage, _c.nT)
  if _c.tCase.bUndo and bGate then
    _c.sGateDetail, _c.tSeen, _c.bAll = sDetail .. string.format(" lakes=%d/%d", RingLakes(_c.x, _c.y, _c.z),
      RingLakes(_c.x + c_nMirrorDxM, _c.y, _c.z)), {}, true
    local bOk, sErr = RequestUndoRedo(true)
    _c.sUndoErr = not bOk and tostring(sErr) or nil
    _c.sPhase = "ag_undo"
    ResetCaseClock(_c)
    return
  end
  FinishMPCase(bGate, sDetail)
end

-- P1-B bug 2 (play test): a large blueprint a friend placed sat misaligned on the other PC. The player's own placement
-- of test_aquarium.bin at yaw c_nRotYaw goes out on the real sender route (one group, loopback on). PASS: every member
-- part of the copy sits within c_nRotTolCm of its original shifted c_nMirrorDxM east (offset AND rotation).
local c_nRotYaw = 0.65 -- rad, ~37 deg: not a multiple of any snap angle
local c_nRotTolCm = 5
local c_nRotWait = 40.0

-- Member part positions (cm) of the building group nearest _x, _y, _z (cm).
local GroupParts = function(_x, _y, _z)
  local BuildSync = require("PZ2Coop.BuildSync")
  local nGroup = BuildSync.FindNear({x = _x, y = _y, z = _z, r = 30000}, true)
  local tOut = {}
  local bOk, tMembers = pcall(function() return api.world.GetWorldAPIs().scenery_group:GetGroupMembers(nGroup) end)
  for _, nPart in ipairs(nGroup ~= nil and bOk and type(tMembers) == "table" and tMembers or {}) do
    local tKey = BuildSync.KeyOf("p" .. nPart)
    if tKey ~= nil then
      table.insert(tOut, {tKey.x, tKey.y, tKey.z})
    end
  end
  return tOut, nGroup
end

-- World positions (cm) of every scenery entity within _nR m of _x, _z (m): a premade spans several groups.
local SceneryNear = function(_x, _y, _z, _nR)
  local Vector3 = require("Vector3")
  local tW = api.world.GetWorldAPIs()
  local sp = tW.spatial
  local tOut = {}
  for _, e in ipairs(sp:SphereQuery(Vector3:new(_x, _y, _z), _nR, (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0),
      0, 8000) or {}) do
    local bOk, v = pcall(function() return tW.transform:CalculateWorldTransform(e):GetPos() end)
    if bOk and v ~= nil then
      local nSc, sPartName = 1.0, ""
      pcall(function()
        local pid = tW.scenery_puppets and tW.scenery_puppets:EntityIDToPlacementID(e) or nil
        if pid ~= nil and tW.scenery ~= nil then
          local tSc = tW.scenery.GetPartScaleData and tW.scenery:GetPartScaleData(pid) or nil
          if type(tSc) == "table" and type(tSc.nScale) == "number" then
            nSc = tSc.nScale
          end
          local sNm = tW.scenery.GetPartName and tW.scenery:GetPartName(pid) or nil
          if type(sNm) == "string" then
            sPartName = sNm
          end
        end
      end)
      table.insert(tOut, {v:GetX() * 100, v:GetY() * 100, v:GetZ() * 100, nSc, sPartName})
    end
  end
  return tOut
end

-- P1-C a: the friend's guest spawner part (fac_guest_spawnercoach, as a Sandbox zoo holds it) applied at the mirror spot.
local c_nSpawnerWait = 20.0

local SpawnPoints = function()
  local tOut = {}
  local park = api.world.GetWorldAPIs().park
  for _, e in pairs(park:GetSpawnPoints() or {}) do
    tOut[e] = park:IsSpawnPointOpen(e) == true
  end
  return tOut
end

local StartSpawnerCase = function(_c, _nX, _nY, _nZ)
  _nX = _nX + (_c.tCase.nDxM or 0) * 100
  _c.tSpawn0 = SpawnPoints()
  _c.nRejected0 = Stat("rejected part=(%d+)")
  if _c.tCase.bBadFirst then
    require("PZ2Coop.BuildSync").OnPacket({sKind = "packet", nType = 0x20, tData = {k = "p", n = "Guest_Spawner",
      x = _nX + c_nMirrorDxM * 100 - 600, y = _nY, z = _nZ, yaw = 0, pitch = 0, roll = 0}})
  end
  require("PZ2Coop.BuildSync").OnPacket({sKind = "packet", nType = 0x20, tData = {k = "p", n = "fac_guest_spawnercoach",
    x = _nX + c_nMirrorDxM * 100, y = _nY, z = _nZ, yaw = 0, pitch = 0, roll = 0}})
  _c.sPhase = "sp_wait"
  ResetCaseClock(_c)
end

local StepSpawnerCase = function(_c)
  local nNew, nOpen, sNew = 0, 0, ""
  for e, bOpen in pairs(SpawnPoints()) do
    if _c.tSpawn0[e] == nil then
      nNew, nOpen, sNew = nNew + 1, nOpen + (bOpen and 1 or 0), sNew .. " " .. tostring(e) .. "=" .. tostring(bOpen)
    end
  end
  if nNew == 0 and _c.nT < c_nSpawnerWait then
    return
  end
  local nEnt = 0
  pcall(function()
    for e in pairs(SpawnPoints()) do
      if _c.tSpawn0[e] == nil then
        for _ in pairs(api.world.GetWorldAPIs().park:GetParkEntrancesCloseToSpawn(e) or {}) do nEnt = nEnt + 1 end
      end
    end
  end)
  local nRejected = Stat("rejected part=(%d+)") - _c.nRejected0
  local bRejectOk = (_c.tCase.bBadFirst and 1 or 0) == nRejected
  FinishMPCase(nNew == 1 and nOpen == 1 and bRejectOk,
    string.format("newSpawnPoints=%d open=%d rejected=%d entrancesNear=%d parkOpen=%s [%s ] t=%.1fs",
    nNew, nOpen, nRejected, nEnt, tostring(api.world.GetWorldAPIs().park:IsParkOpenForGuests()), sNew, _c.nT))
end

-- mp_spawner_toggle: own spawner at the spot, the friend's copy +50 m; both arrive through the remote route (sent
-- nowhere), then the own one is toggled the way its info panel does (park:SetSpawnPointOpen).
local c_nToggleWait = 10.0
local c_nToggleCache = 2.5 -- past OpenSync's 1 s poll, so both spawners are known before the player toggles
local c_nToggleEchoS = 2.0 -- two more polls: a bounced packet would be sent by now

local StartSpawnerToggleCase = function(_c, _nX, _nY, _nZ)
  _nX = _nX + (_c.tCase.nDxM or 0) * 100
  _c.tSpawn0 = SpawnPoints()
  _c.nOwnX = _nX
  for _, nX in ipairs({_nX, _nX + c_nMirrorDxM * 100}) do
    require("PZ2Coop.BuildSync").OnPacket({sKind = "packet", nType = 0x20, tData = {k = "p", n = "fac_guest_spawnercoach",
      x = nX, y = _nY, z = _nZ, yaw = 0, pitch = 0, roll = 0}})
  end
  _c.sPhase = "spt_place"
  ResetCaseClock(_c)
end

local StepSpawnerToggleCase = function(_c)
  local park = api.world.GetWorldAPIs().park
  local tW = api.world.GetWorldAPIs()
  if _c.sPhase == "spt_place" then
    local tNew = {}
    for e in pairs(SpawnPoints()) do
      if _c.tSpawn0[e] == nil then
        local bOk, v = pcall(function() return tW.transform:CalculateWorldTransform(e):GetPos() end)
        if bOk and v ~= nil then
          table.insert(tNew, {e = e, x = v:GetX() * 100})
        end
      end
    end
    if #tNew < 2 and _c.nT < c_nSpawnerWait then
      return
    end
    for _, t in ipairs(tNew) do
      if math.abs(t.x - _c.nOwnX) < 100 then
        _c.eOwn = t.e
      elseif math.abs(t.x - (_c.nOwnX + c_nMirrorDxM * 100)) < 100 then
        _c.eMirror = t.e
      end
    end
    if _c.eOwn == nil or _c.eMirror == nil then
      FinishMPCase(false, string.format("spawners not placed: new=%d own=%s mirror=%s", #tNew, tostring(_c.eOwn),
        tostring(_c.eMirror)))
      return
    end
    _c.sPhase = "spt_cache"
    ResetCaseClock(_c)
  elseif _c.sPhase == "spt_cache" then
    if _c.nT < c_nToggleCache then
      return
    end
    _c.bMirror0 = park:IsSpawnPointOpen(_c.eMirror) == true
    _c.nSent0 = Stat("sent spawn open=(%d+)")
    Bridge.SetLoopback(true)
    park:SetSpawnPointOpen(_c.eOwn, false)
    _c.sPhase = "spt_close"
    ResetCaseClock(_c)
  elseif _c.sPhase == "spt_close" then
    local bMirror = park:IsSpawnPointOpen(_c.eMirror) == true
    if bMirror and _c.nT < c_nToggleWait then
      return
    end
    _c.bClosedSeen, _c.nCloseT = not bMirror, _c.nT
    park:SetSpawnPointOpen(_c.eOwn, true)
    _c.sPhase = "spt_open"
    ResetCaseClock(_c)
  elseif _c.sPhase == "spt_open" then
    local bMirror = park:IsSpawnPointOpen(_c.eMirror) == true
    if _c.nOpenT == nil and bMirror then
      _c.nOpenT = _c.nT
    end
    if (_c.nOpenT == nil and _c.nT < c_nToggleWait) or (_c.nOpenT ~= nil and _c.nT - _c.nOpenT < c_nToggleEchoS) then
      return
    end
    local bOwn = park:IsSpawnPointOpen(_c.eOwn) == true
    local nSent = Stat("sent spawn open=(%d+)") - _c.nSent0
    FinishMPCase(_c.bMirror0 and _c.bClosedSeen and bMirror and bOwn and nSent == 2,
      string.format("mirrorBefore=%s mirrorClosed=%s (%.1fs) mirrorReopened=%s (%s s) ownOpen=%s sent=%d applied=%d",
        tostring(_c.bMirror0), tostring(_c.bClosedSeen), _c.nCloseT, tostring(bMirror), tostring(_c.nOpenT), tostring(bOwn),
        nSent, Stat("applied spawn open=(%d+)")))
  end
end

local c_tRotPremades = {107, 118, 121} -- SO restaurant, SO building, SO decorative (build_queue's fallbacks)
local c_tScalePremades = {121, 118, 107, 1, 2, 3, 4, 5, 10, 11, 12, 15, 20, 25, 30, 40, 50, 60, 70, 80, 90, 100}

-- The player's premade commit exactly as BlueprintPlacementMode does it (CreateNew origin set-up, check hook, commit,
-- placed hook); true when it landed.
local CommitRotatedPremade = function(_c, _nID)
  local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
  local BuildSync = require("PZ2Coop.BuildSync")
  local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
  local SceneryUtils = require("Editors.Scenery.Utils.SceneryUtils")
  local undo, tW = api.undo, api.world.GetWorldAPIs()
  local bFile, sFile = pcall(Mode._GetBlueprintFileFromDatabase, nil, _nID)
  local h = tW.editors:CreateUndoOperationsHierarchy()
  pcall(function()
    h:SetPerformTerrainModificationsModifyVolumes(false)
    local op = h:GetTerrainEditOperation()
    tW.gameterrain:SetTerrainEditOpCollisionFlags(op, false, false, false, false, false,
      tW.gameterrain.CheckLakesMode_Off or 0, false)
    tW.gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
  end)
  local LSM = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
  if not bFile or type(sFile) ~= "string" or not LSM:LoadBlueprintFromFile(sFile) then
    return false
  end
  while not h:IsLoadedBlueprintReadyForEditing() do
    coroutine.yield()
  end
  local mo = h:CreateCompositeObject({})
  h:AddBlueprintToCompositeObject(mo)
  if _c.tCase.nScale ~= nil then
    local bCanSc = false
    pcall(function() bCanSc = mo.CanScale ~= nil and mo:CanScale() == true end)
    if not bCanSc then
      return false
    end
  end
  local bHabGate = false
  pcall(function() bHabGate = mo.ContainsHabitatBoundary ~= nil and mo:ContainsHabitatBoundary() == true end)
  pcall(function()
    local nAlign = (bHabGate and mo.CompositeAlignmentType_HabitatGate) or mo.CompositeAlignmentType_ItemAligned
    if nAlign ~= nil then
      mo:DecayCompositeAlignmentType(nAlign)
    end
  end)
  pcall(SceneryUtils.SetInitialBoundingBoxPlacement, mo)
  mo:SetCompositeOriginToOBBCentre()
  pcall(function() mo:AlignCompositeRotation() end)
  local nYaw = _c.tCase.nYaw or c_nRotYaw
  local nPlaceY = _c.tAt.y / 100
  if _c.tCase.bGroundSnap then
    pcall(function()
      local vCtl = mo:GetControlPoint(Vector3:new(0, -1, 0))
      local vCur = mo:GetPosition()
      if vCtl ~= nil and vCur ~= nil then
        -- Add +6 m clearance when terrain-sinking aviaries reach below the flat zoo's shallow bedrock.
        nPlaceY = _c.y + (vCur:GetY() - vCtl:GetY()) + (_c.tCase.nLiftM or 0)
        _c.tAt.y = math.floor(nPlaceY * 100 + 0.5)
      end
    end)
  end
  local qOr = Quaternion.FromYawPitchRoll(Vector3:new(nYaw, 0, 0))
  mo:SetTransform(TransformQ.FromOrPos(qOr, Vector3:new(_c.tAt.x / 100, nPlaceY, _c.tAt.z / 100)), {})
  if _c.tCase.nScale ~= nil then
    pcall(function() mo:SetScale(_c.tCase.nScale, {}) end)
  end
  local busy, preview = undo.PreviewChangeList(h:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do
    coroutine.yield()
  end
  pcall(function()
    if h.SetCanCommitResultModifyVolumes ~= nil then h:SetCanCommitResultModifyVolumes(true) end
  end)
  -- Match SingleFeatureUndoablePlacementModeBase._Preview: update transform on the live preview before commit check.
  mo:SetTransform(TransformQ.FromOrPos(qOr, Vector3:new(_c.tAt.x / 100, nPlaceY, _c.tAt.z / 100)), {})
  BuildSync.VanillaPlacementCommitStep(h, mo)
  local bCan = undo.CanCommitPreview(preview)
  while bCan == nil do
    coroutine.yield()
    bCan = undo.CanCommitPreview(preview)
  end
  if not bCan then
    local bR, tR = pcall(undo.GetCommitFailReasons, preview)
    local tNames = {}
    for k, v in pairs(bR and type(tR) == "table" and tR or {}) do
      if v then table.insert(tNames, tostring(k)) end
    end
    Log(_c.sName .. ": local commit refused for " .. _nID .. " reasons=" .. table.concat(tNames, ","))
  end
  if bCan then
    BuildSync.NotePremadeCommit({blueprintID = _nID}, mo)
  end
  local wait = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
  while not undo.IsOperationComplete(wait) do
    coroutine.yield()
  end
  undo.Checkpoint({sMode = "PZ2CoopTest"})
  if bCan then
    BuildSync.SendPremade()
  end
  return bCan == true
end

local StartRotatedCase = function(_c, _nX, _nY, _nZ)
  local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
  local BuildSync = require("PZ2Coop.BuildSync")
  local nX = _nX + (_c.tCase.nDxM or 0) * 100
  _c.tAt = {x = nX, y = _nY + (s.mp.nAqHalfCm or 867), z = _nZ}
  _c.nGroups0, _c.nSent0 = AppliedGroups(), Stat("sent group=(%d+)")
  _c.nPre0, _c.nPreApplied0 = Stat("sent premade=(%d+)"), Stat("applied premade=(%d+)")
  Bridge.SetLoopback(true)
  if _c.tCase.bPremade then
    _c.tAt.y = _nY + (_c.tCase.nYOffCm or 300)
    if _c.tCase.bUndo then
      _c.tGround0 = GroundGrid(_c.tAt.x / 100, _c.tAt.z / 100)
      _c.tGroundM0 = GroundGrid(_c.tAt.x / 100 + c_nMirrorDxM, _c.tAt.z / 100)
    end
    local tCandidates = _c.tCase.tPremadeIDs or (_c.tCase.nScale ~= nil and c_tScalePremades or c_tRotPremades)
    BuildSync.QueueJob(function()
      for _, nID in ipairs(tCandidates) do
        local bRun, bOk = pcall(CommitRotatedPremade, _c, nID)
        if bRun and bOk then
          _c.nPremade, _c.sPlaced = nID, "true"
          return
        end
        Log(_c.sName .. ": blueprint " .. nID .. " ran=" .. tostring(bRun) .. " " .. tostring(bOk))
      end
      _c.sPlaced = "no premade landed"
    end)
    _c.sPhase = "rot_wait"
    ResetCaseClock(_c)
    return
  end
  BuildSync.QueueJob(function()
    local undo, tW = api.undo, api.world.GetWorldAPIs()
    local h = tW.editors:CreateUndoOperationsHierarchy()
    local LSM = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
    if not LSM:LoadBlueprintFromFile(Bridge.GetPrefix() .. "test_aquarium.bin") then
      _c.sPlaced = "load failed"
      return
    end
    while not h:IsLoadedBlueprintReadyForEditing() do
      coroutine.yield()
    end
    local mo = h:CreateCompositeObject({})
    h:AddBlueprintToCompositeObject(mo)
    mo:SetCompositeOriginToOBBCentre()
    mo:SetTransform(TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(_c.tCase.nYaw or c_nRotYaw, 0, 0)),
      Vector3:new(_c.tAt.x / 100, _c.tAt.y / 100, _c.tAt.z / 100)), {})
    local busy, preview = undo.PreviewChangeList(h:GetFullUndoChangeList())
    while not undo.IsOperationComplete(busy) do
      coroutine.yield()
    end
    BuildSync.VanillaPlacementCommitStep(h, mo)
    local bCan = undo.CanCommitPreview(preview)
    while bCan == nil do
      coroutine.yield()
      bCan = undo.CanCommitPreview(preview)
    end
    local wait = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
    while not undo.IsOperationComplete(wait) do
      coroutine.yield()
    end
    undo.Checkpoint({sMode = "PZ2CoopTest"})
    _c.sPlaced = tostring(bCan)
  end)
  _c.sPhase = "rot_wait"
  ResetCaseClock(_c)
end

-- Habitat walls (posts, panels, nets) within _nR m of _x, _y, _z (m).
local BoundaryNear = function(_x, _y, _z, _nR)
  local Vector3 = require("Vector3")
  local sp = api.world.GetWorldAPIs().spatial
  local n = 0
  for _ in ipairs(sp:SphereQuery(Vector3:new(_x, _y, _z), _nR, sp.Flag_HabitatBoundary or 0, 0, 8000) or {}) do
    n = n + 1
  end
  return n
end

-- The same hits by kind, as text: shapes per kind, distinct objects in brackets.
local BoundaryKinds = function(_x, _y, _z, _nR)
  local Vector3 = require("Vector3")
  local tW = api.world.GetWorldAPIs()
  local c_tKinds = {"panel", "post", "prop", "pillar", "roof", "other"}
  local tN, tD, tSeen = {}, {}, {}
  for _, e in ipairs(tW.spatial:SphereQuery(Vector3:new(_x, _y, _z), _nR, tW.spatial.Flag_HabitatBoundary or 0, 0, 8000) or {}) do
    local nKind, nOwner = 6, e
    local bUp, nUp = pcall(function() return tW.transform:GetParent(e) end)
    for _, nTry in ipairs({bUp and nUp or e, e}) do
      local t = table.pack(pcall(function() return tW.habitatboundary:GetBoundaryObjectFromEntity(nTry) end))
      if t[1] and t[2] and nKind == 6 then
        for i = 1, 5 do
          if t[i + 2] ~= nil and nKind == 6 then nKind, nOwner = i, nTry end
        end
      end
    end
    tN[nKind] = (tN[nKind] or 0) + 1
    if not tSeen[nOwner] then
      tSeen[nOwner] = true
      tD[nKind] = (tD[nKind] or 0) + 1
    end
  end
  local tText = {}
  for i, sKind in ipairs(c_tKinds) do
    if tN[i] ~= nil then table.insert(tText, sKind .. "=" .. tN[i] .. "(" .. tD[i] .. ")") end
  end
  return table.concat(tText, " ")
end

-- The premade's scenery on the player's side and on the friend's (+c_nMirrorDxM) side.
local PremadeSides = function(_c)
  local x, y, z = _c.tAt.x / 100, _c.tAt.y / 100, _c.tAt.z / 100
  local nRad = _c.tCase.nRadiusM or 24
  local tOrig, tCopy = SceneryNear(x, y, z, nRad), SceneryNear(x + c_nMirrorDxM, y, z, nRad)
  if _c.tCase.bSplitMidX then
    local nMidCm = _c.tAt.x + c_nMirrorDxM * 50
    local FilterSide = function(_t, _bRight)
      local tOut = {}
      for _, p in ipairs(_t) do
        if (_bRight and p[1] >= nMidCm) or (not _bRight and p[1] < nMidCm) then
          table.insert(tOut, p)
        end
      end
      return tOut
    end
    tOrig, tCopy = FilterSide(tOrig, false), FilterSide(tCopy, true)
  end
  return tOrig, tCopy
end

-- BLD-19: one Ctrl+Z of the placed habitat premade removes its scenery and walls and restores the ground, on the
-- player's side and on the friend's (mirror) side. The walls are counted within 24 m (the ~44 m narrow axis lies
-- along X, so the two spots 50 m apart never share a wall).
local c_nPremadeUndoWait = 40.0
local c_nPremadeUndoGroundCm = 10
local c_nPremadeWallR = 24
local StepPremadeUndo = function(_c)
  local BuildSync = require("PZ2Coop.BuildSync")
  local x, y, z = _c.tAt.x / 100, _c.tAt.y / 100, _c.tAt.z / 100
  local tOrig, tCopy = PremadeSides(_c)
  local nWalls, nWallsM = BoundaryNear(x, y, z, c_nPremadeWallR), BoundaryNear(x + c_nMirrorDxM, y, z, c_nPremadeWallR)
  local bGone = #tOrig == 0 and #tCopy == 0 and nWalls == 0 and nWallsM == 0
  -- The friend's ground comes back in queued terrain strokes, up to several seconds after the walls are gone.
  local bIdle = BuildSync.IsIdle() and require("PZ2Coop.TerrainSync").IsIdle()
  if not (bGone and _c.nT >= 8.0 and bIdle) and _c.nT < c_nPremadeUndoWait then
    return
  end
  local nGround = GridMaxDelta(_c.tGround0, GroundGrid(x, z))
  local nGroundM = GridMaxDelta(_c.tGroundM0, GroundGrid(x + c_nMirrorDxM, z))
  local bPass = _c.nWalls0 > 0 and _c.nWallsM0 > 0 and bGone and nGround <= c_nPremadeUndoGroundCm and
    nGroundM <= c_nPremadeUndoGroundCm and _c.sUndoErr == nil
  local sDetail = _c.sPlaceDetail .. string.format(
    " | undo: parts=%d copy=%d walls=%d->%d wallsCopy=%d->%d groundPlacedCm=%d groundCm=%d groundCopyCm=%d tol=%d t=%.1fs%s",
    #tOrig, #tCopy, _c.nWalls0, nWalls, _c.nWallsM0, nWallsM, _c.nGroundPlaced or -1, nGround, nGroundM,
    c_nPremadeUndoGroundCm, _c.nT,
    _c.sUndoErr and (" err=" .. _c.sUndoErr) or "")
  if not bPass then
    FinishMPCase(false, sDetail)
    return
  end
  _c.sPlaceDetail, _c.sPhase = sDetail, "rot_redo"
  ResetCaseClock(_c)
  local bOk, sErr = RequestUndoRedo(false)
  if not bOk then
    _c.sRedoErr = tostring(sErr)
  end
end

-- BLD-23: Ctrl+Y after that brings all of it back on both sides: every scenery part and every wall.
local StepPremadeRedo = function(_c)
  local BuildSync = require("PZ2Coop.BuildSync")
  local x, y, z = _c.tAt.x / 100, _c.tAt.y / 100, _c.tAt.z / 100
  local tOrig, tCopy = PremadeSides(_c)
  local nWalls, nWallsM = BoundaryNear(x, y, z, c_nPremadeWallR), BoundaryNear(x + c_nMirrorDxM, y, z, c_nPremadeWallR)
  local bBack = #tOrig == _c.nParts0 and #tCopy == _c.nParts0 and nWalls == _c.nWalls0 and nWallsM == _c.nWallsM0
  if not (bBack and _c.nT >= 8.0 and BuildSync.IsIdle()) and _c.nT < c_nPremadeUndoWait then
    return
  end
  FinishMPCase(bBack and _c.sRedoErr == nil, _c.sPlaceDetail .. string.format(
    " | redo: parts=%d copy=%d (of %d) walls=%d/%d wallsCopy=%d/%d {%s} was {%s} t=%.1fs%s", #tOrig, #tCopy,
    _c.nParts0, nWalls, _c.nWalls0, nWallsM, _c.nWallsM0, BoundaryKinds(x, y, z, c_nPremadeWallR), _c.sKinds0, _c.nT, _c.sRedoErr and (" err=" .. _c.sRedoErr) or ""))
end

local StepRotatedCase = function(_c)
  if _c.sPhase == "rot_redo" then
    StepPremadeRedo(_c)
    return
  end
  if _c.sPhase == "rot_undo" then
    StepPremadeUndo(_c)
    return
  end
  local BuildSync = require("PZ2Coop.BuildSync")
  local nLanded = BuildSync.TakeLastLandedCm()
  if nLanded ~= nil then
    _c.nLandedAt = _c.nT
  end
  local bApplied = AppliedGroups() > _c.nGroups0
  if _c.tCase.bPremade then
    bApplied = Stat("applied premade=(%d+)") > _c.nPreApplied0
    _c.nLandedAt = bApplied and (_c.nLandedAt or _c.nT) or nil
  end
  if not (bApplied and _c.nLandedAt ~= nil and _c.nT - _c.nLandedAt >= 8.0 and BuildSync.IsIdle()) and _c.nT < c_nRotWait then
    return
  end
  local tOrig = GroupParts(_c.tAt.x, _c.tAt.y, _c.tAt.z)
  local tCopy = GroupParts(_c.tAt.x + c_nMirrorDxM * 100, _c.tAt.y, _c.tAt.z)
  if _c.tCase.bPremade then
    tOrig, tCopy = PremadeSides(_c)
  end
  -- 1-to-1 matching: each original part (shifted east) to its best unused copy part, breaking distance ties
  -- (coincident/stacked parts at the same XYZ) by prefab name and closest scale (BLD-09 follow-up).
  local nWorst, nSum, nWorstSc, nMaxSc = 0, 0, 0, 0
  local tUsed = {}
  local sWorstPair = ""
  for _, a in ipairs(tOrig) do
    local nBest, nBestScDiff, nBestIdx, bBestSameName = math.huge, math.huge, nil, false
    local sAName = a[5] or ""
    for j, b in ipairs(tCopy) do
      if not tUsed[j] then
        local dx, dy, dz = a[1] + c_nMirrorDxM * 100 - b[1], a[2] - b[2], a[3] - b[3]
        local d2 = dx * dx + dy * dy + dz * dz
        local nScDiff = math.abs((a[4] or 1) - (b[4] or 1))
        local bSameName = sAName ~= "" and sAName == (b[5] or "")
        local bBetter = false
        if d2 < nBest - 1.0 then
          bBetter = true
        elseif math.abs(d2 - nBest) <= 1.0 then
          if bSameName ~= bBestSameName then
            bBetter = bSameName
          elseif nScDiff < nBestScDiff - 1e-4 then
            bBetter = true
          elseif math.abs(nScDiff - nBestScDiff) <= 1e-4 and d2 < nBest then
            bBetter = true
          end
        end
        if bBetter then
          nBest, nBestScDiff, nBestIdx, bBestSameName = d2, nScDiff, j, bSameName
        end
      end
    end
    if nBestIdx ~= nil then
      tUsed[nBestIdx] = true
    end
    nBest = math.sqrt(nBest)
    nWorst, nSum = math.max(nWorst, nBest), nSum + nBest
    if nBestScDiff > nWorstSc then
      nWorstSc = nBestScDiff
      local bHit = nBestIdx ~= nil and tCopy[nBestIdx] or nil
      sWorstPair = bHit and string.format(" worstScPair=(%s:%.3f vs %s:%.3f d=%.1fcm)",
        tostring(sAName), a[4] or 1, tostring(bHit[5] or ""), bHit[4] or 1, nBest) or ""
    end
    nMaxSc = math.max(nMaxSc, a[4] or 1)
  end
  local nMean = #tOrig > 0 and nSum / #tOrig or -1
  local bScaleOk = (not _c.tCase.bPremade or nWorstSc <= 0.03) and (_c.tCase.nScale == nil or nMaxSc > 1.05)
  local bPlacePass = _c.sPlaced == "true" and #tOrig > 0 and #tCopy == #tOrig and nWorst <= c_nRotTolCm and bScaleOk
  local sPlaceDetail = string.format("placed=%s premade=%s sentPremade=%d sent=%d applied=%s parts=%d copy=%d worstMissCm=%.1f meanMissCm=%.1f maxSc=%.2f scDiff=%.3f tol=%d t=%.1fs%s",
      tostring(_c.sPlaced), tostring(_c.nPremade), Stat("sent premade=(%d+)") - _c.nPre0, Stat("sent group=(%d+)") - _c.nSent0,
      tostring(bApplied), #tOrig, #tCopy, nWorst, nMean, nMaxSc, nWorstSc,
      c_nRotTolCm, _c.nT, nWorstSc > 0.03 and sWorstPair or "")
  if _c.tCase.bUndo and _c.tCase.bPremade and bPlacePass then
    local x, y, z = _c.tAt.x / 100, _c.tAt.y / 100, _c.tAt.z / 100
    _c.sPlaceDetail, _c.nParts0 = sPlaceDetail, #tOrig
    _c.nWalls0 = BoundaryNear(x, y, z, c_nPremadeWallR)
    _c.sKinds0 = BoundaryKinds(x, y, z, c_nPremadeWallR)
    _c.nWallsM0 = BoundaryNear(x + c_nMirrorDxM, y, z, c_nPremadeWallR)
    _c.nGroundPlaced = GridMaxDelta(_c.tGround0, GroundGrid(x, z))
    _c.sPhase = "rot_undo"
    ResetCaseClock(_c)
    local bOk, sErr = RequestUndoRedo(true)
    if not bOk then
      _c.sUndoErr = tostring(sErr)
    end
    return
  end
  FinishMPCase(bPlacePass, sPlaceDetail)
end

-- mp_group_move (Item 1): the player's own aquarium group (synced whole, as mp_rotated_blueprint places it, yaw 0) is
-- then moved c_nGMoveDzM along z the way the move tool commits it (one composite of the group, translated). PASS: it
-- travels as exactly one k = "gmove" packet (no new blueprint), the friend's copy is moved (not re-created) to the
-- new spot part for part within c_nRotTolCm, both old spots hold the same scenery (no copy left behind), and
-- nothing is sent back. 10 m keeps the moved group clear of the path spots +-55 m away.
local c_nGMoveDzM = 10
local c_nGMoveWait = 20.0
local c_nGMoveEchoS = 2.0

local MoveOwnGroup = function(_c)
  local Vector3, TransformQ = require("Vector3"), require("TransformQ")
  local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
  local undo, tW = api.undo, api.world.GetWorldAPIs()
  local h = tW.editors:CreateUndoOperationsHierarchy()
  local partSet = tW.scenery:CreateBuildingPartSet()
  partSet:Add(_c.nOwnGroup)
  local mo = h:CreateCompositeObject({})
  SceneryEditHelper.Yielding_AddSelectionToCompositeObject(h, mo, partSet)
  mo:SetCompositeOriginToOBBCentre()
  local v = mo:GetPosition()
  mo:SetTransform(TransformQ.Identity:WithPos(Vector3:new(v:GetX(), v:GetY(), v:GetZ() + c_nGMoveDzM)), {})
  local busy, preview = undo.PreviewChangeList(h:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do
    coroutine.yield()
  end
  local bCan = undo.CanCommitPreview(preview)
  while bCan == nil do
    coroutine.yield()
    bCan = undo.CanCommitPreview(preview)
  end
  local wait = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
  while not undo.IsOperationComplete(wait) do
    coroutine.yield()
  end
  undo.Checkpoint({sMode = "PZ2CoopTest"})
  _c.sMoved = tostring(bCan)
end

local StepGroupMoveCase = function(_c)
  local BuildSync = require("PZ2Coop.BuildSync")
  if _c.sPhase == "rot_wait" then
    BuildSync.TakeLastLandedCm()
    local bLanded = AppliedGroups() > _c.nGroups0 and Stat("sent group=(%d+)") > _c.nSent0
    if not (bLanded and BuildSync.IsIdle() and not Bridge.IsApplying()) and _c.nT < c_nRotWait then
      return
    end
    local tOwn, nOwnGroup = GroupParts(_c.tAt.x, _c.tAt.y, _c.tAt.z)
    if _c.sPlaced ~= "true" or not bLanded or nOwnGroup == nil then
      FinishMPCase(false, string.format("own group not placed and mirrored: placed=%s landed=%s group=%s parts=%d",
        tostring(_c.sPlaced), tostring(bLanded), tostring(nOwnGroup), #tOwn))
      return
    end
    _c.nOwnGroup, _c.nParts = nOwnGroup, #tOwn
    _c.nMoveSent0, _c.nGroupSent0 = Stat("sent group move=(%d+)"), Stat("sent group=(%d+)")
    _c.nMoveApplied0 = Stat("applied group move=(%d+)")
    BuildSync.QueueJob(function() MoveOwnGroup(_c) end)
    _c.sPhase = "gm_move"
    ResetCaseClock(_c)
    return
  end
  local nApplied = Stat("applied group move=(%d+)") - _c.nMoveApplied0
  if _c.nAppliedAt == nil and nApplied >= 1 then
    _c.nAppliedAt = _c.nT
  end
  local bDone = _c.nAppliedAt ~= nil and _c.nT - _c.nAppliedAt >= c_nGMoveEchoS and BuildSync.IsIdle() and
    not Bridge.IsApplying()
  if not bDone and _c.nT < c_nGMoveWait then
    return
  end
  local nZ = _c.tAt.z + c_nGMoveDzM * 100
  local tOrig = GroupParts(_c.tAt.x, _c.tAt.y, nZ)
  local tCopy = GroupParts(_c.tAt.x + c_nMirrorDxM * 100, _c.tAt.y, nZ)
  local nWorst = 0
  for _, a in ipairs(tOrig) do
    local nBest = math.huge
    for _, b in ipairs(tCopy) do
      local dx, dy, dz = a[1] + c_nMirrorDxM * 100 - b[1], a[2] - b[2], a[3] - b[3]
      nBest = math.min(nBest, dx * dx + dy * dy + dz * dz)
    end
    nWorst = math.max(nWorst, math.sqrt(nBest))
  end
  local x, y, z = _c.tAt.x / 100, _c.tAt.y / 100, _c.tAt.z / 100
  local nOldOwn, nOldCopy = #SceneryNear(x, y, z, 15), #SceneryNear(x + c_nMirrorDxM, y, z, 15)
  local nMoves = Stat("sent group move=(%d+)") - _c.nMoveSent0
  local nGroups = Stat("sent group=(%d+)") - _c.nGroupSent0
  FinishMPCase(_c.sMoved == "true" and nMoves == 1 and nGroups == 0 and nApplied == 1 and #tOrig == _c.nParts and
    #tCopy == #tOrig and nWorst <= c_nRotTolCm and nOldOwn == nOldCopy,
    string.format("moved=%s sentMoves=%d sentGroups=%d appliedMoves=%d parts=%d->%d copy=%d worstMissCm=%.1f " ..
      "leftAtOldSpot own=%d copy=%d appliedAt=%s t=%.1fs", tostring(_c.sMoved), nMoves, nGroups, nApplied, _c.nParts,
      #tOrig, #tCopy, #tOrig > 0 and nWorst or -1, nOldOwn, nOldCopy, tostring(_c.nAppliedAt), _c.nT))
end

-- ---- BLD-15 sloped path move continuity check (mp_sloped_path_move) -------------------------------------
local SlopeChunksAt = function(_x, _y, _z)
  local Vector3 = require("Vector3")
  local tWorld = api.world.GetWorldAPIs()
  local sp = tWorld.spatial
  local hits = sp:CylinderQuery(Vector3:new(_x, _y - 10, _z + 18), Vector3:new(_x, _y + 20, _z + 18),
    24, sp.Flag_Path, 0, 500) or {}
  local ms = tWorld.editors:CreateMultiSelection()
  ms:SetCanSelectPathVolumeChunks(true)
  local byC, list = {}, {}
  for _, h in ipairs(hits) do
    local ok, anc = pcall(ms.GetSelectableAncestor, ms, h)
    local bA, vMin, vMax = pcall(sp.GetShapeAABB, sp, h)
    local k = ok and anc or h
    if bA and vMin and vMax then
      local cx = (vMin:GetX() + vMax:GetX()) / 2
      local cz = (vMin:GetZ() + vMax:GetZ()) / 2
      if math.abs(cx - _x) <= 6.0 and cz >= _z - 4.0 and cz <= _z + 44.0 then
        if not byC[k] then
          byC[k] = {id = k, x0 = vMin:GetX(), y0 = vMin:GetY(), z0 = vMin:GetZ(),
            x1 = vMax:GetX(), y1 = vMax:GetY(), z1 = vMax:GetZ()}
          list[#list + 1] = byC[k]
        else
          local r = byC[k]
          r.x0, r.y0, r.z0 = math.min(r.x0, vMin:GetX()), math.min(r.y0, vMin:GetY()), math.min(r.z0, vMin:GetZ())
          r.x1, r.y1, r.z1 = math.max(r.x1, vMax:GetX()), math.max(r.y1, vMax:GetY()), math.max(r.z1, vMax:GetZ())
        end
      end
    end
  end
  table.sort(list, function(a, b) return a.z0 < b.z0 end)
  return list
end

local StartSlopeMoveCase = function(_c)
  _c.x = _c.x + (_c.tCase.nDxM or 0)
  _c.y = RaycastGroundY(_c.x, _c.z, 0)
  local vol = api.world.GetWorldAPIs().volumes
  local _, sOut = pcall(function() return vol:GetVCOutlineType() end)
  if sOut == nil or sOut == "DUMMY" then
    OpenPathTool()
    _c.sPhase = "sm_tool"
    ResetCaseClock(_c)
    return
  end
  _c.sPhase = "sm_build"
  ResetCaseClock(_c)
end

local StepSlopeMoveCase = function(_c)
  local BuildSync = require("PZ2Coop.BuildSync")
  local RegionSync = require("PZ2Coop.RegionSync")
  local Vector3 = require("Vector3")
  local Quaternion = require("Quaternion")
  local TransformQ = require("TransformQ")
  local SceneryUtils = require("Editors.Scenery.Utils.SceneryUtils")
  local tWorld = api.world.GetWorldAPIs()
  local vol = tWorld.volumes
  if _c.sPhase == "sm_tool" then
    if _c.nT < 1.2 then
      return
    end
    CloseTool()
    _c.sPhase = "sm_build"
    ResetCaseClock(_c)
    return
  end
  if _c.sPhase == "sm_build" then
    if _c.nT < 0.8 then
      return
    end
    if not _c.bBuildQueued then
      _c.bBuildQueued = true
      _c.nApplied0 = Stat("applied path region=(%d+)")
      local _, sOut = pcall(function() return vol:GetVCOutlineType() end)
      local _, tOutS = pcall(function() return vol:GetVCOutlineStyle() end)
      local _, sEdge = pcall(function() return vol:GetVCEdgeType() end)
      local _, tEdgeS = pcall(function() return vol:GetVCEdgeStyle() end)
      Bridge.SetLoopback(true)
      BuildSync.QueueJob(function()
        local BuildSeg = function(pA, pB)
          local h = tWorld.editors:CreateUndoOperationsHierarchy()
          h:SetPerformTerrainModificationsModifyVolumes(false)
          tWorld.gameterrain:SetTerrainEditOpCollisionFlags(h:GetTerrainEditOperation(), true, false, false, true, true,
            tWorld.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
          h:BeginVolumeModificationsBlock()
          local mo = vol:CreateMoveObjectForVolumeSpline(h, TransformQ.FromOrPos(Quaternion.Identity, pA), true, false, false, false)
          vol:SetSplinePathData(mo, sOut, tOutS, sEdge, tEdgeS, 2.0, 0.4, false, 0)
          vol:SetSplineControlPoint(mo, pA)
          mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, pB), {})
          vol:SetSplineControlPoint(mo, pB)
          h:EndVolumeModificationsBlock()
          local busy, prev = api.undo.PreviewChangeList(h:GetFullUndoChangeList())
          while not api.undo.IsOperationComplete(busy) do coroutine.yield() end
          local bCan = api.undo.CanCommitPreview(prev)
          while bCan == nil do coroutine.yield(); bCan = api.undo.CanCommitPreview(prev) end
          local wt = bCan and api.undo.CommitPreview(prev) or api.undo.CancelPreview(prev)
          while not api.undo.IsOperationComplete(wt) do coroutine.yield() end
          api.undo.Checkpoint({sMode = "PZ2CoopSlopeBuild"})
        end
        BuildSeg(Vector3:new(_c.x, _c.y, _c.z), Vector3:new(_c.x, _c.y + 2.5, _c.z + 12))
        BuildSeg(Vector3:new(_c.x, _c.y + 2.5, _c.z + 12), Vector3:new(_c.x, _c.y + 5.0, _c.z + 24))
        BuildSeg(Vector3:new(_c.x, _c.y + 5.0, _c.z + 24), Vector3:new(_c.x, _c.y + 7.5, _c.z + 36))
        _c.bBuilt = true
      end)
    end
    local nApp = Stat("applied path region=(%d+)") - (_c.nApplied0 or 0)
    if (_c.bBuilt and nApp >= 1 and BuildSync.IsIdle() and RegionSync.IsIdle()) or _c.nT >= 14.0 then
      local tOwn = SlopeChunksAt(_c.x, _c.y, _c.z)
      local tMir = SlopeChunksAt(_c.x + c_nMirrorDxM, _c.y, _c.z)
      if #tOwn < 9 or #tMir ~= #tOwn then
        FinishMPCase(false, string.format("init slope missing chunks own=%d mir=%d app=%d t=%.1fs", #tOwn, #tMir, nApp, _c.nT))
        return
      end
      _c.nInitChunks = #tOwn
      _c.nApplied1 = Stat("applied path region=(%d+)")
      _c.sPhase = "sm_move"
      ResetCaseClock(_c)
      BuildSync.QueueJob(function()
        local list = SlopeChunksAt(_c.x, _c.y, _c.z)
        local ms = tWorld.editors:CreateMultiSelection()
        ms:SetCanSelectPathVolumeChunks(true)
        for i = 6, #list do
          ms:AddEntity(list[i].id)
        end
        local h = tWorld.editors:CreateUndoOperationsHierarchy()
        h:SetPerformTerrainModificationsModifyVolumes(false)
        tWorld.gameterrain:SetTerrainEditOpCollisionFlags(h:GetTerrainEditOperation(), true, false, false, true, true,
          tWorld.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
        local comp = h:CreateCompositeObject({})
        SceneryUtils.StartEditPathVolumeChunks(h, comp, ms, tWorld)
        comp:SetCompositeOriginToOBBCentre()
        local p = comp:GetTransform():GetPos()
        comp:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(p:GetX(), p:GetY() + 0.6, p:GetZ() + 1.5)), {})
        local busy, prev = api.undo.PreviewChangeList(h:GetFullUndoChangeList())
        while not api.undo.IsOperationComplete(busy) do coroutine.yield() end
        BuildSync.VanillaPlacementCommitStep(h, comp, vol:GetVCTerrainAction())
        local bCan = api.undo.CanCommitPreview(prev)
        while bCan == nil do coroutine.yield(); bCan = api.undo.CanCommitPreview(prev) end
        local wt = bCan and api.undo.CommitPreview(prev) or api.undo.CancelPreview(prev)
        while not api.undo.IsOperationComplete(wt) do coroutine.yield() end
        api.undo.Checkpoint({sMode = "PZ2CoopSlopeMove"})
        _c.bMoved = bCan == true
      end)
    end
    return
  end
  if _c.sPhase == "sm_move" then
    local nApp = Stat("applied path region=(%d+)") - (_c.nApplied1 or 0)
    if _c.bMoved and nApp >= 1 and BuildSync.IsIdle() and RegionSync.IsIdle() and _c.nMovedSettledAt == nil then
      _c.nMovedSettledAt = _c.nT
    end
    if (_c.nMovedSettledAt ~= nil and _c.nT - _c.nMovedSettledAt >= 1.5) or _c.nT >= 15.0 then
      local tOwn = SlopeChunksAt(_c.x, _c.y, _c.z)
      local tMir = SlopeChunksAt(_c.x + c_nMirrorDxM, _c.y, _c.z)
      local nWorstDyCm, nWorstDzCm = 0, 0
      local nCompare = math.min(#tOwn, #tMir)
      for i = 1, nCompare do
        local a, b = tOwn[i], tMir[i]
        nWorstDyCm = math.max(nWorstDyCm, math.abs(a.y0 - b.y0) * 100, math.abs(a.y1 - b.y1) * 100)
        nWorstDzCm = math.max(nWorstDzCm, math.abs(a.z0 - b.z0) * 100, math.abs(a.z1 - b.z1) * 100)
      end
      local nMovedShiftCm = (#tMir >= 6) and math.floor((tMir[6].z0 - (_c.z + 20.0)) * 100 + 0.5) or -1
      local bOk = _c.bMoved == true and #tOwn == _c.nInitChunks and #tMir == #tOwn and nApp == 1 and
        nWorstDyCm <= c_nPathTolCm and nWorstDzCm <= c_nPathTolCm and nMovedShiftCm >= 100
      FinishMPCase(bOk, string.format("moved=%s own=%d mir=%d applied=%d worstDyCm=%.1f worstDzCm=%.1f shiftCm=%d t=%.1fs",
        tostring(_c.bMoved), #tOwn, #tMir, nApp, nWorstDyCm, nWorstDzCm, nMovedShiftCm, _c.nT))
    end
  end
end

-- ---- BLD-16 Null barrier detection & mirror apply check (mp_null_barrier) --------------------------------
local StartNullFenceCase = function(_c)
  local BuildSync = require("PZ2Coop.BuildSync")
  local Vector3 = require("Vector3")
  _c.x = _c.x + (_c.tCase.nDxM or 0)
  _c.y = RaycastGroundY(_c.x, _c.z, 0)
  _c.sPhase = "nf_wait"
  ResetCaseClock(_c)
  Bridge.SetLoopback(true)
  BuildSync.QueueJob(function()
    local tWorld = api.world.GetWorldAPIs()
    local api_hb = tWorld.habitatboundary
    local h = tWorld.editors:CreateUndoOperationsHierarchy()
    pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
    h:SetPerformTerrainModificationsModifyVolumes(false)
    local op = h:GetTerrainEditOperation()
    tWorld.gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
      tWorld.gameterrain.CheckLakesMode_Off or 0, false)
    local cl = h:GetHabitatBoundaryChangeList()
    h:BeginVolumeModificationsBlock()
    local y1 = RaycastGroundY(_c.x, _c.z, _c.y)
    local y2 = RaycastGroundY(_c.x + 4, _c.z, _c.y)
    local y3 = RaycastGroundY(_c.x + 8, _c.z, _c.y)
    local p1 = api_hb:CreateNewControlPost()
    p1:FillData({vPos = Vector3:new(_c.x, y1, _c.z), vDir = Vector3:new(1, 0, 0), sBoundaryType = "Null", nWorldHeight = y1 + 2.5})
    cl:AddControlPost(p1)
    local p2 = api_hb:CreateNewControlPost()
    p2:FillData({vPos = Vector3:new(_c.x + 4, y2, _c.z), vDir = Vector3:new(1, 0, 0), sBoundaryType = "Null", nWorldHeight = y2 + 2.5})
    cl:AddControlPost(p2)
    local p3 = api_hb:CreateNewControlPost()
    p3:FillData({vPos = Vector3:new(_c.x + 8, y3, _c.z), vDir = Vector3:new(1, 0, 0), sBoundaryType = "Null", nWorldHeight = y3 + 2.5})
    cl:AddControlPost(p3)
    local pan1 = api_hb:CreateNewPanel()
    pan1:FillData({vBasePosStart = Vector3:new(_c.x, y1, _c.z), vDirStart = Vector3:new(1, 0, 0), nWorldHeightStart = y1 + 2.5,
      oStartControlPost = p1, vBasePosEnd = Vector3:new(_c.x + 4, y2, _c.z), vDirEnd = Vector3:new(1, 0, 0), nWorldHeightEnd = y2 + 2.5,
      oEndControlPost = p2, nPanelMode = 1, nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0,
      nWindowCutDistFromTop = 0, nRandomUVLengthOffset = 0, nBoundaryExtraFlags = 0, sBoundaryType = "Null",
      bHabitatWall = true, nSmoothness = 0, nMaxDurability = 0.0})
    cl:AddPanel(pan1)
    local pan2 = api_hb:CreateNewPanel()
    pan2:FillData({vBasePosStart = Vector3:new(_c.x + 4, y2, _c.z), vDirStart = Vector3:new(1, 0, 0), nWorldHeightStart = y2 + 2.5,
      oStartControlPost = p2, vBasePosEnd = Vector3:new(_c.x + 8, y3, _c.z), vDirEnd = Vector3:new(1, 0, 0), nWorldHeightEnd = y3 + 2.5,
      oEndControlPost = p3, nPanelMode = 1, nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0,
      nWindowCutDistFromTop = 0, nRandomUVLengthOffset = 0, nBoundaryExtraFlags = 0, sBoundaryType = "Null",
      bHabitatWall = true, nSmoothness = 0, nMaxDurability = 0.0})
    cl:AddPanel(pan2)
    cl:RefreshAdjacentPosts()
    h:EndVolumeModificationsBlock()
    api_hb:AddCashDeltaOperation(cl, false)
    local busy, prev = api.undo.PreviewChangeList(h:GetFullUndoChangeList())
    while not api.undo.IsOperationComplete(busy) do coroutine.yield() end
    local bCan = api.undo.CanCommitPreview(prev)
    while bCan == nil do coroutine.yield(); bCan = api.undo.CanCommitPreview(prev) end
    local wt = bCan and api.undo.CommitPreview(prev) or api.undo.CancelPreview(prev)
    while not api.undo.IsOperationComplete(wt) do coroutine.yield() end
    api.undo.Checkpoint({sMode = "PZ2CoopNullFence"})
    _c.bNullCommitted = bCan == true
  end)
end

local StepNullFenceCase = function(_c)
  local nP1, nW1 = H.CountFenceInBox(_c.x + 4, _c.y, _c.z, 10)
  local nP2, nW2, _, tMirPosts, tMirPanels = H.CountFenceInBox(_c.x + 4 + c_nMirrorDxM, _c.y, _c.z, 10)
  local nNullPosts, nNullPanels, nHabWalls = 0, 0, 0
  for _, oP in pairs(tMirPosts or {}) do
    local d = oP:GetAllData()
    if d ~= nil and d.sBoundaryType == "Null" then nNullPosts = nNullPosts + 1 end
  end
  for _, oW in pairs(tMirPanels or {}) do
    local d = oW:GetAllData()
    if d ~= nil and d.sBoundaryType == "Null" then
      nNullPanels = nNullPanels + 1
      if d.bHabitatWall == true then nHabWalls = nHabWalls + 1 end
    end
  end
  local bOk = _c.bNullCommitted == true and nP1 == 3 and nW1 == 2 and nP2 == 3 and nW2 == 2 and
    nNullPosts == 3 and nNullPanels == 2 and nHabWalls == 2
  if bOk or _c.nT >= 12.0 then
    FinishMPCase(bOk, string.format("local=%d/%d mirror=%d/%d null=%d/%d habWall=%d t=%.1fs",
      nP1, nW1, nP2, nW2, nNullPosts, nNullPanels, nHabWalls, _c.nT))
  end
end

local StepMPCase = function()
  local mp = s.mp
  local RegionSync = require("PZ2Coop.RegionSync")
  local BuildSync = require("PZ2Coop.BuildSync")
  if mp.case == nil then
    mp.i = mp.i + 1
    local tCase = c_tMPCases[mp.i]
    -- --case <name>: run only that case (an aquarium case still runs the probe it takes its height from).
    while tCase ~= nil and s.sCase ~= nil and tCase.sName ~= s.sCase and
        not (tCase.bProbe and string.find(s.sCase, "^mp_aquarium") ~= nil) do
      mp.i = mp.i + 1
      tCase = c_tMPCases[mp.i]
    end
    if tCase == nil then
      pcall(function() api.messaging.UnregisterReceiver(api.messaging.MsgType_TerrainEditStatsMessage, mp.fnTerrain) end)
      pcall(function() api.messaging.UnregisterReceiver(api.messaging.MsgType_SpatialVolumeChangedMessage, mp.fnVolume) end)
      if s.sCase ~= nil and (mp.nRan or 0) == 0 then
        Record("case_filter", false, "mirror_place has no case named " .. s.sCase)
      end
      SetStage("cleanup")
      return
    end
    -- One clean spot per case, 55 m apart along z, so cases (and their probes + rings) never touch each other.
    local x, z = mp.cx, mp.cz + 55 * (tCase.nSpot or mp.i)
    mp.case = {sName = tCase.sName, tCase = tCase, x = x, z = z, y = RaycastGroundY(x, z, 0), sPhase = "open", nT = 0, nT0 = s.nStageTime}
    Bridge.SetLoopLagMs(tCase.nLagMs or s.nLagMs or 0)
    if tCase.bEditor then
      OpenPathTool()
    end
    return
  end
  local c = mp.case
  c.nT = s.nStageTime - c.nT0
  if c.sPhase == "open" then
    -- Let the tool finish opening. A case run alone (--case) also waits out RegionSync's 5 s after load, in which the
    -- zoo's own fences are reported and ignored.
    if c.nT < (s.sCase ~= nil and 7.0 or 1.5) then
      return
    end
    local tCase = c.tCase
    local SetRouteFlags = function()
      if tCase.bEditor then
        rawset(global, "PZ2COOP_FORCE_EDITOR", true)
      end
    end
    c.tGrid = GroundGrid(c.x, c.z)
    c.nEdits0, c.nVox0 = mp.nTerrainEdits, mp.nVoxelChanges
    RegionSync.TakeLastPathDy()
    local nX, nY, nZ = math.floor(c.x * 100 + 0.5), math.floor(c.y * 100 + 0.5), math.floor(c.z * 100 + 0.5)
    if tCase.sKind == "terrain" then
      StartTerrainCase(c)
      return
    end
    if tCase.sKind == "tstamp" then
      Bridge.SetLoopback(true)
      ResetCaseClock(c)
      c.fnStamp = coroutine.wrap(RunStampUndo)
      c.sPhase = "tstamp"
      return
    end
    if tCase.sKind == "terrain_perf" then
      StartTerrainPerfCase(c)
      return
    end
    if tCase.sKind == "slope_move" then
      StartSlopeMoveCase(c)
      return
    end
    if tCase.sKind == "null_fence" then
      StartNullFenceCase(c)
      return
    end
    if tCase.sKind == "gdel" then
      StartGroupDeleteCase(c, nX, nY, nZ)
      return
    end
    if tCase.sKind == "rotbp" or tCase.sKind == "gmove" then
      StartRotatedCase(c, nX, nY, nZ)
      return
    end
    if tCase.sKind == "spawner" then
      StartSpawnerCase(c, nX, nY, nZ)
      return
    end
    if tCase.sKind == "sptoggle" then
      StartSpawnerToggleCase(c, nX, nY, nZ)
      return
    end
    if tCase.sKind == "aqgate" then
      c.x = c.x + (tCase.nDxM or 0)
      c.y = RaycastGroundY(c.x, c.z, 0)
      AqRing(c.x, c.y, c.z)
      AqRing(c.x + c_nMirrorDxM, c.y, c.z)
      c.sPhase = "ag_walls"
      ResetCaseClock(c)
      return
    end
    if tCase.sKind == "path" then
      c.x = c.x + (tCase.nDxM or 0)
      c.y = RaycastGroundY(c.x, c.z, 0)
      nX, nY = math.floor(c.x * 100 + 0.5), math.floor(c.y * 100 + 0.5)
      -- Reference copy at P (stands in for the player's own path); sent for real once it settled.
      c.rRef = {x0 = c.x - 15, y0 = c.y - 3, z0 = c.z - 15, x1 = c.x + 15, y1 = c.y + 6, z1 = c.z + 15}
      c.rProbe = {x0 = c.x - c_nProbeHalfM, y0 = c.rRef.y0, z0 = c.z - c_nProbeHalfM, x1 = c.x + c_nProbeHalfM,
        y1 = c.rRef.y1, z1 = c.z + c_nProbeHalfM}
      c.rMirror = ShiftX(c.rProbe, c_nMirrorDxM)
      c.fnSetRouteFlags = SetRouteFlags
      -- Undo cases: the reference stands in for a path the player drew, so its commit stays in the game's undo
      -- history (a real remote apply clears it) and the sender can capture the area before it.
      if tCase.bUndo then
        rawset(global, "PZ2COOP_TEST_KEEP_UNDO", true)
      end
      -- bReseat (undo cases): no automatic height re-place, so the stand-in edit is ONE game undo step like a draw.
      -- ta = 3 (join-part flatten only): the stand-in leaves its natural ground alone. With the path-tool default
      -- its first placement (87 cm low before the re-place) cut an 88 cm trench the mirror then had to copy.
      RegionSync.OnPacket({nType = 0x22, sFile = Bridge.GetPrefix() .. "test_path.bin", tData = {
        k = "path", n = 1, cx = nX, cy = nY + 50, cz = nZ, by0 = nY, bReseat = tCase.bUndo or nil, ta = 3,
        x0 = nX - 1500, y0 = nY - 300, z0 = nZ - 1500, x1 = nX + 1500, y1 = nY + 600, z1 = nZ + 1500}})
      c.sPhase = "ref"
      ResetCaseClock(c)
      return
    else
      SetRouteFlags()
      c.nGroups0 = AppliedGroups()
      c.tCnt0 = PersistCounters()
      -- The fixture's group centre sat 6.9 m above its ground on the sender.
      local tMsg = {sKind = "packet", nType = 0x20, sFile = Bridge.GetPrefix() .. "test_aquarium.bin",
        tData = {x = nX, y = nY + (mp.nAqHalfCm or 690), z = nZ}}
      if tCase.bPersist then
        Bridge.InjectMsgForTest(tMsg) -- the friend's packet through the receive pump, so the loopback lag applies
      else
        BuildSync.OnPacket(tMsg)
      end
      BuildSync.TakeLastGroupBox()
    end
    c.sPhase = "wait"
    ResetCaseClock(c)
    return
  end
  local tCase = c.tCase
  if c.sPhase == "ref" then
    if RegionSync.TakeLastPathDy() ~= nil then
      c.bRefDone = true
      c.nRefAt = c.nT
    end
    if c.bRefDone and c.nT - c.nRefAt >= 1.0 then
      rawset(global, "PZ2COOP_TEST_KEEP_UNDO", nil)
      -- Ground truth before anything is sent: the reference copy, the empty mirror area, the stray boxes.
      c.nRefBottom = RegionSync.TestPathBottom(c.rProbe)
      c.nRefChunks = RegionSync.TestPathChunks(c.rProbe)
      c.tRefGrid = PathGrid(c.rProbe)
      c.tStrayBoxes = StrayBoxes(c.rProbe, c.rMirror)
      c.tStray0 = StrayCounts(c.tStrayBoxes)
      local _, nMirHits0 = RegionSync.TestPathBottom(c.rMirror)
      c.nMirHits0, c.nMirChunks0 = nMirHits0, RegionSync.TestPathChunks(c.rMirror)
      c.tMirGround0 = GroundGrid(c.x + c_nMirrorDxM, c.z)
      -- Real send: the local-edit route saves the area, loopback mirrors it 50 m east through the route under test.
      c.nEdits0, c.nVox0 = mp.nTerrainEdits, mp.nVoxelChanges
      c.tCnt0 = PersistCounters()
      Bridge.SetLoopback(true)
      c.fnSetRouteFlags()
      if tCase.bScenerySet then
        -- Place a real scenery item at (c.x, c.y, c.z) so BuildSync journals a scenery ops entry AND records
        -- s.tMoved right on top of the embedded path, exercising the BLD-12 scenery-set follow-up undo/redo path.
        local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
        local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
        local BaseEditMode = require("Editors.Shared.BaseEditMode")
        local mode = api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
        if mode ~= nil and mode.RequestUndoOperation ~= nil then
          mode:RequestUndoOperation(function(clh)
            local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, "en_melon")
            mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(c.x + 11, c.y, c.z + 11)), {})
          end, true, function() end)
          pcall(function()
            local EmptyEditMode = require("Editors.Shared.EmptyEditMode")
            if mode.Run == EmptyEditMode.Run then mode:PerformRequestedChange() end
          end)
        end
        c.sPhase = "set_scenery"
        ResetCaseClock(c)
        return
      end
      RegionSync.TestSendPath(c.rRef)
      c.sPhase = "wait"
      ResetCaseClock(c)
    elseif c.nT >= 15.0 then
      FinishMPCase(false, "reference path never applied expRef=" .. tostring(s.nExpRef))
    end
    return
  end
  if c.sPhase == "set_scenery" then
    local Vector3 = require("Vector3")
    local sp = api.world.GetWorldAPIs().spatial
    local nFl = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0)
    local nRefS = #(sp:SphereQuery(Vector3:new(c.x + 11, c.y, c.z + 11), 3.0, nFl, 0, 64) or {})
    local nMirS = #(sp:SphereQuery(Vector3:new(c.x + c_nMirrorDxM + 11, c.y, c.z + 11), 3.0, nFl, 0, 64) or {})
    if (nRefS >= 1 and nMirS >= 1 and BuildSync.IsIdle()) or c.nT >= 10.0 then
      c.nSceneryBefore, c.nMirSceneryBefore = nRefS, nMirS
      RegionSync.TestSendPath(c.rRef)
      c.sPhase = "wait"
      ResetCaseClock(c)
    end
    return
  end
  if c.sPhase == "undo" or c.sPhase == "redo" then
    StepPathUndoRedo(c)
    return
  end
  if c.sPhase == "persist" then
    StepPersist(c)
    return
  end
  if tCase.sKind == "terrain" then
    StepTerrainCase(c)
    return
  end
  if tCase.sKind == "tstamp" then
    c.fnStamp(c)
    return
  end
  if tCase.sKind == "terrain_perf" then
    StepTerrainPerfCase(c)
    return
  end
  if tCase.sKind == "slope_move" then
    StepSlopeMoveCase(c)
    return
  end
  if tCase.sKind == "null_fence" then
    StepNullFenceCase(c)
    return
  end
  if tCase.sKind == "gdel" then
    StepGroupDeleteCase(c)
    return
  end
  if tCase.sKind == "aqgate" then
    StepAqGateCase(c)
    return
  end
  if tCase.sKind == "rotbp" then
    StepRotatedCase(c)
    return
  end
  if tCase.sKind == "gmove" then
    StepGroupMoveCase(c)
    return
  end
  if tCase.sKind == "spawner" then
    StepSpawnerCase(c)
    return
  end
  if tCase.sKind == "sptoggle" then
    StepSpawnerToggleCase(c)
    return
  end
  -- wait phase
  if tCase.sKind == "path" then
    local nDyNow = RegionSync.TakeLastPathDy()
    if nDyNow ~= nil then
      c.nLastDyAt = c.nT
      c.nFirstDy = c.nFirstDy or nDyNow
    end
    local nSettle = 3.0 -- room for the one height-correcting re-place
    if (c.nLastDyAt ~= nil and c.nT - c.nLastDyAt >= nSettle) or c.nT >= 20.0 then
      if c.tFirst == nil then
        c.tFirst = MeasureMirror(c)
        if tCase.bPersist then
          StartPersist(c, function()
            return {nChunks = RegionSync.TestPathChunks(c.rMirror)}
          end)
          return
        end
        if tCase.bUndo then
          c.sPhase = "undo"
          StartUndoRedo(c, true)
          return
        end
        -- Send the same path again: the mirror now replaces its own copy (removes, then places). Gaps in the
        -- 2026-11-27 play test sat exactly where a mirror replaced its own chunks.
        c.nLastDyAt = nil
        ResetCaseClock(c)
        c.fnSetRouteFlags()
        RegionSync.TestSendPath(c.rRef)
        return
      end
      FinishPathCase(c, MeasureMirror(c))
    end
  else
    local bApplied = AppliedGroups() > c.nGroups0
    c.tBox = BuildSync.TakeLastGroupBox() or c.tBox
    local nLanded = BuildSync.TakeLastLandedCm()
    if nLanded ~= nil then
      c.nLanded, c.nLandedAt = nLanded, c.nT
    end
    -- Wait for the landing report and room for one correcting re-place after it.
    if (c.nLandedAt ~= nil and c.nT - c.nLandedAt >= 8.0) or c.nT >= 30.0 then
      local nEdits, nVox = mp.nTerrainEdits - c.nEdits0, mp.nVoxelChanges - c.nVox0
      local nGround = GridMaxDelta(c.tGrid, GroundGrid(c.x, c.z))
      local nGroundCm = math.floor(c.y * 100 + 0.5)
      local sBottom = c.tBox and tostring(math.floor(c.tBox.y0 - nGroundCm + 0.5)) or "nil"
      if tCase.bPersist then
        StartPersist(c, function()
          local nParts, sKey = AquariumAt(c.x, c.y, c.z)
          return {nParts = nParts, sKey = sKey}
        end)
        return
      end
      if tCase.bProbe then
        if c.tBox ~= nil then
          mp.nAqHalfCm = math.floor((c.tBox.y1 - c.tBox.y0) / 2 + 0.5)
        end
        FinishMPCase(c.tBox ~= nil, string.format("halfHeight=%s bottomAboveGround=%s terrainEdits=%d voxel=%d",
          tostring(mp.nAqHalfCm), sBottom, nEdits, nVox))
        return
      end
      -- PASS: the final copy sits on its target. Terrain edits are reported as a measurement.
      local bPass = c.nLanded ~= nil and c.nLanded <= c_nPathTolCm
      FinishMPCase(bPass, string.format("landed=%s applied=%s bottomAboveGround=%s terrainEdits=%d voxel=%d groundDelta=%dcm t=%.1fs",
        tostring(c.nLanded), tostring(bApplied), sBottom, nEdits, nVox, nGround, c.nT))
    end
  end
end

-- ---- plan "host_stress": leave + host again, many times -------------------------------------------------
-- Reproduces the steamclient64 access violation inside CreateListenSocketP2P right after CreateLobby
-- completes (crash dumps 2026-11-27 4:00 pm; steam_p2p.cpp pollPendingCall). The gap before each host varies
-- (0 .. 1.6 s) so the lobby call lands at different points of the game's frame, and each host starts while an
-- aquarium blueprint (test_aquarium.bin) is being placed: the player crash came while placing an aquarium.
-- The open Co-op menu's status + friends polls (with avatar fetches, reset every cycle) run all the time, as
-- they do when a player hosts from the menu.
-- 15 cycles: Steam answers CreateLobby with k_EResultTimeout (16) after ~21 quick creates (run 94a531d9) and
-- keeps throttling for minutes; a throttled cycle waits c_nThrottleWait and retries (not a crash, not a FAIL
-- unless it happens more than c_nMaxThrottles times).
-- PASS: every cycle got a room code and the game is still alive (a crash ends the run without AUTOTEST_DONE;

  return {
    mp_setup = StepMPSetup,
    mp_case = StepMPCase,
  }
end
