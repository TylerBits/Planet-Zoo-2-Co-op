-- Area ("region") sync for paths and fences: whatever changed inside an area is sent as the new content of
-- that area, and the receiver replaces its own content there. Built only from vanilla recipes:
--   detect:  MsgType_SpatialVolumeChangedMessage, sType "SpatialDatabase": nFlags uses the spatial.Flag_* bits
--            (verified in retail: Flag_Path = 1, Flag_HabitatBoundary = 524288) plus the changed AABB. The region
--            is flushed once the edit settled and no further change arrived for c_nQuiet seconds.
--   query:   spatial:CylinderQuery (as the demolish brush, editors.demolish.demolisheditmode.lua:886-960).
--   paths:   a path hit is a render piece; its chunk is found with multiSelection:GetSelectableAncestor (the
--            click-select path, helpers.multiselecthelper.lua:485) or a parent with a volume ID. Chunks are
--            saved with saveSelection:AddEntityID (blueprint saver), deleted with
--            SceneryUtils.StartDeletePathVolumeChunks + composite:Destroy (demolish) and placed as a blueprint.
--   fences:  a fence belongs to a habitat record even while open (habitatAPI:IsHabitatBoundaryComplete). The
--            touched habitats are saved as a blueprint holding the habitat entity, roof and boundary props -
--            what BlueprintSaveHelper.AddHabitatToSaveSelection adds, minus the contents (synced separately).
--            The receiver deletes its fences there (demolish recipe: DeleteMultiSelection) and places the
--            blueprint. OPEN fences have no habitat record (retail 2026-11-12 10:31), so they are sent as their
--            posts/panels (only the fields the fence tool fills for a brand-new piece) and rebuilt INSIDE the
--            active editor (editMode:RequestUndoOperation, as info popups edit): building them in our own change
--            list hung the game twice (10:12, 10:20), exactly like single parts crashed outside the editor.
--   apply:   change lists prepared like SingleFeatureUndoablePlacementModeBase.PreviewAddNew; a placed blueprint
--            is shifted after preview so its new pieces sit on the sender's content centre.
-- Packet 0x22 (ACTION_PATH_STAMP, JSON + optional blueprint): {k = "path"|"fence", x0..z1 = area (cm),
--   n = chunks / habitats now there (0 = area emptied), cx,cy,cz = content AABB centre (cm)}.
--   wp = 1: place the blueprint where it was saved (receivers without it re-target to cx/cy/cz).
--   ta: the sender's path-tool terrain action (volumes.TerrainActionType_*, 0-4); missing = FlattenOnGround.
--   tg: the sender's terrain heights under the path (Logic.GroundTarget), restored after the place.
-- ox (cm, solo loopback only): the receiver shifts everything this far along x.
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local next = global.next
local select = global.select
local coroutine = global.coroutine
local setmetatable = global.setmetatable
local require = global.require
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
-- Pure helpers live in pz2coop.regionsync_logic.lua; every call goes through this table, so a dev hot swap
-- (tools/test_live_game.py --hot-logic) replaces them in place.
require("PZ2Coop.RegionSync_Logic")
local Logic = global.rawget(global, "__PZ2CoopRegionSyncLogic")

local RegionSync = module(...)

local c_nRegionPacket = 0x22
local c_nMarginM = 0.5 -- added around a changed AABB before querying
local c_nQuiet = 0.4 -- seconds without new changes before a settled region is sent
local c_nQuietUnsettled = 1.5 -- tools that commit through a cached undo API never "settle": wait longer
local c_nIgnoreAfterApply = 1.5 -- changes caused by applying a remote region are not sent back
local c_nStartupIgnore = 5.0 -- the park load reports every path/fence once
local c_nMaxEntities = 4000
local c_nParentDepth = 4
local c_nDriftToleranceCm = 2
local c_nLogLimit = 400
-- Receiving fences is ON: the 2026-11-12 freezes were caused by Unpack() adding loopback ox (+50 m) to unit
-- direction vectors (vDir / vDirStart / vDirEnd) and missing vanilla boundary volume/LakesInLimbo setup.
local c_bApplyFences = global.rawget(global, "PZ2COOP_TEST_FENCES") ~= false
-- Open-fence rebuilds run inside the open fence tool (live), not after it closes. Untested live: kill switch.
local c_bLiveFences = global.rawget(global, "PZ2COOP_LIVE_FENCES") ~= false

local s = {
  bInstalled = false,
  tFlags = {}, -- kind -> spatial flag bit
  nWatchMask = 0, -- cached bitwise OR of tFlags.path and tFlags.fence for O(1) OnSpatialChanged early-out (PERF-01)
  tAccBase = {}, -- kind -> Bridge.GetBase() when the player began
  tAcc = {}, -- kind -> {x0,y0,z0,x1,y1,z1} metres, accumulated since the last flush
  nLastChange = -1,
  bSettled = false,
  nClock = 0,
  nStartedAt = 0,
  tDoubt = {}, -- changes beside a remote apply: {sKind, r, nTime}; see TakeDoubt
  tIgnore = {}, -- {r = area (m), nUntil}: changes there come from a remote apply, not the player
  bSending = false,
  fnReceiver = nil,
  fnHabReceiver = nil,
  fnGateReceiver = nil,
  tKnownHabitats = {},
  nLogs = 0,
  tSeenFlags = {}, -- nFlags value -> count, for the diagnostic line
  tAllFlags = {}, -- every small change since the last settle: nFlags -> count (detection fallback log)
  nMissLogs = 0,
  nIgnoreFenceUntil = -1, -- an open-fence rebuild runs inside the editor, outside the apply guard
  tPathHistory = {}, -- recent local path snapshots {r, sFile, tData} (fallback when native undo was cleared)
  tFenceHistory = {}, -- recent local fence snapshots {r, sMode, sFile, tData} for own-undo replay
  tPremadePathWatch = nil, -- local premade before-path state {r, bHasPathBefore, tPrev} for BLD-12 undo/redo
  tPremadePathBox = nil, -- accumulated path AABB (m) emitted by a local premade blueprint (BLD-12)
  nPremadePathLast = -1,
  tPremadeFenceBox = nil, -- accumulated fence AABB (m) of a local premade habitat, journaled not sent (BLD-19)
  nPremadeFenceLast = -1,
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("region sync: " .. _s)
  end
end

local Cm = function(...) return Logic.Cm(...) end
local HasFlag = function(...) return Logic.HasFlag(...) end
local Vec3 = function(...) return Logic.Vec3(...) end

-- ---- boxes (metres) --------------------------------------------------------------------------------------
local Grow = function(...) return Logic.Grow(...) end
local BoxUnion = function(...) return Logic.BoxUnion(...) end
local Expand = function(...) return Logic.Expand(...) end
local Shift = function(...) return Logic.Shift(...) end
local RegionText = function(...) return Logic.RegionText(...) end

local ShapeBox = function(_nEntity)
  if _nEntity == nil then
    return nil
  end
  local bOk, vMin, vMax = pcall(function()
    return api.world.GetWorldAPIs().spatial:GetShapeAABB(_nEntity)
  end)
  if not bOk or vMin == nil or vMax == nil then
    return nil
  end
  return Grow(nil, vMin, vMax)
end

local Overlaps = function(...) return Logic.Overlaps(...) end
local Centre = function(...) return Logic.Centre(...) end

-- Echo suppression by area: only changes overlapping a just-applied remote area are dropped, so the player's
-- own next stroke elsewhere is still sent (a global 1.5 s window lost half a path circle, diag.log 2026-11-27).
local c_nIgnoreMarginM = 5 -- the engine re-joins neighbouring chunks a little past the applied area
-- _bOwn: the caller's own trick (undo + redo), never the player's edit.
local IgnoreArea = function(_r, _nFor, _bOwn)
  table.insert(s.tIgnore, {r = Expand(_r, c_nIgnoreMarginM), nUntil = s.nClock + (_nFor or c_nIgnoreAfterApply), bOwn = _bOwn})
end

-- _bOwnOnly: only the areas no edit of the player may come from.
local IsIgnored = function(_tBox, _bOwnOnly)
  if _tBox == nil then
    return false
  end
  for i = #s.tIgnore, 1, -1 do
    local t = s.tIgnore[i]
    if s.nClock >= t.nUntil then
      table.remove(s.tIgnore, i)
    elseif Overlaps(_tBox, t.r) and (t.bOwn or not _bOwnOnly) then
      return true
    end
  end
  return false
end

-- ---- spatial query ---------------------------------------------------------------------------------------
-- Hits with _nFlag inside the region: each raw hit plus its owner resolved the way the demolish brush does.
local QueryHits = function(_r, _nFlag)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local cx, cz = (_r.x0 + _r.x1) / 2, (_r.z0 + _r.z1) / 2
  local nRadius = math.sqrt((_r.x1 - _r.x0) ^ 2 + (_r.z1 - _r.z0) ^ 2) / 2
  local tHits = tWorldAPIs.spatial:CylinderQuery(Vector3:new(cx, _r.y0 - 2, cz), Vector3:new(cx, _r.y1 + 2, cz),
    nRadius, _nFlag, 0, c_nMaxEntities) or {}
  local pih = tWorldAPIs.PlayerInteractionHandler
  local tPairs = {}
  for _, nHit in ipairs(tHits) do
    -- The cylinder circles the box, so its rim reaches past the box corners (into the solo mirror copy).
    local tHitBox = ShapeBox(nHit)
    if tHitBox == nil or Overlaps(tHitBox, _r) then
      table.insert(tPairs, {nRaw = nHit})
    end
  end
  for _, tPair in ipairs(tPairs) do
    local nHit = tPair.nRaw
    local nOwner = nHit
    pcall(function()
      if pih:HasParentEntityID(nOwner) then
        nOwner = pih:GetParentID(nOwner)
      end
      if not pih:HasPlayerInteractionHandlerComponent(nOwner) then
        nOwner = BuildSync.ParentOf(nOwner) or nOwner
      end
    end)
    tPair.nOwner = nOwner
  end
  return tPairs
end

-- ---- paths ----------------------------------------------------------------------------------------------
-- ---- ground memory -------------------------------------------------------------------------------------
-- Placing a path flattens the ground under it; removing it does not give that ground back (the game's own undo
-- does, but a remote apply has to clear that history). So the terrain height is remembered on a grid wherever
-- no path covers it, before every apply and in the undo capture; when an apply uncovers cells, they are
-- plane-flattened back to the newest remembered height.
-- ponytail: newest uncovered sample wins, up to c_nGroundMemLimit areas; a terrain sculpt done between that sample
-- and the path's placement would be reverted under the removed path. Keep per-area history if that shows up.
local c_nGroundStepM = 1.0
local c_nGroundMemLimit = 24
local c_nGroundTolCm = 1
local c_nGroundPasses = 7

local TerrainY = function(_x, _z)
  local bOk, y = pcall(function()
    local tWorld = api.world.GetWorldAPIs()
    local nTerrainId = tWorld.CameraModeManager:GetVoxelTerrainID()
    local nDist = tWorld.voxelterrain:RayCast(nTerrainId, Vector3:new(_x, 400, _z), Vector3:new(0, -1, 0), 800)
    return type(nDist) == "number" and 400 - nDist or nil
  end)
  return bOk and y or nil
end

local IsPathCovered = function(_x, _z, _r)
  local nHalf = c_nGroundStepM / 4
  return #QueryHits({x0 = _x - nHalf, x1 = _x + nHalf, z0 = _z - nHalf, z1 = _z + nHalf, y0 = _r.y0 - 2, y1 = _r.y1 + 2},
    s.tFlags.path) > 0
end

-- Grid over _r: tH[i] = terrain height (m) where no path covers it, false where one does (_bUnder: the
-- other way round, heights under the paths).
local SampleGround = function(_r, _bUnder)
  local nx = math.max(1, math.floor((_r.x1 - _r.x0) / c_nGroundStepM) + 1)
  local nz = math.max(1, math.floor((_r.z1 - _r.z0) / c_nGroundStepM) + 1)
  local g = {x0 = _r.x0, z0 = _r.z0, nx = nx, nz = nz, tH = {}}
  for i = 0, nx - 1 do
    for j = 0, nz - 1 do
      local x, z = _r.x0 + i * c_nGroundStepM, _r.z0 + j * c_nGroundStepM
      local bCovered = IsPathCovered(x, z, _r)
      g.tH[i * nz + j + 1] = (bCovered == (_bUnder == true)) and (TerrainY(x, z) or false) or false
    end
  end
  return g
end

local RememberGround = function(_g)
  s.tGroundMem = s.tGroundMem or {}
  table.insert(s.tGroundMem, _g)
  if #s.tGroundMem > c_nGroundMemLimit then
    table.remove(s.tGroundMem, 1)
  end
end

local RememberedY = function(_x, _z)
  local tMem = s.tGroundMem or {}
  for k = #tMem, 1, -1 do
    local g = tMem[k]
    local i = math.floor((_x - g.x0) / c_nGroundStepM + 0.5)
    local j = math.floor((_z - g.z0) / c_nGroundStepM + 0.5)
    if i >= 0 and i < g.nx and j >= 0 and j < g.nz then
      local h = g.tH[i * g.nz + j + 1]
      if type(h) == "number" then
        return h
      end
    end
  end
  return nil
end

-- After an apply: cells _gBefore had under a path and no path covers now go back to their remembered height.
-- _fnWant (x, z -> m or nil): the height to restore instead of the remembered one, also under a path (BLD-07).
local Yielding_RestoreGround = function(_r, _gBefore, _fnWant)
  local fnWant = _fnWant or RememberedY
  local nTotal, nLeft, nMaxOff = 0, 0, 0
  -- Height after the last dab per cell; a cell that did not move is stuck (a path above it holds the ground
  -- down) and gets no more dabs, which would only push its neighbours off (BLD-07, live 2026-11-30).
  local tLast = {}
  for nPass = 1, c_nGroundPasses + 1 do -- the extra round only measures what is left
    local tDabs = {}
    nLeft, nMaxOff = 0, 0
    for i = 0, _gBefore.nx - 1 do
      for j = 0, _gBefore.nz - 1 do
        local k = i * _gBefore.nz + j + 1
        if _fnWant == nil or _gBefore.tH[k] == false then
          local x, z = _gBefore.x0 + i * c_nGroundStepM, _gBefore.z0 + j * c_nGroundStepM
          local hWant = fnWant(x, z)
          local hNow = hWant and (_fnWant ~= nil or not IsPathCovered(x, z, _r)) and TerrainY(x, z) or nil
          if hNow ~= nil and math.abs(hNow - hWant) * 100 > c_nGroundTolCm then
            nLeft = nLeft + 1
            nMaxOff = math.max(nMaxOff, math.abs(hNow - hWant) * 100)
          end
          local bStuck = hNow ~= nil and tLast[k] ~= nil and math.abs(hNow - tLast[k]) * 100 < 0.2
          if hNow ~= nil and math.abs(hNow - hWant) * 100 > c_nGroundTolCm and not bStuck then
            tLast[k] = hNow
            -- Plane through the remembered point, tilted like the remembered slope around it.
            local hX0, hX1 = fnWant(x - c_nGroundStepM, z) or hWant, fnWant(x + c_nGroundStepM, z) or hWant
            local hZ0, hZ1 = fnWant(x, z - c_nGroundStepM) or hWant, fnWant(x, z + c_nGroundStepM) or hWant
            local dx, dz = (hX1 - hX0) / (2 * c_nGroundStepM), (hZ1 - hZ0) / (2 * c_nGroundStepM)
            local nLen = math.sqrt(dx * dx + 1 + dz * dz)
            local nSzM = c_nGroundStepM * (nPass >= c_nGroundPasses - 1 and 1.0 or 1.5)
            table.insert(tDabs, {op = "flatten", x = Cm(x), y = Cm(hWant), z = Cm(z), sz = Cm(nSzM),
              int = 1000, dx = math.floor(-dx / nLen * 1000 + 0.5), dy = math.floor(1 / nLen * 1000 + 0.5),
              dz = math.floor(-dz / nLen * 1000 + 0.5), ox0 = Cm(x), oy0 = Cm(hWant), oz0 = Cm(z)})
          end
        end
      end
    end
    if #tDabs == 0 or nPass > c_nGroundPasses then
      break
    end
    nTotal = nTotal + #tDabs
    IgnoreArea(_r)
    if require("PZ2Coop.TerrainSync").Yielding_ApplyDabs(tDabs) ~= true then
      Log("ground restore: " .. #tDabs .. " cells could not be committed (pass " .. nPass .. ")")
      break
    end
  end
  if nTotal > 0 then
    Log("ground restore " .. RegionText(_r) .. ": " .. nTotal .. " dabs, " .. nLeft .. " cells still over " ..
      c_nGroundTolCm .. " cm off (worst " .. math.floor(nMaxOff + 0.5) .. " cm)")
  end
end

-- BLD-07: the path tool shapes the terrain under a path natively; a placed path blueprint only cuts what sticks
-- out above it (TerrainActionType_FlattenOnGround) and never fills a dip, so the friend's copy floated. The
-- sender sends its terrain heights under the path (packet tg), the receiver flattens to them after the place.
-- ponytail: areas over Logic.c_nGroundTargetMaxCells (50 x 50 m) go without; send in strips if that shows up.
local GroundTargetOf = function(_r)
  local nx = math.floor((_r.x1 - _r.x0) / c_nGroundStepM) + 1
  local nz = math.floor((_r.z1 - _r.z0) / c_nGroundStepM) + 1
  if nx * nz > Logic.c_nGroundTargetMaxCells then
    Log("path area too big to send its ground (" .. nx .. " x " .. nz .. " cells)")
    return nil
  end
  local g = SampleGround({x0 = Cm(_r.x0) / 100, z0 = Cm(_r.z0) / 100, x1 = _r.x1, z1 = _r.z1, y0 = _r.y0, y1 = _r.y1}, true)
  local c = {}
  for k = 1, g.nx * g.nz do
    if type(g.tH[k]) == "number" then
      table.insert(c, k)
      table.insert(c, Cm(g.tH[k]))
    end
  end
  return #c > 0 and {x0 = Cm(g.x0), z0 = Cm(g.z0), nx = g.nx, nz = g.nz, c = c} or nil
end

-- _bInterior: the pass after the place, only where the path covers all around (see below).
local Yielding_ConformGround = function(_r, _tData, _bInterior)
  local g = Logic.GroundTarget(_tData.tg, _tData.ox, c_nGroundStepM)
  if g ~= nil then
    -- Interior cells only: a dab at the cut's edge spills past the path onto ground the undo then remembers
    -- (mp_path_undo_editor 5 cm off, live 2026-11-30), and the steep edge never converged (worst 11 cm).
    if _bInterior then
      Logic.GroundTargetInterior(g)
    end
    Yielding_RestoreGround(_r, g, function(_x, _z) return Logic.GroundTargetY(g, _x, _z) end)
  end
end

local VolumeOf = function(_volumes, _nEntity)
  if _nEntity == nil then
    return nil
  end
  local bOk, nVolume = pcall(function()
    return _volumes:GetVolumeIDFromEntityID(_nEntity, false, false)
  end)
  if bOk and nVolume ~= nil then
    return nVolume
  end
  bOk, nVolume = pcall(function()
    return _volumes:GetVolumeIDFromEntityID(_nEntity)
  end)
  return bOk and nVolume or nil
end

-- The path chunk a hit belongs to: the multi-selection's selectable ancestor (click-select), else the first
-- of raw hit / owner / transform parents that has a non-pool volume. Returns entity and how it was found.
local ChunkOf = function(_ms, _volumes, _tPair)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local bOk, nAncestor = pcall(function()
    return _ms:GetSelectableAncestor(_tPair.nRaw)
  end)
  local tCandidates = {}
  if bOk and nAncestor ~= nil then
    table.insert(tCandidates, {nAncestor, "ancestor"})
  end
  table.insert(tCandidates, {_tPair.nRaw, "raw"})
  table.insert(tCandidates, {_tPair.nOwner, "owner"})
  local nParent = _tPair.nRaw
  for i = 1, c_nParentDepth do
    local bParent, nNext = pcall(BuildSync.ParentOf, nParent)
    if not bParent or nNext == nil or nNext == nParent then
      break
    end
    nParent = nNext
    table.insert(tCandidates, {nParent, "parent" .. i})
  end
  for _, tCandidate in ipairs(tCandidates) do
    local nVolume = VolumeOf(_volumes, tCandidate[1])
    if nVolume ~= nil then
      local bPool = select(2, pcall(function() return _volumes:IsPool(nVolume) end))
      if bPool ~= true then
        return tCandidate[1], tCandidate[2]
      end
    end
  end
  if bOk and nAncestor ~= nil then
    local bEdOk, bEditable = pcall(function() return _volumes:IsEditableChunk(nAncestor) end)
    if not bEdOk or bEditable ~= false then
      return nAncestor, "ancestor-novolume"
    end
  end
  return nil, nil, tCandidates
end

-- Path volume chunks in the region, in an editors multi-selection (the container vanilla saves and deletes
-- from), their union box and each chunk's box (from the raw hit, which has the spatial shape).
-- _rInside (receiver only): skip chunks reaching more than Logic.c_nInsideTolM outside it (Logic.PlanPathChunks).
local c_nWholeChunkM = 20 -- shortcut: chunks longer than this past the area edge look smaller; raise if paths still break

local QueryPathChunks = function(_r, _rInside)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local ms = tWorldAPIs.editors:CreateMultiSelection()
  ms:SetCanSelectPathVolumeChunks(true)
  if _r == nil or not Logic.IsValidRegion(_r) then
    Log("path query skipped (invalid region)")
    return ms, {}, nil, {}
  end
  local volumes = tWorldAPIs.volumes
  -- Look wider, so each chunk's whole extent is known from all its hits, not only those inside.
  -- Receiver widens Y overlap by c_nPathMeasureExpandYM so sloped chunks shifted vertically are still replaced.
  local rHitCheck = _rInside ~= nil and Logic.ExpandY(_r, Logic.c_nPathMeasureExpandYM) or _r
  local tPairs = QueryHits(Expand(_r, c_nWholeChunkM), s.tFlags.path)
  local tBoxByChunk = {}
  local tWholeByChunk = {}
  local tOrder = {}
  local tHow = {}
  local tMiss = nil
  local nOutside = 0
  for _, tPair in ipairs(tPairs) do
    local nChunk, sHow, tTried = ChunkOf(ms, volumes, tPair)
    if nChunk ~= nil then
      local tBox = ShapeBox(tPair.nRaw) or ShapeBox(nChunk)
      if tBox ~= nil then
        tWholeByChunk[nChunk] = BoxUnion(tWholeByChunk[nChunk], tBox)
      end
      if tBox == nil or Overlaps(tBox, rHitCheck) then
        tHow[sHow] = (tHow[sHow] or 0) + 1
        if tBoxByChunk[nChunk] == nil then
          table.insert(tOrder, nChunk)
          tBoxByChunk[nChunk] = tBox or false
        else
          tBoxByChunk[nChunk] = BoxUnion(tBoxByChunk[nChunk] or nil, tBox) or false
        end
      else
        nOutside = nOutside + 1
      end
    elseif tMiss == nil then
      tMiss = tTried
    end
  end
  local tSelect, nAdded, nKept = Logic.PlanPathChunks(_r, _rInside, tOrder, tBoxByChunk, tWholeByChunk, ShapeBox)
  if nAdded > 0 then
    Log("path query: added " .. nAdded .. " chunk(s) lying inside the area")
  end
  for _, nChunk in ipairs(tSelect) do
    pcall(function() ms:AddEntity(nChunk) end)
  end
  if nKept > 0 then
    Log("path query: kept " .. nKept .. " own chunk(s) reaching outside the area")
  end
  local tChunks, tBox = {}, nil
  local nCount = ms:CountCategory(ms.SelectionCategory_PathVolumeChunks) or 0
  for i = 1, nCount do
    local nChunk = ms:GetPathVolumeChunkEntity(i)
    table.insert(tChunks, nChunk)
    -- Piece boxes (raw hits) first: the chunk entity's own box reaches ~83 cm below the pieces, and a by0
    -- taken from it seated every mirrored path 83 cm low (autotest mirror_place, 2026-11-27).
    local tChunkBox = tWholeByChunk[nChunk] or tBoxByChunk[nChunk] or ShapeBox(nChunk) or nil
    tBoxByChunk[nChunk] = tChunkBox or false
    tBox = BoxUnion(tBox, tChunkBox or nil)
  end
  local tHowText = {}
  for sHow, n in pairs(tHow) do
    table.insert(tHowText, sHow .. "=" .. n)
  end
  Log(string.format("path query %s: hits=%d found{%s} outside=%d selected=%d", RegionText(_r), #tPairs,
    table.concat(tHowText, " "), nOutside, nCount))
  if nCount == 0 and tMiss ~= nil then
    local tText = {}
    for _, tCandidate in ipairs(tMiss) do
      table.insert(tText, tCandidate[2] .. "=" .. tostring(tCandidate[1]))
    end
    Log("  first unmatched path hit, tried: " .. table.concat(tText, " ") .. " (none has a volume)")
  end
  return ms, tChunks, tBox, tBoxByChunk
end

-- ---- fences ---------------------------------------------------------------------------------------------
local EntityOf = function(_o)
  local bOk, nEntity = pcall(function()
    return _o:GetAllData().nEntityID
  end)
  if bOk and nEntity ~= nil then
    return nEntity
  end
  bOk, nEntity = pcall(function()
    return _o:EntityID()
  end)
  return bOk and nEntity or nil
end

-- Fence pieces (posts, panels, props, pillars, roofs) hit in the region, plus the habitats they belong to.
local QueryFencePieces = function(_r)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local api_hb = tWorldAPIs.habitatboundary
  local tPairs = QueryHits(_r, s.tFlags.fence)
  local tPosts, tPanels, tProps, tPillars, tRoofs, tHabitats, tSeen = {}, {}, {}, {}, {}, {}, {}
  for _, tPair in ipairs(tPairs) do
    for _, nEntity in ipairs({tPair.nOwner, tPair.nRaw}) do
      if nEntity ~= nil and not tSeen[nEntity] then
        tSeen[nEntity] = true
        local bOk, bHit, oPanel, oPost, oProp, oPillar, nRoof = pcall(function()
          return api_hb:GetBoundaryObjectFromEntity(nEntity)
        end)
        if bOk and bHit then
          if oPost ~= nil then
            tPosts[EntityOf(oPost) or tostring(oPost)] = oPost
          end
          if oPanel ~= nil then
            tPanels[EntityOf(oPanel) or tostring(oPanel)] = oPanel
            pcall(function()
              local oAttached = oPanel:GetAllData().oAttachedProp
              if oAttached ~= nil then
                tProps[EntityOf(oAttached) or tostring(oAttached)] = oAttached
              end
            end)
          end
          if oProp ~= nil then
            tProps[EntityOf(oProp) or tostring(oProp)] = oProp
          end
          if oPillar ~= nil then
            tPillars[EntityOf(oPillar) or tostring(oPillar)] = oPillar
          end
          if nRoof ~= nil then
            tRoofs[nRoof] = true
          end
          local oAny = oPanel or oPost or oProp or oPillar or nRoof
          if oAny ~= nil then
            pcall(function()
              for nHabitatID in pairs(api_hb:GetHabitatsFromBoundaryObject(oAny) or {}) do
                tHabitats[nHabitatID] = true
              end
            end)
          end
        end
      end
    end
  end
  return tPosts, tPanels, tHabitats, #tPairs, tProps, tPillars, tRoofs
end

-- Only the roofs (aviary nets) of habitats whose fences are being replaced. A roof spans its whole habitat, so
-- an area query also hits a neighbour's net; removing that one deleted the host's net under the solo mirror.
local RoofsOfFences = function(_tRoofs, _tPosts, _tPanels)
  local api_hb = api.world.GetWorldAPIs().habitatboundary
  local tHabs = {}
  for _, tSet in ipairs({_tPosts, _tPanels}) do
    for _, o in pairs(tSet or {}) do
      pcall(function()
        for nHabID in pairs(api_hb:GetHabitatsFromBoundaryObject(o) or {}) do
          tHabs[nHabID] = true
        end
      end)
    end
  end
  local tKeep, nDropped = {}, 0
  for nRoof in pairs(_tRoofs or {}) do
    local bOk, nHabID = pcall(function() return api_hb:GetRoofHabitat(nRoof) end)
    if bOk and nHabID ~= nil and tHabs[nHabID] then
      tKeep[nRoof] = true
    else
      nDropped = nDropped + 1
    end
  end
  if nDropped > 0 then
    Log("kept " .. nDropped .. " roof(s) of habitats whose fences are not replaced")
  end
  return tKeep
end

local BuildBoundarySelection = function(_tPosts, _tPanels, _tProps, _tPillars, _tRoofs)
  local HabitatBoundaryEditMode = require("Editors.HabitatBoundary.HabitatBoundaryEditMode")
  local selection = HabitatBoundaryEditMode.NewBoundarySelection()
  local nCount = 0
  for _, o in pairs(_tPosts or {}) do
    selection.tControlPosts[o] = true
    nCount = nCount + 1
  end
  for _, o in pairs(_tPanels or {}) do
    selection.tPanels[o] = true
    nCount = nCount + 1
    pcall(function()
      local oAttached = o:GetAllData().oAttachedProp
      if oAttached ~= nil and not selection.tAttachableProps[oAttached] then
        selection.tAttachableProps[oAttached] = true
        nCount = nCount + 1
      end
    end)
  end
  for _, o in pairs(_tProps or {}) do
    if not selection.tAttachableProps[o] then
      selection.tAttachableProps[o] = true
      nCount = nCount + 1
    end
  end
  for _, o in pairs(_tPillars or {}) do
    selection.tRoofPillars[o] = true
    nCount = nCount + 1
  end
  for nRoof in pairs(_tRoofs or {}) do
    selection.tRoofs[nRoof] = true
    nCount = nCount + 1
  end
  return selection, nCount
end

-- Exact 3D box of a boundary object from GetAllData() (posts/panels have no spatial shape on their root entity
-- in retail, so ShapeBox alone returned nil and collapsed the habitat box to the last gate edit!).
local BoundaryObjectBox = function(_o)
  local tBox = nil
  pcall(function()
    local d = _o:GetAllData()
    if type(d) ~= "table" then
      return
    end
    local AddPt = function(_x, _y, _z)
      if _x == nil then return end
      if tBox == nil then
        tBox = {x0 = _x, y0 = _y, z0 = _z, x1 = _x, y1 = _y, z1 = _z}
      else
        tBox.x0, tBox.y0, tBox.z0 = math.min(tBox.x0, _x), math.min(tBox.y0, _y), math.min(tBox.z0, _z)
        tBox.x1, tBox.y1, tBox.z1 = math.max(tBox.x1, _x), math.max(tBox.y1, _y), math.max(tBox.z1, _z)
      end
    end
    local px, py, pz = Vec3(d.vPos)
    if px ~= nil then
      AddPt(px, py, pz)
      if type(d.nWorldHeight) == "number" then
        AddPt(px, d.nWorldHeight, pz)
      end
    end
    local sx, sy, sz = Vec3(d.vBasePosStart)
    if sx ~= nil then
      AddPt(sx, sy, sz)
      if type(d.nWorldHeightStart) == "number" then
        AddPt(sx, d.nWorldHeightStart, sz)
      end
    end
    local ex, ey, ez = Vec3(d.vBasePosEnd)
    if ex ~= nil then
      AddPt(ex, ey, ez)
      if type(d.nWorldHeightEnd) == "number" then
        AddPt(ex, d.nWorldHeightEnd, ez)
      end
    end
    local bx, by, bz = Vec3(d.vBasePos)
    if bx ~= nil then
      AddPt(bx, by, bz)
    end
  end)
  return BoxUnion(tBox, ShapeBox(EntityOf(_o)))
end

-- Box of every boundary object of a habitat (GetBoundaryObjectsForHabitat returns tables keyed by object).
local HabitatBoundaryBox = function(_nHabitatID)
  local tBox = nil
  pcall(function()
    local tObjects = api.world.GetWorldAPIs().habitatboundary:GetBoundaryObjectsForHabitat(_nHabitatID)
    for _, tSet in pairs(tObjects or {}) do
      if type(tSet) == "table" then
        for o in pairs(tSet) do
          tBox = BoxUnion(tBox, BoundaryObjectBox(o))
        end
      end
    end
  end)
  return tBox
end

-- ---- change lists (vanilla recipes) ---------------------------------------------------------------------
local PrepareHierarchy = function(_h)
  local gameterrain = api.world.GetWorldAPIs().gameterrain
  _h:SetPerformTerrainModificationsModifyVolumes(false)
  local op = _h:GetTerrainEditOperation()
  gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
    gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
  gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
end

-- Exact vanilla HabitatBoundaryEditMode._CreateChangeListHierarchy + _HandleLakesInLimbo recipe
-- (editors.habitatboundary.habitatboundaryeditmode.lua:2323-2349). Uses CheckLakesMode_Off so aquarium
-- water never blocks replacing glass/acrylic walls on the remote peer.
local PrepareFenceHierarchy = function(_h)
  pcall(function()
    _h:SetBoundaryEditPreviewModeModifyVolumes(true)
  end)
  local gameterrain = api.world.GetWorldAPIs().gameterrain
  _h:SetPerformTerrainModificationsModifyVolumes(false)
  local op = _h:GetTerrainEditOperation()
  gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
    gameterrain.CheckLakesMode_Off or 0, false)
  gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
end

local HandleLakesInLimbo = function(_h, _bForce)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local api_hb = tWorldAPIs.habitatboundary
  local gameterrain = tWorldAPIs.gameterrain
  local cl = _h:GetHabitatBoundaryChangeList()
  if not _bForce then
    local bOk, bEnabled = pcall(function()
      return api_hb:IsLakesInLimboEnabled()
    end)
    if not bOk or not bEnabled then
      return
    end
  end
  local bChk, bAlready = pcall(function()
    return cl:IsLakesInLimboEnabled()
  end)
  if bChk and bAlready then
    return
  end
  pcall(function()
    cl:SetLakesInLimboEnabled(true)
    gameterrain:AddHabitatBoundaryLakesInLimboToChangeList(_h)
  end)
end

-- Preview, optional adjust, optional vanilla pre-commit terrain step, commit; nil = undo system taken (the job
-- is re-queued by BuildSync.QueueRemote).
local Yielding_CommitRegion = function(_h, _fnAdjust, _bPlacement, _moveObject, _nPathTerrainAction)
  local undo = api.undo
  if not BuildSync.IsUndoFree() then
    BuildSync.RequestRetry()
    return nil
  end
  local busyToken, previewToken = undo.PreviewChangeList(_h:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busyToken) do
    coroutine.yield()
  end
  if _fnAdjust ~= nil then
    local bOk, sError = pcall(_fnAdjust)
    if not bOk then
      Log("adjust failed: " .. tostring(sError))
    end
  end
  if _bPlacement then
    BuildSync.VanillaPlacementCommitStep(_h, _moveObject, _nPathTerrainAction)
  end
  local bCanCommit = undo.CanCommitPreview(previewToken)
  while bCanCommit == nil do
    coroutine.yield()
    bCanCommit = undo.CanCommitPreview(previewToken)
  end
  local waitToken
  local tRefuseReasons = nil
  if bCanCommit then
    waitToken = undo.CommitPreview(previewToken)
  else
    local bReasons, tReasons = pcall(undo.GetCommitFailReasons, previewToken)
    local tNames = {}
    if bReasons and type(tReasons) == "table" then
      for k, v in pairs(tReasons) do
        if v then
          table.insert(tNames, tostring(k))
        end
      end
    end
    tRefuseReasons = tNames
    Log("commit refused, reasons: " .. (#tNames > 0 and table.concat(tNames, ",") or "unknown"))
    waitToken = undo.CancelPreview(previewToken)
  end
  while not undo.IsOperationComplete(waitToken) do
    coroutine.yield()
  end
  undo.Checkpoint({sMode = "PZ2Coop"})
  -- PZ2COOP_TEST_KEEP_UNDO (autotest only): this apply stands in for the player's own edit, so it stays undoable.
  if not global.rawget(global, "PZ2COOP_TEST_KEEP_UNDO") then
    BuildSync.ClearUndoHistory() -- deferred while the player's terrain stroke runs
  end
  return bCanCommit, tRefuseReasons
end

local ParkLoadSaveManager = function()
  return api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
end

local ExpandY = function(...) return Logic.ExpandY(...) end

local MoveObjectPos = function(_moveObject)
  local bOk, vPos = pcall(function() return _moveObject:GetPosition() end)
  if bOk and vPos ~= nil then
    local x, y, z = Vec3(vPos)
    if x ~= nil then
      return x, y, z
    end
  end
  local bTr, tr = pcall(function() return _moveObject:GetTransform() end)
  if bTr and tr ~= nil then
    local x, y, z = Vec3(tr:GetPos())
    if x ~= nil then
      return x, y, z
    end
  end
  return nil
end

local MoveObjectBox = function(_moveObject)
  local tBox = nil
  pcall(function()
    if _moveObject.GetControlPoint ~= nil then
      local vBot = _moveObject:GetControlPoint(Vector3:new(0, -1, 0))
      local vTop = _moveObject:GetControlPoint(Vector3:new(0, 1, 0))
      local bx, by, bz = Vec3(vBot)
      local tx, ty, tz = Vec3(vTop)
      if bx ~= nil and tx ~= nil then
        tBox = {
          x0 = math.min(bx, tx), y0 = math.min(by, ty), z0 = math.min(bz, tz),
          x1 = math.max(bx, tx), y1 = math.max(by, ty), z1 = math.max(bz, tz),
        }
      end
    end
  end)
  return tBox
end

local SnapshotHabitatEntities = function()
  local tOld = {}
  pcall(function()
    local fac = api.world.GetWorldAPIs().facilities
    if fac ~= nil and fac.GetAllHabitatsEntityIDs ~= nil then
      for _, nEnt in pairs(fac:GetAllHabitatsEntityIDs() or {}) do
        tOld[nEnt] = true
      end
    end
  end)
  return tOld
end

local MeasureNewHabitatsBox = function(_tOldHabs)
  local tBox = nil
  pcall(function()
    local tWorld = api.world.GetWorldAPIs()
    local fac, hab = tWorld.facilities, tWorld.habitat
    if fac == nil or hab == nil or fac.GetAllHabitatsEntityIDs == nil then
      return
    end
    for _, nEnt in pairs(fac:GetAllHabitatsEntityIDs() or {}) do
      if not _tOldHabs[nEnt] then
        local bOk, nHabID = pcall(hab.GetHabitatIDFromEntityID, hab, nEnt)
        if bOk and nHabID ~= nil then
          tBox = BoxUnion(tBox, HabitatBoundaryBox(nHabID))
        end
      end
    end
  end)
  return tBox
end

local MeasureNewFencePiecesBox = function(_r, _tOldRaw)
  local tBox = nil
  local tPosts, tPanels = QueryFencePieces(ExpandY(_r, 40))
  for key, oPost in pairs(tPosts) do
    local nEnt = EntityOf(oPost)
    if nEnt == nil or not _tOldRaw[nEnt] then
      tBox = BoxUnion(tBox, BoundaryObjectBox(oPost))
    end
  end
  for key, oPanel in pairs(tPanels) do
    local nEnt = EntityOf(oPanel)
    if nEnt == nil or not _tOldRaw[nEnt] then
      tBox = BoxUnion(tBox, BoundaryObjectBox(oPanel))
    end
  end
  return tBox
end

-- Loads a blueprint into _h, aligns its bottom (or OBB centre) to the target so it never starts 4 m
-- underground, and after preview measures the actual placed pieces/habitats to shift to 0 cm drift.
local Yielding_PlaceBlueprint = function(_h, _sFile, _tTargetCm, _r, _nFlag, _tOld, _tOpts)
  local bOk, sError = ParkLoadSaveManager():LoadBlueprintFromFile(_sFile)
  if not bOk then
    Log("blueprint load failed: " .. tostring(sError))
    return nil
  end
  while not _h:IsLoadedBlueprintReadyForEditing() do
    BuildSync.YieldOpen()
  end
  local moveObject = _h:CreateCompositeObject({})
  _h:AddBlueprintToCompositeObject(moveObject)
  moveObject:SetCompositeOriginToOBBCentre()
  if _tTargetCm.bKeep then
    -- A loaded blueprint sits where the sender saved it (OBB centre = sender's world spot, retail autotest
    -- 2026-11-27). Keeping it is exact; the OBB/control-point re-targeting below landed paths +26/-83/-87 cm
    -- off, and the re-place that fixed it left a flattened trench and stray chunks behind.
    local px, py, pz = MoveObjectPos(moveObject)
    if px == nil then
      Log("blueprint has no position, cannot keep it")
      return nil
    end
    moveObject:SetTransform(TransformQ.Identity:WithPos(Vector3:new(px + (_tTargetCm.ox or 0) / 100,
      py + (_tTargetCm.dy or 0) / 100, pz)), {})
    return function() end, moveObject
  end
  local nTargetX, nTargetY, nTargetZ = _tTargetCm.x / 100, _tTargetCm.y / 100, _tTargetCm.z / 100
  moveObject:SetTransform(TransformQ.Identity:WithPos(Vector3:new(nTargetX, nTargetY, nTargetZ)), {})
  -- Pre-preview vertical alignment: if sender sent exact base Y (by0) and moveObject exposes its bottom
  -- control point, shift before preview so habitat walls/aquariums don't start buried underground.
  if _tTargetCm.by0 ~= nil then
    local tPreBox = MoveObjectBox(moveObject)
    if tPreBox ~= nil then
      local nPreDy = (_tTargetCm.by0 / 100) - tPreBox.y0
      if math.abs(nPreDy) > 0.02 and math.abs(nPreDy) < 50.0 then
        local px, py, pz = MoveObjectPos(moveObject)
        if px ~= nil then
          moveObject:SetTransform(TransformQ.Identity:WithPos(Vector3:new(px, py + nPreDy, pz)), {})
        end
      end
    end
  end
  local fnMeasure = _tOpts and _tOpts.fnMeasure or nil
  -- Second value: the move object, for the vanilla commit-check step (terrain flatten/join).
  return function()
    local tBox = nil
    if fnMeasure ~= nil then
      tBox = fnMeasure(moveObject)
    end
    if tBox == nil then
      for _, tPair in ipairs(QueryHits(ExpandY(_r, 25), _nFlag)) do
        if not _tOld[tPair.nRaw] then
          tBox = BoxUnion(tBox, ShapeBox(tPair.nRaw))
        end
      end
    end
    if tBox == nil then
      tBox = MoveObjectBox(moveObject)
    end
    if tBox == nil then
      Log("drift check skipped (no new pieces visible in preview)")
      return
    end
    local tNow = Centre(tBox)
    local dx = _tTargetCm.x - tNow.x
    local dz = _tTargetCm.z - tNow.z
    local dy
    if _tTargetCm.by0 ~= nil then
      dy = _tTargetCm.by0 - Cm(tBox.y0)
    else
      dy = _tTargetCm.y - tNow.y
    end
    local nOff = math.sqrt(dx * dx + dy * dy + dz * dz)
    if nOff <= c_nDriftToleranceCm then
      Log(string.format("drift %d cm before commit, no correction needed", math.floor(nOff + 0.5)))
      return
    end
    local px, py, pz = MoveObjectPos(moveObject)
    if px ~= nil then
      moveObject:SetTransform(TransformQ.Identity:WithPos(Vector3:new(px + dx / 100, py + dy / 100, pz + dz / 100)), {})
    else
      moveObject:SetTransform(TransformQ.Identity:WithPos(Vector3:new((_tTargetCm.x + dx) / 100,
        (_tTargetCm.y + dy) / 100, (_tTargetCm.z + dz) / 100)), {})
    end
    Log(string.format("drift %d cm (dx=%d dy=%d dz=%d) before commit, corrected",
      math.floor(nOff + 0.5), math.floor(dx + 0.5), math.floor(dy + 0.5), math.floor(dz + 0.5)))
  end, moveObject
end

local RawSet = function(_r, _nFlag)
  local tOld = {}
  for _, tPair in ipairs(QueryHits(_r, _nFlag)) do
    tOld[tPair.nRaw] = true
  end
  return tOld
end

-- ---- outgoing --------------------------------------------------------------------------------------------
local SendFencePieces -- defined with the open-fence helpers below
local RegionFields = function(_t, _r)
  _t.x0, _t.y0, _t.z0 = Cm(_r.x0), Cm(_r.y0), Cm(_r.z0)
  _t.x1, _t.y1, _t.z1 = Cm(_r.x1), Cm(_r.y1), Cm(_r.z1)
  return _t
end

local Yielding_SaveSelection = function(_sPrefix, _fnFill)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local selection = tWorldAPIs.worldserialisation:CreateSaveSelection()
  _fnFill(selection, tWorldAPIs)
  local sFile = BuildSync.NextClipFile(_sPrefix)
  local bOk, sError = ParkLoadSaveManager():SaveBlueprintToFile(Bridge.GetPrefix() .. sFile, selection, true)
  if not bOk then
    Log("blueprint save failed: " .. tostring(sError))
    return nil
  end
  return sFile
end

-- The path chunks touching _r saved as a blueprint (nil when the area holds none) plus their packet fields; the
-- area grows to the whole chunks. Third value false = the save failed.
local Yielding_CaptureRegion = function(_r)
  local _, tChunks, tBox = QueryPathChunks(_r)
  local tData = RegionFields({k = "path", n = #tChunks}, BoxUnion(_r, tBox))
  if #tChunks == 0 then
    return nil, tData, true
  end
  BuildSync.Breadcrumb("path region: save " .. #tChunks .. " chunks")
  local sFile = Yielding_SaveSelection("path_", function(_selection)
    for _, nChunk in ipairs(tChunks) do
      _selection:AddEntityID(nChunk)
    end
  end)
  if sFile == nil or tBox == nil then
    return nil, tData, false
  end
  local c = Centre(tBox)
  tData.cx, tData.cy, tData.cz = c.x, c.y, c.z
  tData.by0 = Cm(tBox.y0)
  tData.by1 = Cm(tBox.y1)
  tData.wp = 1
  local bTa, nTa = pcall(function() return api.world.GetWorldAPIs().volumes:GetVCTerrainAction() end)
  tData.ta = bTa and Logic.PathTerrainAction(nTa) or nil
  tData.tg = GroundTargetOf(tBox)
  return sFile, tData, true
end

local Job_ApplyPath
local Job_SendPath
local Job_ApplyFence
local Job_ApplyFencePieces

local c_nRegionHistoryLimit = 32
local AreaCm = function(_r)
  if _r == nil then
    return nil
  end
  return {x0 = Cm(_r.x0), x1 = Cm(_r.x1), z0 = Cm(_r.z0), z1 = Cm(_r.z1)}
end

local ForgetHistory = function(_tHist, _r)
  if _r == nil then
    return
  end
  for i = #_tHist, 1, -1 do
    if _tHist[i].r ~= nil and Logic.Overlaps(_tHist[i].r, _r) then
      table.remove(_tHist, i)
    end
  end
end

local RememberHistory = function(_tHist, _r, _tEntry)
  _tEntry.r = _r
  table.insert(_tHist, _tEntry)
  if #_tHist > c_nRegionHistoryLimit then
    table.remove(_tHist, 1)
  end
end

local FindPrevHistory = function(_tHist, _r)
  for i = #_tHist, 1, -1 do
    local t = _tHist[i]
    if t.r ~= nil and Logic.Overlaps(t.r, _r) then
      return t
    end
  end
  return nil
end

-- The partner's fence edits are the "before" of the player's next edit there: without them, adding a gate to the
-- partner's ring journaled an empty before, and Ctrl+Z tried to demolish the whole ring (live mp_fence_undo,
-- 2026-12-06). Received pieces are kept as the replayable state; a received blueprint lives in a reused receive
-- file and a refused or shifted (loopback ox) apply left an unknown state: those are "unknown", and an edit over
-- them is journaled without a replay (native undo only).
-- _bEmptied: the partner removed every fence there and that worked, so the state is known: nothing stands there.
local RememberRemoteFence = function(_tData, _bPieces, _bEmptied)
  local nOx = (_tData.ox or 0) / 100
  local r = Logic.RegionFromData(_tData)
  local tState = {sMode = "unknown"}
  if nOx == 0 and _bPieces then
    tState = {sMode = "pieces", tData = _tData}
  elseif nOx == 0 and _bEmptied then
    tState = {sMode = "habitat", tData = RegionFields({k = "fence", n = 0}, r)}
  end
  RememberHistory(s.tFenceHistory, Shift(r, nOx), tState)
end

-- What an own undo or redo leaves behind is the "before" of the next edit there.
local RememberReplayedFence = function(_sMode, _sFile, _tData)
  local r = Logic.RegionFromData(_tData)
  if r ~= nil then
    RememberHistory(s.tFenceHistory, r, {sMode = _sMode, sFile = _sFile, tData = _tData})
  end
end

local ReplayFencePieces = function(_tEntry, _bUndo)
  local tState = _bUndo and _tEntry.tBefore or _tEntry.tAfter
  local tArea = _tEntry.tArea
  RememberReplayedFence("pieces", nil, tState)
  Bridge.SendPacket(c_nRegionPacket, nil, tState)
  BuildSync.QueueRemote(function() Job_ApplyFencePieces(tState) end, false, c_bLiveFences, tArea)
end

local ReplayFenceBlueprint = function(_tEntry, _bUndo)
  local tState = _bUndo and _tEntry.tBefore or _tEntry.tAfter
  local tArea = _tEntry.tArea
  RememberReplayedFence(tState.sMode, tState.sFile, tState.tData)
  if tState.sMode == "pieces" then
    Bridge.SendPacket(c_nRegionPacket, nil, tState.tData)
    BuildSync.QueueRemote(function() Job_ApplyFencePieces(tState.tData) end, false, c_bLiveFences, tArea)
    return
  end
  local sPath = tState.sFile and (Bridge.GetPrefix() .. tState.sFile) or nil
  Bridge.SendPacket(c_nRegionPacket, tState.sFile, tState.tData)
  BuildSync.QueueRemote(function() Job_ApplyFence(sPath, tState.tData) end, sPath ~= nil, false, tArea)
end

-- A premade's walls join the premade's own undo step, so one Ctrl+Z removes the whole habitat (BLD-19).
local JournalFence = function(_tEntry, _bPremade)
  if not (_bPremade and _tEntry.fnReplay ~= nil and
      BuildSync.JournalFollowUp(nil, _tEntry.tArea, _tEntry.fnReplay, _tEntry.tPinnedFiles)) then
    BuildSync.JournalRegion("fence", _tEntry)
  end
end

local CountChunks = function(_r)
  local _, tChunks = QueryPathChunks(_r)
  return #tChunks
end

-- Packet fields with the area widened to _rOuter (cm), so replaying one state also removes the other's chunks.
local WithArea = function(_tData, _rOuter)
  local t = {}
  for k, v in pairs(_tData) do
    t[k] = v
  end
  return RegionFields(t, _rOuter)
end

-- BLD-17: applying a state deletes every chunk lying inside its area, so its file must hold them all. Redo clears the
-- area of both states (_rBoth); saved over the edit's own smaller area, it left gaps in the path beside the edit.
local Yielding_AfterOver = function(_rBoth, _sFile, _tData)
  if not Logic.Inside(_rBoth, Logic.RegionFromData(_tData)) then
    local sFile, tData, bOk = Yielding_CaptureRegion(_rBoth)
    if bOk then
      return {sFile = sFile, tData = tData}
    end
    Log("undo entry: saving the joined area failed, redo may leave gaps")
  end
  return {sFile = _sFile, tData = WithArea(_tData, _rBoth)}
end

-- The player's own path edit, undone and redone from its saved before/after area: Ctrl+Z keeps working after the
-- partner built (a remote apply clears the game's undo history; the engine has no undo-free commit).
local ReplayPath = function(_tEntry, _bUndo)
  local tState = _bUndo and _tEntry.tBefore or _tEntry.tAfter
  local rState = Logic.RegionFromData(tState.tData)
  if rState ~= nil then
    ForgetHistory(s.tPathHistory, rState)
    RememberHistory(s.tPathHistory, rState, {sFile = tState.sFile, tData = tState.tData})
  end
  -- Saved names are bare (path_N.bin); loading needs the engine path, like a received file.
  -- bKeepHistory preserves s.tPathHistory across own undo/redo; bSendAfter queues Job_SendPath only AFTER
  -- Job_ApplyPath (and any height reseat) commits cleanly so retries never send stale pre-undo state (BLD-12).
  local sPath = tState.sFile and (Bridge.GetPrefix() .. tState.sFile) or nil
  local tApply = setmetatable({bKeepHistory = true, bSendAfter = true}, {__index = tState.tData})
  local tArea = rState ~= nil and AreaCm(rState) or nil
  BuildSync.QueueRemote(function() Job_ApplyPath(sPath, tApply) end, sPath ~= nil, true, tArea)
end

-- Journals embedded path chunks created by a local premade scenery set (BLD-12) without sending a duplicate
-- path packet on initial placement (the premade travels whole via BuildSync k = "bp"). On Ctrl+Z / Ctrl+Y,
-- ReplayPath removes/restores the embedded path chunks locally and broadcasts the path update to peers.
local Job_JournalPremadePath = function(_rPath, _tWatch)
  local rExpanded = Expand(_rPath, c_nMarginM)
  local sFile, tData, bOk = Yielding_CaptureRegion(rExpanded)
  if not bOk then
    return
  end
  local bHadBefore = _tWatch ~= nil and _tWatch.bHasPathBefore == true
  if (tData.n or 0) == 0 and not bHadBefore then
    return
  end
  local rArea = Logic.RegionFromData(tData)
  local tBefore = (_tWatch ~= nil and _tWatch.tPrev ~= nil) and _tWatch.tPrev or FindPrevHistory(s.tPathHistory, rArea)
  if tBefore == nil then
    tBefore = {sFile = nil, tData = RegionFields({k = "path", n = 0}, rArea)}
  else
    tBefore = {sFile = tBefore.sFile, tData = tBefore.tData}
  end
  local rBoth = BoxUnion(rArea, Logic.RegionFromData(tBefore.tData))
  local tAfter = Yielding_AfterOver(rBoth, sFile, tData)
  local tEntry = {
    tBefore = {sFile = tBefore.sFile, tData = WithArea(tBefore.tData, rBoth)},
    tAfter = tAfter,
    tArea = AreaCm(rBoth),
    tPinnedFiles = {tBefore.sFile, sFile, tAfter.sFile ~= sFile and tAfter.sFile or nil},
  }
  tEntry.fnReplay = function(_bUndo) ReplayPath(tEntry, _bUndo) end
  RememberHistory(s.tPathHistory, rArea, {sFile = sFile, tData = tData})
  if not BuildSync.JournalFollowUp(nil, tEntry.tArea, tEntry.fnReplay, tEntry.tPinnedFiles) then
    BuildSync.JournalRegion("path", tEntry)
  end
  Log("journaled premade embedded path " .. RegionText(rBoth) .. ": " .. tostring(tData.n or 0) .. " chunks for Ctrl+Z/Ctrl+Y")
end

-- The edit's previous state, while the game's history still holds it (just after it settled): one native undo
-- step, save the area, one redo step. nil when there is nothing to step back (a remote apply cleared it). If the
-- redo does not bring the edit back, the saved after-state is re-placed.
local c_nCaptureHold = 5.0 -- s at most between its undo and its redo
local c_nCaptureIgnore = 0.3 -- s the capture's own undo/redo changes are dropped; the player's next stroke is not
local Yielding_CaptureBefore = function(_r, _sAfterFile, _tAfter)
  if not BuildSync.CanNativeStep(true) then
    return nil
  end
  local nAfter = CountChunks(_r)
  -- Each step re-arms the window; it closes shortly after the redo, so a stroke right after is still sent.
  local fnStep = function(_bUndo)
    -- The steps may also undo and redo an object: compared before the redo, its way there and back would be sent.
    local Cover = function(_bEnd)
      IgnoreArea(_r, c_nCaptureIgnore, true)
      BuildSync.HoldSettle(_bEnd and c_nCaptureIgnore or c_nCaptureHold)
    end
    Cover()
    local bOk = BuildSync.Yielding_NativeStep(_bUndo, Cover)
    Cover(not _bUndo or not bOk)
    return bOk
  end
  if not fnStep(true) then
    return nil
  end
  RememberGround(SampleGround(_r)) -- the ground as it was before the player's edit
  local sFile, tData, bOk = Yielding_CaptureRegion(_r)
  local bRedo = fnStep(false)
  local nNow = CountChunks(_r)
  if not bRedo or nNow ~= nAfter then
    Log("undo capture: redo did not bring the edit back (" .. nNow .. " of " .. nAfter .. " chunks), re-placing it")
    local sPath = _sAfterFile and (Bridge.GetPrefix() .. _sAfterFile) or nil
    BuildSync.QueueRemote(function() Job_ApplyPath(sPath, _tAfter) end, sPath ~= nil, true,
      {x0 = _tAfter.x0, x1 = _tAfter.x1, z0 = _tAfter.z0, z1 = _tAfter.z1})
  end
  if not bOk then
    Log("undo capture: saving the area before the edit failed, this edit is not undoable")
    return nil
  end
  return {sFile = sFile, tData = tData}
end

local c_tOwnTools = {path = {"path", "volume", "demolish"}, fence = {"boundary", "barrier", "fence", "habitat", "demolish"}}
local IsOwnTool = function(_sKind)
  local sTool = string.lower(BuildSync.GetTool())
  for _, sPart in ipairs(c_tOwnTools[_sKind]) do
    if string.find(sTool, sPart, 1, true) ~= nil then
      return true
    end
  end
  return false
end

-- _bReplay: an own undo/redo being sent; not journaled again.
-- _bRepair: the host's state of an area for everyone (ConflictSync), marked rp = 1 on the wire.
Job_SendPath = function(_r, _bReplay, _nTry, _b, _bRepair)
  BuildSync.Breadcrumb("path region " .. RegionText(_r) .. ": query")
  local sFile, tData, bOk = Yielding_CaptureRegion(_r)
  if not bOk then
    BuildSync.Count("path send failed")
    Log("path not sent (save failed or chunks have no box)")
    BuildSync.RetrySend("path", _nTry, function(_nNext) Job_SendPath(_r, _bReplay, _nNext, _b, _bRepair) end)
    return
  end
  local bPathTool = IsOwnTool("path")
  local bObject = not bPathTool and BuildSync.MovedIn(tData.x0, tData.z0, tData.x1, tData.z1)
  if not _bReplay and tData.n == 0 and bObject and not BuildSync.IsNativeUndo() then
    Log("path change " .. RegionText(_r) .. " is the footprint of an own object, not sent")
    return
  end
  BuildSync.Count("sent path region")
  if not _bReplay then
    local rArea = Logic.RegionFromData(tData)
    -- Prefer native capture when free; if a partner build cleared native history or the player is mid-drag,
    -- fall back to the cached previous state of this area so Ctrl+Z still survives partner builds.
    local tBefore = nil
    if not bObject then
      tBefore = Yielding_CaptureBefore(rArea, sFile, tData)
      if tBefore == nil then
        local tPrev = FindPrevHistory(s.tPathHistory, rArea)
        if tPrev ~= nil then
          tBefore = {sFile = tPrev.sFile, tData = tPrev.tData}
        elseif not BuildSync.CanNativeStep(true) then
          tBefore = {sFile = nil, tData = RegionFields({k = "path", n = 0}, rArea)}
        end
      end
    elseif (tData.n or 0) > 0 then
      -- Scenery set / facility created embedded path chunks (BLD-12): capture before-state from history (or empty)
      -- and attach to the overlapping scenery undo entry so one Ctrl+Z/Ctrl+Y undoes/redoes both cleanly.
      local tPrev = FindPrevHistory(s.tPathHistory, rArea)
      if tPrev ~= nil then
        tBefore = {sFile = tPrev.sFile, tData = tPrev.tData}
      else
        tBefore = {sFile = nil, tData = RegionFields({k = "path", n = 0}, rArea)}
      end
    end
    local tEntry = {tArea = AreaCm(rArea)}
    if tBefore ~= nil then
      -- Both states cover both areas: undo removes the edit's chunks, redo removes the restored ones.
      local rBoth = BoxUnion(rArea, Logic.RegionFromData(tBefore.tData))
      local tAfter = Yielding_AfterOver(rBoth, sFile, tData)
      tEntry = {
        tBefore = {sFile = tBefore.sFile, tData = WithArea(tBefore.tData, rBoth)},
        tAfter = tAfter,
        tArea = AreaCm(rBoth),
        tPinnedFiles = {tBefore.sFile, sFile, tAfter.sFile ~= sFile and tAfter.sFile or nil},
      }
      tEntry.fnReplay = function(_bUndo) ReplayPath(tEntry, _bUndo) end
    end
    RememberHistory(s.tPathHistory, rArea, {sFile = sFile, tData = tData})
    if not (bObject and tEntry.fnReplay ~= nil and
        BuildSync.JournalFollowUp(nil, tEntry.tArea, tEntry.fnReplay, tEntry.tPinnedFiles)) then
      BuildSync.JournalRegion("path", tEntry)
    end
  end
  Log("local path change " .. RegionText(_r) .. ": " .. tData.n .. " chunks" ..
    (sFile and (", blueprint " .. sFile) or ", area now empty") .. (_bReplay and " (own undo/redo)" or "") ..
    " [tool " .. BuildSync.GetTool() .. "]")
  tData.b = _b
  tData.rp = _bRepair and 1 or nil
  Bridge.SendPacket(c_nRegionPacket, sFile, tData)
end

-- ---- open fences: pieces ---------------------------------------------------------------------------------
-- Fields HabitatBoundaryEditMode fills for a brand-new post / panel (habitatboundaryeditmode.lua:3212,
-- 4067-4073), minus tFlexiColours, which is added fresh on the receiver.
local c_tPostFields = {"vPos", "vDir", "sBoundaryType", "nWorldHeight"}
local c_tPanelFields = {"vBasePosStart", "vDirStart", "nWorldHeightStart", "vBasePosEnd", "vDirEnd", "nWorldHeightEnd",
  "nPanelMode", "nHeightAngleStart", "nHeightAngleEnd", "nWindowCutDistFromBase", "nWindowCutDistFromTop",
  "nRandomUVLengthOffset", "nBoundaryExtraFlags", "sBoundaryType", "bHabitatWall", "nSmoothness", "nMaxDurability"}

local Arr = function()
  return setmetatable({}, api.json.GetArrayMetatable())
end

-- Whole connected fences: walk posts <-> panels so a fence is always replaced whole.
local CollectConnected = function(_tPosts, _tPanels)
  local api_hb = api.world.GetWorldAPIs().habitatboundary
  local tTodoPosts, tTodoPanels = {}, {}
  for _, o in pairs(_tPosts) do
    table.insert(tTodoPosts, o)
  end
  for _, o in pairs(_tPanels) do
    table.insert(tTodoPanels, o)
  end
  local nGuard = 0
  while (#tTodoPosts > 0 or #tTodoPanels > 0) and nGuard < c_nMaxEntities do
    nGuard = nGuard + 1
    local oPanel = table.remove(tTodoPanels)
    if oPanel ~= nil then
      pcall(function()
        local tData = oPanel:GetAllData()
        for _, oPost in ipairs({tData.oStartControlPost, tData.oEndControlPost}) do
          local key = EntityOf(oPost) or tostring(oPost)
          if _tPosts[key] == nil then
            _tPosts[key] = oPost
            table.insert(tTodoPosts, oPost)
          end
        end
      end)
    end
    local oPost = table.remove(tTodoPosts)
    if oPost ~= nil then
      pcall(function()
        for _, o in pairs(api_hb:GetPanelsConnectedToControlPost(oPost) or {}) do
          local key = EntityOf(o) or tostring(o)
          if _tPanels[key] == nil then
            _tPanels[key] = o
            table.insert(tTodoPanels, o)
          end
        end
      end)
    end
  end
end

-- A habitat's whole wall ring: everything connected to the boundary objects the habitat lists, and their box.
-- A habitat formed in this session lists only its gate panel (also one built with the vanilla tool, live
-- 2026-11-30); a blueprint of that list carried just the gate wall to the friend.
-- ponytail: takes every wall joined to the ring, also open walls running off it; fine while those are few.
local HabitatRing = function(_nHabitatID)
  local tPosts, tPanels = {}, {}
  pcall(function()
    local tObjects = api.world.GetWorldAPIs().habitatboundary:GetBoundaryObjectsForHabitat(_nHabitatID) or {}
    for o in pairs(tObjects.tControlPosts or {}) do
      tPosts[EntityOf(o) or tostring(o)] = o
    end
    for o in pairs(tObjects.tPanels or {}) do
      tPanels[EntityOf(o) or tostring(o)] = o
    end
  end)
  CollectConnected(tPosts, tPanels)
  local tBox = HabitatBoundaryBox(_nHabitatID)
  for _, t in ipairs({tPosts, tPanels}) do
    for _, o in pairs(t) do
      tBox = BoxUnion(tBox, BoundaryObjectBox(o))
    end
  end
  return tPosts, tPanels, tBox
end

local Pack = function(_tAll, _tFields)
  local tOut = {f = {}, v = {}}
  for _, sKey in ipairs(_tFields) do
    local v = _tAll[sKey]
    local x, y, z = Vec3(v)
    if x ~= nil then
      local a = Arr()
      a[1], a[2], a[3] = x, y, z
      tOut.v[sKey] = a
    elseif type(v) == "number" or type(v) == "string" or type(v) == "boolean" then
      tOut.f[sKey] = v
    end
  end
  return tOut
end

-- _tGates (optional): gates the receiver places on the rebuilt walls, {f = {sPropName, nTop}, v = {vPos, vDir}}.
-- _bPremade: walls of an own premade blueprint (sent whole as k = "bp"): journaled for Ctrl+Z, never sent (BLD-19).
SendFencePieces = function(_r, _tPosts, _tPanels, _tGates, _b, _bRepair, _bPremade)
  CollectConnected(_tPosts, _tPanels)
  local tData = {k = "fence", mode = "pieces", posts = Arr(), panels = Arr(), gates = _tGates}
  local tIndex, tPostPos, tBox = {}, {}, nil
  for key, oPost in pairs(_tPosts) do
    local bOk, tAll = pcall(function() return oPost:GetAllData() end)
    if bOk and tAll ~= nil then
      table.insert(tData.posts, Pack(tAll, c_tPostFields))
      local nIdx = #tData.posts
      tIndex[key] = nIdx
      local px, py, pz = Vec3(tAll.vPos)
      if px ~= nil then
        tPostPos[nIdx] = {px, py, pz}
      end
      tBox = BoxUnion(tBox, BoundaryObjectBox(oPost))
    end
  end
  local FindPostByPos = function(_vPos)
    local x, y, z = Vec3(_vPos)
    if x == nil then
      return nil
    end
    local nBest, nBestD2 = nil, 0.15 * 0.15
    for idx, p in pairs(tPostPos) do
      local dx, dz = p[1] - x, p[3] - z
      local d2 = dx * dx + dz * dz
      if d2 <= nBestD2 then
        nBest, nBestD2 = idx, d2
      end
    end
    return nBest
  end
  for _, oPanel in pairs(_tPanels) do
    local bOk, tAll = pcall(function() return oPanel:GetAllData() end)
    if bOk and tAll ~= nil then
      local tPacked = Pack(tAll, c_tPanelFields)
      tPacked.s = tIndex[EntityOf(tAll.oStartControlPost) or tostring(tAll.oStartControlPost)] or FindPostByPos(tAll.vBasePosStart)
      tPacked.e = tIndex[EntityOf(tAll.oEndControlPost) or tostring(tAll.oEndControlPost)] or FindPostByPos(tAll.vBasePosEnd)
      if tPacked.s ~= nil and tPacked.e ~= nil then
        table.insert(tData.panels, tPacked)
      end
      tBox = BoxUnion(tBox, BoundaryObjectBox(oPanel))
    end
  end
  local r = BoxUnion(_r, tBox and Expand(tBox, c_nMarginM) or nil)
  RegionFields(tData, r)
  tData.n = #tData.posts + #tData.panels
  BuildSync.Count("sent fence pieces")
  if not _bRepair then
    local tPrev = FindPrevHistory(s.tFenceHistory, r)
    local rBoth = tPrev ~= nil and BoxUnion(r, tPrev.r) or r
    local tBefore = tPrev ~= nil and tPrev.sMode == "pieces" and WithArea(tPrev.tData, rBoth) or
      RegionFields({k = "fence", mode = "pieces", posts = Arr(), panels = Arr(), n = 0}, rBoth)
    local tAfter = WithArea(tData, rBoth)
    local tEntry = {tBefore = tBefore, tAfter = tAfter, tArea = AreaCm(rBoth)}
    if tPrev == nil or tPrev.sMode ~= "unknown" then
      tEntry.fnReplay = function(_bUndo) ReplayFencePieces(tEntry, _bUndo) end
    end
    RememberHistory(s.tFenceHistory, r, {sMode = "pieces", tData = tData})
    JournalFence(tEntry, _bPremade)
  end
  if _bPremade then
    Log("journaled premade open fence " .. RegionText(r) .. ": " .. tData.n .. " pieces for Ctrl+Z/Ctrl+Y")
    return
  end
  tData.b = _b
  tData.rp = _bRepair and 1 or nil
  Log("local open fence change " .. RegionText(r) .. ": " .. #tData.posts .. " posts, " .. #tData.panels ..
    " panels, " .. (_tGates and #_tGates or 0) .. " gates (no habitat record) [tool " .. BuildSync.GetTool() .. "]")
  Bridge.SendPacket(c_nRegionPacket, nil, tData)
end

local Job_SendFence
-- _bRepair: not an edit of the player's own.
Job_SendFence = function(_r, _nTry, _b, _bRepair, _bPremade)
  BuildSync.Breadcrumb("fence region " .. RegionText(_r) .. ": query")
  local tWorldAPIs = api.world.GetWorldAPIs()
  local tPosts, tPanels, tHabitats, nHits = QueryFencePieces(_r)
  local nPieces = 0
  for _ in pairs(tPosts) do
    nPieces = nPieces + 1
  end
  for _ in pairs(tPanels) do
    nPieces = nPieces + 1
  end
  local tHabitatEntities, tBox = {}, nil
  for nHabitatID in pairs(tHabitats) do
    local bOk, nEntity = pcall(function()
      return tWorldAPIs.habitat:GetEntityIDFromHabitatID(nHabitatID)
    end)
    if bOk and nEntity ~= nil then
      local tRingPosts, tRingPanels, tRingBox = HabitatRing(nHabitatID)
      table.insert(tHabitatEntities, {nHabitatID = nHabitatID, nEntity = nEntity, tPosts = tRingPosts, tPanels = tRingPanels})
      tBox = BoxUnion(tBox, tRingBox)
    end
  end
  -- A habitat that lists only part of its ring (formed this session, see HabitatRing) cannot travel as a
  -- blueprint: it holds only the listed walls. Send the ring as pieces with its gates; the receiver re-forms it.
  local tGates = nil
  for _, tHabitat in ipairs(tHabitatEntities) do
    local nListed, nRing, tHabGates = 0, 0, {}
    pcall(function()
      local api_hb = tWorldAPIs.habitatboundary
      local tObjects = api_hb:GetBoundaryObjectsForHabitat(tHabitat.nHabitatID) or {}
      for _ in pairs(tObjects.tPanels or {}) do
        nListed = nListed + 1
      end
      for oProp in pairs(tObjects.tAttachableProps or {}) do
        local oPanel = api_hb:GetPanelForAttachableProp(oProp)
        local tPanel = oPanel and oPanel:GetAllData() or {}
        local tGate = Pack(oProp:GetAllData(), {"vPos", "vDir", "sPropName"})
        tGate.f.nTop = math.max(tPanel.nWorldHeightStart or 0, tPanel.nWorldHeightEnd or 0)
        table.insert(tHabGates, tGate)
      end
    end)
    for key, o in pairs(tHabitat.tPanels) do
      nRing = nRing + 1
      tPanels[key] = o
    end
    for key, o in pairs(tHabitat.tPosts) do
      tPosts[key] = o
    end
    -- PZ2COOP_TEST_FENCE_PIECES (autotest only): a habitat the test built lists its whole ring; send it the way a
    -- vanilla-tool habitat travels.
    if nRing > nListed or global.rawget(global, "PZ2COOP_TEST_FENCE_PIECES") == true then
      tGates = tGates or Arr()
      for _, tGate in ipairs(tHabGates) do
        table.insert(tGates, tGate)
      end
    end
  end
  if tGates ~= nil then
    Log("fence send: a habitat lists part of its ring, sending its walls as pieces with " .. #tGates .. " gates")
    return SendFencePieces(_r, tPosts, tPanels, tGates, _b, _bRepair, _bPremade)
  end
  -- The whole habitat boundary is replaced, so the area grows to cover it.
  local r = BoxUnion(_r, tBox and Expand(tBox, c_nMarginM) or nil)
  local tData = RegionFields({k = "fence", n = #tHabitatEntities}, r)
  local sFile = nil
  if #tHabitatEntities > 0 then
    BuildSync.Breadcrumb("fence region: save " .. #tHabitatEntities .. " habitat boundaries")
    sFile = Yielding_SaveSelection("fence_", function(_selection, _tWorldAPIs)
      for _, tHabitat in ipairs(tHabitatEntities) do
        -- BlueprintSaveHelper.AddHabitatToSaveSelection without the contents
        _selection:AddEntityID(tHabitat.nEntity)
        local bRoof, nRoof = pcall(function()
          return _tWorldAPIs.habitatboundary:GetRoof(tHabitat.nEntity)
        end)
        if bRoof and nRoof ~= nil then
          _selection:AddEntityID(nRoof)
        end
        pcall(function()
          local tObjects = _tWorldAPIs.habitatboundary:GetBoundaryObjectsForHabitat(tHabitat.nHabitatID)
          for oProp in pairs(tObjects.tAttachableProps or {}) do
            _selection:AddEntityID(oProp:EntityID())
          end
        end)
      end
    end)
    if sFile == nil or tBox == nil then
      BuildSync.Count("fence send failed")
      Log("fence not sent (" .. (sFile == nil and "save failed" or "boundary has no box") .. ")")
      BuildSync.RetrySend("fence", _nTry, function(_nNext) Job_SendFence(_r, _nNext, _b, _bRepair, _bPremade) end)
      return
    end
    local c = Centre(tBox)
    tData.cx, tData.cy, tData.cz = c.x, c.y, c.z
    tData.by0 = Cm(tBox.y0)
    -- BLD-23: re-targeting puts the centre of the blueprint's outer box (net roof included) on the centre of the walls:
    -- an uneven aviary landed 1.1 m beside its place.
    tData.wp = 1
  elseif nPieces > 0 then
    return SendFencePieces(_r, tPosts, tPanels, nil, _b, _bRepair, _bPremade)
  end
  BuildSync.Count("sent fence region")
  if not _bRepair then
    local tPrev = FindPrevHistory(s.tFenceHistory, r)
    local rBoth = tPrev ~= nil and BoxUnion(r, tPrev.r) or r
    local tBefore = tPrev ~= nil and tPrev.sMode ~= "unknown"
      and {sMode = tPrev.sMode, sFile = tPrev.sFile, tData = WithArea(tPrev.tData, rBoth)}
      or {sMode = "habitat", sFile = nil, tData = RegionFields({k = "fence", n = 0}, rBoth)}
    local tAfter = {sMode = "habitat", sFile = sFile, tData = WithArea(tData, rBoth)}
    local tEntry = {tBefore = tBefore, tAfter = tAfter, tArea = AreaCm(rBoth), tPinnedFiles = {tBefore.sFile, sFile}}
    if tPrev == nil or tPrev.sMode ~= "unknown" then
      tEntry.fnReplay = function(_bUndo) ReplayFenceBlueprint(tEntry, _bUndo) end
    end
    RememberHistory(s.tFenceHistory, r, {sMode = "habitat", sFile = sFile, tData = tData})
    JournalFence(tEntry, _bPremade)
  end
  if _bPremade then
    Log("journaled premade fence " .. RegionText(r) .. ": " .. #tHabitatEntities .. " habitats for Ctrl+Z/Ctrl+Y")
    return
  end
  tData.b = _b
  tData.rp = _bRepair and 1 or nil
  Log("local fence change " .. RegionText(r) .. ": " .. nPieces .. " pieces, " .. #tHabitatEntities ..
    " habitats (" .. nHits .. " hits)" .. (sFile and (", blueprint " .. sFile) or ", area now empty") ..
    " [tool " .. BuildSync.GetTool() .. "]")
  Bridge.SendPacket(c_nRegionPacket, sFile, tData)
end

-- ---- incoming --------------------------------------------------------------------------------------------
local RegionFromData = function(...) return Logic.RegionFromData(...) end
-- wp = 1: the blueprint is placed where it was saved (+ ox, + the kdy height fix), not re-targeted to cx/cy/cz.
local TargetOf = function(...) return Logic.TargetOf(...) end
-- The terrain action a received path is placed with: the sender's (ta), else the path tool default.
local PathTerrainAction = function(_tData)
  local n = Logic.PathTerrainAction(_tData.ta)
  if n == nil then
    local bOk, nDefault = pcall(function() return api.world.GetWorldAPIs().volumes.TerrainActionType_FlattenOnGround end)
    n = bOk and Logic.PathTerrainAction(nDefault) or nil
  end
  return n
end

-- Bottom/top of the path pieces that are new since tOld, minus the sender's bottom/top (cm); nil if none visible.
-- BLD-15: cross-check top (by1) when present so a re-tessellated lower/upper seam chunk on a sloped path never
-- triggers a bogus uniform vertical re-place that disconnects the slope.
local MeasurePathDy = function(_r, _tOld, _nBy0, _sRoute, _nBy1)
  if _nBy0 == nil then
    return nil
  end
  local tNew = nil
  for _, tPair in ipairs(QueryHits(ExpandY(_r, Logic.c_nPathMeasureExpandYM), s.tFlags.path)) do
    if not _tOld[tPair.nRaw] then
      local tBox = ShapeBox(tPair.nRaw)
      if Logic.PathMeasureHitFits(tBox, _r) then
        tNew = BoxUnion(tNew, tBox)
      end
    end
  end
  if tNew == nil then
    return nil
  end
  local nDy0 = Cm(tNew.y0) - _nBy0
  local nDy1 = _nBy1 ~= nil and (Cm(tNew.y1) - _nBy1) or nil
  local nDy = Logic.ConsistentPathDy(nDy0, nDy1, c_nDriftToleranceCm)
  s.nLastPathDy = nDy
  if nDy1 ~= nil and nDy ~= nDy0 then
    Log(string.format("MEASURE path route=%s bottom=%d sender=%d dy0=%d dy1=%d -> dy=%d (sloped seam ignored)",
      _sRoute, Cm(tNew.y0), _nBy0, nDy0, nDy1, nDy))
  else
    Log(string.format("MEASURE path route=%s bottom=%d sender=%d dy=%d", _sRoute, Cm(tNew.y0), _nBy0, nDy))
  end
  return nDy
end

-- The preview drift check cannot see where path pieces really land: it read 0 cm while the commit put them
-- a fixed, blueprint-specific offset off (+26 / -83 cm, autotest mirror_place 2026-11-27). So measure after
-- the commit and re-place once with the target shifted by that offset; it is constant, so one pass lands it.
-- Clamped to Logic.c_nMaxPathHeightFixCm and echo-suppressed over the unioned Y band so an unrelated lower chunk
-- can never trigger a runaway upward ping-pong loop (BLD-08).
local CorrectPathHeight = function(_sFile, _tData, _nDy)
  if _nDy ~= nil and not _tData.bReseat and _tData.by0 ~= nil and math.abs(_nDy) > Logic.c_nMaxPathHeightFixCm then
    Log(string.format("path height offset %d cm exceeds sanity clamp (%d cm): skipping re-place",
      _nDy, Logic.c_nMaxPathHeightFixCm))
    return false
  end
  if not Logic.ShouldCorrectPathHeight(_nDy, c_nDriftToleranceCm, _tData.bReseat, _tData.by0) then
    return false
  end
  local rOrig = Shift(RegionFromData(_tData), (_tData.ox or 0) / 100)
  local rUnion = Logic.ShiftedRegionY(rOrig, _nDy)
  IgnoreArea(rUnion, c_nIgnoreAfterApply + 2.0, true)
  local tAgain = setmetatable({bReseat = true, nTargetBy0 = _tData.by0, nTargetBy1 = _tData.by1,
    by0 = _tData.by0 - _nDy, by1 = _tData.by1 ~= nil and (_tData.by1 - _nDy) or nil,
    cy = (_tData.cy or 0) - _nDy, kdy = (_tData.kdy or 0) - _nDy, tIgnoreY = {y0 = rUnion.y0, y1 = rUnion.y1}},
    {__index = _tData})
  Log("path landed " .. _nDy .. " cm off its target: re-placing once with the offset corrected")
  local nDx = _tData.ox or 0
  local tArea = {x0 = _tData.x0 + nDx, x1 = _tData.x1 + nDx, z0 = _tData.z0, z1 = _tData.z1}
  BuildSync.QueueRemote(function() Job_ApplyPath(_sFile, tAgain) end, _sFile ~= nil, true, tArea)
  return true
end

Job_ApplyPath = function(_sFile, _tData)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local r = Shift(RegionFromData(_tData), (_tData.ox or 0) / 100)
  if not Logic.IsValidRegion(r) then
    Log("remote path region skipped (invalid bounds)")
    BuildSync.Fail("path")
    return
  end
  local rQuery = _tData.tIgnoreY ~= nil and {x0 = r.x0, x1 = r.x1, z0 = r.z0, z1 = r.z1,
    y0 = math.min(r.y0, _tData.tIgnoreY.y0), y1 = math.max(r.y1, _tData.tIgnoreY.y1)} or r
  local bReseat = _tData.bReseat == true
  if not _tData.bKeepHistory then
    ForgetHistory(s.tPathHistory, rQuery)
  end
  BuildSync.Breadcrumb("apply path region " .. RegionText(r) .. ": query own chunks")
  local ms, tOldChunks = QueryPathChunks(rQuery, rQuery)
  local tOld = RawSet(rQuery, s.tFlags.path)
  local gBefore = SampleGround(r)
  if (_tData.n or 0) > 0 then
    RememberGround(gBefore)
  end
  -- Shape the ground first: once the path is down, a dab cannot lift ground up into it (BLD-07, the same
  -- 174 cells stayed up to 10 cm low through every pass, live 2026-11-30). The pass after the place fixes cuts.
  Yielding_ConformGround(r, _tData)
  -- PZ2COOP_FORCE_EDITOR (autotest only): take the editor route with the tool open but no live preview.
  local bForce = global.rawget(global, "PZ2COOP_FORCE_EDITOR") == true and not bReseat
  if not BuildSync.IsUndoFree() or bForce then
    -- The path tool holds a preview while open: hand the change to the active editor (the route remote
    -- buildings use) so the friend's path shows now, not after the player closes the tool.
    local tTarget = type(_tData.cx) == "number" and TargetOf(_tData) or nil
    local tNote = {x = Cm((r.x0 + r.x1) / 2), y = Cm((r.y0 + r.y1) / 2), z = Cm((r.z0 + r.z1) / 2)}
    local bDone = BuildSync.Yielding_ModeOperation("path region", tNote, function(clh)
      PrepareHierarchy(clh)
      -- Load first: a failed load must not leave the old chunks deleted.
      if _sFile ~= nil and (_tData.n or 0) > 0 and tTarget ~= nil then
        local fnAdjust, moveObject = Yielding_PlaceBlueprint(clh, _sFile, tTarget, r, s.tFlags.path, tOld)
        if fnAdjust == nil then
          return
        end
        BuildSync.VanillaPlacementCommitStep(clh, moveObject, PathTerrainAction(_tData))
      end
      if #tOldChunks > 0 then
        local SceneryUtils = require("Editors.Scenery.Utils.SceneryUtils")
        local composite = clh:CreateCompositeObject({})
        SceneryUtils.StartDeletePathVolumeChunks(clh, composite, ms, tWorldAPIs)
        composite:Destroy()
      end
    end)
    if bDone == nil then
      BuildSync.RequestRetry()
      return
    end
    IgnoreArea(rQuery, nil, bReseat)
    if bDone and #tOldChunks > 0 then
      Yielding_RestoreGround(r, gBefore)
    end
    if bDone then
      Yielding_ConformGround(r, _tData, true)
    end
    -- This route has no drift check: measure, and (variant d) re-seat through our own change list once the
    -- player's tool frees the undo system.
    local nDy = bDone and MeasurePathDy(r, tOld, _tData.nTargetBy0 or (tTarget and tTarget.by0),
      bReseat and "corrected-editor" or "editor", _tData.nTargetBy1 or _tData.by1) or nil
    local bReseating = CorrectPathHeight(_sFile, _tData, nDy)
    if bDone then
      BuildSync.Count("applied path region")
      if _tData.bSendAfter and not bReseating then
        BuildSync.QueueJob(function() Job_SendPath(Logic.RegionFromData(_tData), true) end, true)
      end
    else
      BuildSync.Fail("path")
    end
    Log("remote path region " .. RegionText(r) .. (bDone and " applied in the open editor" or " rejected by the editor") ..
      ": removed " .. #tOldChunks .. ", placed " .. tostring(_tData.n or 0) .. " chunks")
    return
  end
  local TryOwnCommit = function(_nTa)
    local h = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
    PrepareHierarchy(h)
    if #tOldChunks > 0 then
      BuildSync.Breadcrumb("apply path region: remove " .. #tOldChunks .. " own chunks")
      local SceneryUtils = require("Editors.Scenery.Utils.SceneryUtils")
      local composite = h:CreateCompositeObject({})
      SceneryUtils.StartDeletePathVolumeChunks(h, composite, ms, tWorldAPIs)
      composite:Destroy()
    end
    local fnAdjust, moveObject = nil, nil
    if _sFile ~= nil and (_tData.n or 0) > 0 then
      BuildSync.Breadcrumb("apply path region: load and place " .. tostring(_sFile))
      fnAdjust, moveObject = Yielding_PlaceBlueprint(h, _sFile, TargetOf(_tData), r, s.tFlags.path, tOld)
      if fnAdjust == nil then
        return "load_failed"
      end
    end
    BuildSync.Breadcrumb("apply path region: preview, commit")
    return Yielding_CommitRegion(h, fnAdjust, true, moveObject, _nTa)
  end
  local nPrimaryTa = PathTerrainAction(_tData)
  local bCommitted = TryOwnCommit(nPrimaryTa)
  if bCommitted == "load_failed" then
    BuildSync.Fail("path")
    return
  end
  if bCommitted == nil then
    return
  end
  -- BLD-15: sloped path moves with FlattenOnGround(1)/Tunnel(2) can be refused with bMalformedPathPart /
  -- bMalformedPathPart_Tunnel; retry with PathJoinPartFlatten(3) then None(0) since tg already conformed ground.
  if bCommitted == false and _sFile ~= nil and (_tData.n or 0) > 0 then
    for _, nFallbackTa in ipairs(Logic.PathRetryActions(nPrimaryTa)) do
      Log("remote path region: retrying with fallback terrain action " .. tostring(nFallbackTa))
      local bRetry = TryOwnCommit(nFallbackTa)
      if bRetry == nil then
        return
      end
      if bRetry == true then
        bCommitted = true
        break
      end
    end
  end
  IgnoreArea(rQuery, nil, bReseat)
  if bCommitted and #tOldChunks > 0 then
    Yielding_RestoreGround(r, gBefore)
  end
  if bCommitted then
    Yielding_ConformGround(r, _tData, true)
  end
  local bReseating = false
  if bCommitted and type(_tData.cx) == "number" then
    bReseating = CorrectPathHeight(_sFile, _tData, MeasurePathDy(r, tOld, _tData.nTargetBy0 or _tData.by0,
      bReseat and "corrected" or "own", _tData.nTargetBy1 or _tData.by1))
  end
  if bCommitted then
    BuildSync.Count("applied path region")
    if _tData.bSendAfter and not bReseating then
      BuildSync.QueueJob(function() Job_SendPath(Logic.RegionFromData(_tData), true) end, true)
    end
  else
    BuildSync.Fail("path")
  end
  Log("remote path region " .. RegionText(r) .. (bCommitted and " applied" or " rejected") .. ": removed " ..
    #tOldChunks .. ", placed " .. tostring(_tData.n or 0) .. " chunks")
end

-- Replaces fences in the area: when a habitat-boundary blueprint is attached, puts BOTH the demolish of old
-- fences AND the new blueprint placement in ONE atomic change list when possible (or safely falls back to
-- two-step with rollback protection) so a refused glass/aquarium wall edit NEVER deletes the player's walls!
Job_ApplyFence = function(_sFile, _tData)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local api_hb = tWorldAPIs.habitatboundary
  local r = Shift(RegionFromData(_tData), (_tData.ox or 0) / 100)
  local bHasBlueprint = _sFile ~= nil and (_tData.n or 0) > 0
  -- The walls this apply takes down are reported while it still runs, outside the apply guard: muted from the
  -- start, or they went back to the sender as the player's own fence edit (fence_2.bin echo, live probe
  -- mp_fence_undo 2026-12-06: removed-wall boxes at t=8.62, the old end-of-apply mute at t=8.76).
  IgnoreArea(r)
  BuildSync.Breadcrumb("apply fence region " .. RegionText(r) .. ": query own fences")
  local tPosts, tPanels, _, _, tProps, tPillars, tRoofs = QueryFencePieces(ExpandY(r, 12))
  CollectConnected(tPosts, tPanels)
  tRoofs = RoofsOfFences(tRoofs, tPosts, tPanels)
  local selection, nOld = BuildBoundarySelection(tPosts, tPanels, tProps, tPillars, tRoofs)
  local tOldHabs = SnapshotHabitatEntities()
  local tOldRaw = RawSet(ExpandY(r, 40), s.tFlags.fence)

  -- Snapshot old fences to a local backup file before any two-step demolish so we can restore them if
  -- the incoming blueprint is rejected (e.g. changing wall type to glass near water/scenery).
  local sBackupFile = nil
  local tBackupTarget = nil
  if nOld > 0 and bHasBlueprint then
    local tBackupHabs = {}
    local tBackupBox = nil
    for _, o in pairs(tPanels) do
      pcall(function()
        for nHabID in pairs(api_hb:GetHabitatsFromBoundaryObject(o) or {}) do
          tBackupHabs[nHabID] = true
        end
      end)
      tBackupBox = BoxUnion(tBackupBox, BoundaryObjectBox(o))
    end
    for _, o in pairs(tPosts) do
      tBackupBox = BoxUnion(tBackupBox, BoundaryObjectBox(o))
    end
    local tHabEnts = {}
    for nHabID in pairs(tBackupHabs) do
      local bOk, nEnt = pcall(tWorldAPIs.habitat.GetEntityIDFromHabitatID, tWorldAPIs.habitat, nHabID)
      if bOk and nEnt ~= nil then
        table.insert(tHabEnts, {nHabitatID = nHabID, nEntity = nEnt})
      end
    end
    if #tHabEnts > 0 and tBackupBox ~= nil then
      sBackupFile = Yielding_SaveSelection("fence_bak_", function(_selection, _tw)
        for _, tH in ipairs(tHabEnts) do
          _selection:AddEntityID(tH.nEntity)
          local bRoof, nRoof = pcall(_tw.habitatboundary.GetRoof, _tw.habitatboundary, tH.nEntity)
          if bRoof and nRoof ~= nil then
            _selection:AddEntityID(nRoof)
          end
          pcall(function()
            local tObjs = _tw.habitatboundary:GetBoundaryObjectsForHabitat(tH.nHabitatID)
            for oProp in pairs(tObjs.tAttachableProps or {}) do
              _selection:AddEntityID(oProp:EntityID())
            end
          end)
        end
      end)
      if sBackupFile ~= nil then
        local bc = Centre(tBackupBox)
        tBackupTarget = {x = bc.x, y = bc.y, z = bc.z, by0 = Cm(tBackupBox.y0)}
      end
    end
  end

  if nOld > 0 then
    BuildSync.Breadcrumb("apply fence region: demolish " .. nOld .. " own fence pieces")
    local TryDemolish = function(_bForceLimbo)
      local h = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
      PrepareFenceHierarchy(h)
      local cl = h:GetHabitatBoundaryChangeList()
      h:BeginVolumeModificationsBlock()
      api_hb:DeleteMultiSelection(selection, {oHabitatBoundaryChangeList = cl, sBoundaryType = "Brick_Red"})
      for nRoof in pairs(tRoofs or {}) do
        pcall(function()
          local nHabID = api_hb:GetRoofHabitat(nRoof)
          if nHabID ~= nil then
            cl:RemoveRoof(nHabID)
          end
        end)
      end
      HandleLakesInLimbo(h, _bForceLimbo)
      cl:RefreshAdjacentPosts()
      h:EndVolumeModificationsBlock()
      api_hb:AddCashDeltaOperation(cl, false)
      -- Demolish never places a blueprint or flattens terrain: pass _bPlacement = false so
      -- VanillaPlacementCommitStep does not re-enable SetPerformTerrainModificationsModifyVolumes(true)
      -- and trigger bDisruptsLakePlacement next to water (BLD-16).
      return Yielding_CommitRegion(h, nil, false)
    end
    local bDeleted = TryDemolish(false)
    if bDeleted == nil then
      return
    end
    if not bDeleted then
      Log("remote fence region: retrying demolish with forced LakesInLimbo")
      bDeleted = TryDemolish(true)
      if bDeleted == nil then
        return
      end
    end
    if not bDeleted then
      BuildSync.Fail("fence")
      Log("remote fence region: could not remove own fences, placement skipped")
      return
    end
    IgnoreArea(r)
  end
  if bHasBlueprint then
    local fnMeasureFence = function(_moveObject)
      return MeasureNewHabitatsBox(tOldHabs) or MeasureNewFencePiecesBox(r, tOldRaw) or MoveObjectBox(_moveObject)
    end
    BuildSync.Breadcrumb("apply fence region: load and place " .. tostring(_sFile))
    local h = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
    PrepareFenceHierarchy(h)
    HandleLakesInLimbo(h, false)
    local fnAdjust = Yielding_PlaceBlueprint(h, _sFile, TargetOf(_tData), r, s.tFlags.fence, tOldRaw, {fnMeasure = fnMeasureFence})
    if fnAdjust == nil then
      BuildSync.Fail("fence")
      return
    end
    BuildSync.Breadcrumb("apply fence region: preview, commit")
    local bPlaced = Yielding_CommitRegion(h, fnAdjust, true)
    if bPlaced == nil then
      return
    end
    if not bPlaced then
      -- Retry once with relaxed terrain modification flags and forced LakesInLimbo (glass/acrylic/Null near water).
      Log("remote fence region: retrying placement with relaxed terrain volume flags")
      local h2 = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
      PrepareFenceHierarchy(h2)
      HandleLakesInLimbo(h2, true)
      local fnAdjust2 = Yielding_PlaceBlueprint(h2, _sFile, TargetOf(_tData), r, s.tFlags.fence, tOldRaw, {fnMeasure = fnMeasureFence})
      if fnAdjust2 ~= nil then
        local bRetryOk = Yielding_CommitRegion(h2, fnAdjust2, false)
        if bRetryOk == true then
          bPlaced = true
        end
      end
    end
    if not bPlaced and sBackupFile ~= nil and tBackupTarget ~= nil then
      -- Roll back our demolished walls so a refused remote fence edit never leaves the player with missing walls.
      Log("remote fence region: placement rejected, restoring previous walls from backup")
      local hBak = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
      PrepareFenceHierarchy(hBak)
      HandleLakesInLimbo(hBak)
      local fnAdjBak = Yielding_PlaceBlueprint(hBak, Bridge.GetPrefix() .. sBackupFile, tBackupTarget, r, s.tFlags.fence,
        tOldRaw, {fnMeasure = fnMeasureFence})
      if fnAdjBak ~= nil then
        Yielding_CommitRegion(hBak, fnAdjBak, false)
      end
    end
    if bPlaced then
      BuildSync.Count("applied fence region")
    else
      BuildSync.Fail("fence")
    end
    Log("remote fence region " .. RegionText(r) .. (bPlaced and " placed" or " rejected") .. " (removed " ..
      nOld .. " own pieces first)")
  else
    BuildSync.Count("applied fence region")
    Log("remote fence region " .. RegionText(r) .. ": removed " .. nOld .. " own pieces, nothing to place")
    IgnoreArea(r)
    return true
  end
  IgnoreArea(r)
end

-- "Aquarium" habitats use acrylic panels; Glass / Glass_One_Way / Brick / etc. belong to Standard barriers.
local HabitatTypeFor = function(...) return Logic.HabitatTypeFor(...) end

local c_tPosVectorKeys = {
  vPos = true,
  vBasePosStart = true,
  vBasePosEnd = true,
  vBasePos = true,
}

local c_tDirVectorKeys = {
  vDir = true,
  vDirStart = true,
  vDirEnd = true,
}

local IsFiniteNum = function(...) return Logic.IsFiniteNum(...) end
local IsSafeBoundaryType = function(...) return Logic.IsSafeBoundaryType(...) end
local NormDir = function(...) return Logic.NormDir(...) end

local Unpack = function(_t, _nDx, _bPanel)
  local tData = {}
  for k, v in pairs(_t.f or {}) do
    if k == "sBoundaryType" then
      if IsSafeBoundaryType(v) then
        tData[k] = v
      end
    elseif type(v) == "boolean" or IsFiniteNum(v) then
      tData[k] = v
    end
  end
  for k, a in pairs(_t.v or {}) do
    if type(a) == "table" and IsFiniteNum(a[1]) and IsFiniteNum(a[2]) and IsFiniteNum(a[3]) then
      if c_tPosVectorKeys[k] then
        -- Position vectors shift with loopback offset _nDx.
        tData[k] = Vector3:new(a[1] + _nDx, a[2], a[3])
      elseif c_tDirVectorKeys[k] then
        -- Direction vectors NEVER shift with _nDx and must remain unit length.
        local dx, dy, dz = NormDir(a[1], a[2], a[3])
        tData[k] = Vector3:new(dx, dy, dz)
      end
    end
  end
  local bIsNull = Logic.NormalizeBoundaryPiece(tData, _bPanel)
  if tData.sBoundaryType ~= nil and not bIsNull then
    local sPrimary = HabitatTypeFor(tData.sBoundaryType)
    local sFallback = sPrimary == "Aquarium" and "Standard" or "Aquarium"
    local bOk, tFlexi = pcall(function()
      return api.world.GetWorldAPIs().habitatboundary:NewFlexiColourDataForBoundaryType(sPrimary, tData.sBoundaryType)
    end)
    if not (bOk and tFlexi ~= nil) then
      bOk, tFlexi = pcall(function()
        return api.world.GetWorldAPIs().habitatboundary:NewFlexiColourDataForBoundaryType(sFallback, tData.sBoundaryType)
      end)
    end
    if bOk and tFlexi ~= nil then
      tData.tFlexiColours = tFlexi
    end
  end
  return tData
end

local MinBoundaryHeight = function(_api_hb)
  local bMin, nMin = pcall(function() return _api_hb:GetMinHeight() end)
  return (bMin and IsFiniteNum(nMin)) and nMin or 0.5
end

local ClampPostHeight = function(_api_hb, _tPostData)
  local nMinH = MinBoundaryHeight(_api_hb)
  local nBaseY = select(2, Vec3(_tPostData.vPos))
  _tPostData.nWorldHeight = Logic.ClampHeightAbove(nBaseY, _tPostData.nWorldHeight, nMinH)
end

local ClampPanelHeights = function(_api_hb, _tPanelData)
  local nMinH = MinBoundaryHeight(_api_hb)
  local nStartY = select(2, Vec3(_tPanelData.vBasePosStart))
  local nEndY = select(2, Vec3(_tPanelData.vBasePosEnd))
  if _tPanelData.nWorldHeightStart ~= nil then
    _tPanelData.nWorldHeightStart = Logic.ClampHeightAbove(nStartY, _tPanelData.nWorldHeightStart, nMinH)
  end
  if _tPanelData.nWorldHeightEnd ~= nil then
    _tPanelData.nWorldHeightEnd = Logic.ClampHeightAbove(nEndY, _tPanelData.nWorldHeightEnd, nMinH)
  end
end

local EnsurePanelDirs = function(_tPanelData)
  if _tPanelData.vDirStart == nil or _tPanelData.vDirEnd == nil then
    local sx, sy, sz = Vec3(_tPanelData.vBasePosStart)
    local ex, ey, ez = Vec3(_tPanelData.vBasePosEnd)
    if sx ~= nil and ex ~= nil then
      local dx, dy, dz = NormDir(ex - sx, 0, ez - sz)
      if _tPanelData.vDirStart == nil then
        _tPanelData.vDirStart = Vector3:new(dx, dy, dz)
      end
      if _tPanelData.vDirEnd == nil then
        _tPanelData.vDirEnd = Vector3:new(dx, dy, dz)
      end
    end
  end
end

Job_ApplyFencePieces = function(_tData)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local api_hb = tWorldAPIs.habitatboundary
  local nDx = (_tData.ox or 0) / 100
  local r = Shift(RegionFromData(_tData), nDx)
  BuildSync.Breadcrumb("apply open fence " .. RegionText(r) .. ": query own fences for " .. #(_tData.posts or {}) ..
    " posts")
  local tPosts, tPanels, _, _, tProps, tPillars, tRoofs = QueryFencePieces(ExpandY(r, 12))
  CollectConnected(tPosts, tPanels)
  tRoofs = RoofsOfFences(tRoofs, tPosts, tPanels)
  local selection, nOld = BuildBoundarySelection(tPosts, tPanels, tProps, tPillars, tRoofs)
  s.nIgnoreFenceUntil = s.nClock + 1e9
  BuildSync.Breadcrumb("apply open fence " .. RegionText(r) .. ": remove " .. nOld .. ", add " .. #_tData.posts ..
    " posts + " .. #_tData.panels .. " panels")
  local nAddedPosts, nAddedPanels = 0, 0
  local BuildInto = function(h, _bForceLimbo)
    nAddedPosts, nAddedPanels = 0, 0
    PrepareFenceHierarchy(h)
    local cl = h:GetHabitatBoundaryChangeList()
    h:BeginVolumeModificationsBlock()
    if nOld > 0 then
      api_hb:DeleteMultiSelection(selection, {oHabitatBoundaryChangeList = cl, sBoundaryType = "Brick_Red"})
    end
    local tNewPosts = {}
    for i, tPost in ipairs(_tData.posts or {}) do
      local tPostData = Unpack(tPost, nDx, false)
      if tPostData.vPos ~= nil and tPostData.nWorldHeight ~= nil and tPostData.sBoundaryType ~= nil then
        if tPostData.vDir == nil then
          tPostData.vDir = Vector3:new(0, 0, 1)
        end
        ClampPostHeight(api_hb, tPostData)
        local oPost = api_hb:CreateNewControlPost()
        oPost:FillData(tPostData)
        cl:AddControlPost(oPost)
        tNewPosts[i] = oPost
        nAddedPosts = nAddedPosts + 1
      end
    end
    for _, tPanel in ipairs(_tData.panels or {}) do
      local tPanelData = Unpack(tPanel, nDx, true)
      tPanelData.oStartControlPost = tNewPosts[tPanel.s]
      tPanelData.oEndControlPost = tNewPosts[tPanel.e]
      if tPanelData.oStartControlPost ~= nil and tPanelData.oEndControlPost ~= nil and tPanelData.vBasePosStart ~= nil and
          tPanelData.vBasePosEnd ~= nil and tPanelData.sBoundaryType ~= nil then
        ClampPanelHeights(api_hb, tPanelData)
        EnsurePanelDirs(tPanelData)
        local oPanel = api_hb:CreateNewPanel()
        oPanel:FillData(tPanelData)
        cl:AddPanel(oPanel)
        nAddedPanels = nAddedPanels + 1
      end
    end
    HandleLakesInLimbo(h, _bForceLimbo)
    cl:RefreshAdjacentPosts()
    h:EndVolumeModificationsBlock()
    api_hb:AddCashDeltaOperation(cl, false)
  end
  local bAllNull = Logic.IsAllNullFence(_tData)
  local bDone
  if c_bLiveFences and not BuildSync.IsUndoFree() then
    -- The fence tool holds a preview while open: hand the rebuild to the active editor so the friend's
    -- wall shows now. Kill switch: set PZ2COOP_LIVE_FENCES = false if this ever hangs the game again.
    local tNote = {x = Cm((r.x0 + r.x1) / 2), y = Cm((r.y0 + r.y1) / 2), z = Cm((r.z0 + r.z1) / 2)}
    BuildSync.Breadcrumb("apply open fence: hand to the active editor")
    bDone = BuildSync.Yielding_ModeOperation("open fence", tNote, function(clh)
      -- An error here would kill the editor's own coroutine; log it instead.
      local bOk, sError = pcall(BuildInto, clh, false)
      if not bOk then
        Log("open fence build in the editor failed: " .. tostring(sError))
      end
    end)
  else
    local h = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
    BuildInto(h, false)
    BuildSync.Breadcrumb("apply open fence: preview, commit (" .. nAddedPosts .. " posts, " .. nAddedPanels .. " panels)")
    -- BLD-16: pure-Null barriers never modify terrain; forcing SetPerformTerrainModificationsModifyVolumes(true)
    -- only triggers bDisruptsLakePlacement / terrain refusals when Null barriers cross water or rocks.
    bDone = Yielding_CommitRegion(h, nil, not bAllNull)
  end
  if bDone == false then
    Log("remote open fence: retrying with forced LakesInLimbo and relaxed terrain flags")
    local h2 = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
    BuildInto(h2, true)
    bDone = Yielding_CommitRegion(h2, nil, false)
  end
  if bDone == nil then
    BuildSync.RequestRetry()
    s.nIgnoreFenceUntil = -1
    return
  end
  -- Gates of a habitat sent as pieces (Job_SendFence): placed on the rebuilt walls in a second step, like the
  -- player places one; walls and gate in one change list are refused.
  local nGates = 0
  if bDone and type(_tData.gates) == "table" and #_tData.gates > 0 then
    local PlaceGatesInto = function(h, _bForceLimbo)
      nGates = 0
      PrepareFenceHierarchy(h)
      local cl = h:GetHabitatBoundaryChangeList()
      h:BeginVolumeModificationsBlock()
      for _, tGate in ipairs(_tData.gates) do
        local t = Unpack(tGate, nDx, false)
        -- Packet text: only the vanilla gate props (HabitatBoundaryEditMode tTypeMemory) are placed.
        local sName = type(tGate.f) == "table" and type(tGate.f.sPropName) == "string" and string.lower(tGate.f.sPropName) or ""
        t.sPropName = ({habitatgate = "habitatgate", guestgate = "guestgate", aquariumentrance = "aquariumentrance",
          glasstunnelgate = "glasstunnelgate"})[sName]
        if t.vPos ~= nil and t.sPropName ~= nil then
          local vDir = t.vDir or Vector3:new(0, 0, 1)
          local nTop = type(t.nTop) == "number" and t.nTop or t.vPos:GetY() + 2.5
          local sType = "Brick_Red"
          pcall(function()
            local _, tNear = QueryFencePieces({x0 = t.vPos:GetX() - 1, x1 = t.vPos:GetX() + 1,
              y0 = t.vPos:GetY() - 5, y1 = nTop + 5, z0 = t.vPos:GetZ() - 1, z1 = t.vPos:GetZ() + 1})
            for _, oNear in pairs(tNear or {}) do
              sType = oNear:GetAllData().sBoundaryType or sType
              break
            end
          end)
          -- Aquarium gates sit in the glass face: a ray from above puts them on the rim, refused with bGateAboveWater
          -- (live 2026-12-05). Aim at the face from outside along the gate's direction, as the tool's cursor does.
          local vRayStart, vRayDir, vFace = t.vPos + Vector3:new(0, 20, 0), Vector3:new(0, -1, 0), vDir
          if HabitatTypeFor(sType) == "Aquarium" then
            vRayStart = Vector3:new(t.vPos:GetX() - vDir:GetX() * 8, t.vPos:GetY() + 1.5, t.vPos:GetZ() - vDir:GetZ() * 8)
            vRayDir, vFace = vDir, Vector3:new(-vDir:GetX(), -vDir:GetY(), -vDir:GetZ())
          end
          local bOk, sError = pcall(function()
            api_hb:PlaceAttachableProp(t.sPropName, {oHabitatBoundaryChangeList = cl, vPlacePoint = t.vPos,
              vFacingDirection = vFace, vRayStart = vRayStart, vRayDir = vRayDir,
              nSmoothness = 0, nPanelMode = 0, nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0,
              nWindowCutDistFromTop = 0, nBoundaryExtraFlags = 0, nTopRelativeHeight = nTop - t.vPos:GetY(),
              nTopWorldHeight = nTop, bTopHeightWorldRelative = false, bBottomHeightWorldRelative = false,
              bUseHeightDeadZones = false, nDeadZoneRange = 0.25, bAlignMultiSelectHeights = false,
              sBoundaryType = sType, sHabitatType = HabitatTypeFor(sType)})
          end)
          if bOk then
            nGates = nGates + 1
          else
            Log("remote habitat gate not placed: " .. tostring(sError))
          end
        end
      end
      HandleLakesInLimbo(h, _bForceLimbo)
      cl:RefreshAdjacentPosts()
      h:EndVolumeModificationsBlock()
      api_hb:AddCashDeltaOperation(cl, false)
    end
    local bGates
    if c_bLiveFences and not BuildSync.IsUndoFree() then
      local tNote = {x = Cm((r.x0 + r.x1) / 2), y = Cm((r.y0 + r.y1) / 2), z = Cm((r.z0 + r.z1) / 2)}
      bGates = BuildSync.Yielding_ModeOperation("habitat gate", tNote, function(clh)
        local bOk, sError = pcall(PlaceGatesInto, clh, false)
        if not bOk then
          Log("habitat gate in the editor failed: " .. tostring(sError))
        end
      end)
    else
      local h = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
      PlaceGatesInto(h, false)
      bGates = Yielding_CommitRegion(h, nil, true)
    end
    if bGates == false then
      Log("remote habitat gates: retrying with forced LakesInLimbo and relaxed terrain flags")
      local h2 = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
      PlaceGatesInto(h2, true)
      bGates = Yielding_CommitRegion(h2, nil, false)
    end
    if bGates ~= true then
      Log("remote habitat gates " .. (bGates == nil and "not placed (undo system busy)" or "refused"))
      nGates = 0
      if bGates == nil then
        BuildSync.RequestRetry()
      else
        BuildSync.Fail("habitat gate")
      end
    end
  end
  s.nIgnoreFenceUntil = -1
  IgnoreArea(r)
  if nGates > 0 then
    Log("remote habitat: " .. nGates .. " gates placed on the rebuilt walls")
  end
  if bDone then
    BuildSync.Count("applied open fence")
  else
    BuildSync.Fail("fence")
  end
  Log("remote open fence " .. RegionText(r) .. (bDone and " rebuilt" or " rejected") .. " (removed " .. nOld ..
    ", added " .. nAddedPosts .. " posts, " .. nAddedPanels .. " panels)")
  return bDone
end

-- Autotest: send the path chunks in an area for real (the local-edit route), and measure the lowest path
-- piece bottom in an area (cm), the same way on both copies.
RegionSync.TestSendPath = function(_r)
  BuildSync.QueueJob(function() Job_SendPath(_r) end, true)
end
-- Second value: how many path pieces the area holds (a re-applied copy must not lose any).
RegionSync.TestPathBottom = function(_r)
  local tBox = nil
  local tHits = QueryHits(_r, s.tFlags.path)
  for _, tPair in ipairs(tHits) do
    tBox = BoxUnion(tBox, ShapeBox(tPair.nRaw))
  end
  return tBox and Cm(tBox.y0) or nil, #tHits
end
-- Autotest: path volume chunks lying inside an area (the unit the sender logs as "N chunks"), nil on error.
RegionSync.TestPathChunks = function(_r)
  local nLogs = s.nLogs
  s.nLogs = c_nLogLimit -- shortcut: mutes QueryPathChunks' log while probing; add a quiet flag if it gets callers
  local bOk, _, tChunks = pcall(QueryPathChunks, _r, _r)
  s.nLogs = nLogs
  return bOk and type(tChunks) == "table" and #tChunks or nil
end

-- Autotest (--warm / --case) and guest resync (ANI-02): forget changes and echo areas left behind.
RegionSync.ResetTransient = function()
  s.tAcc = {}
  s.tIgnore = {}
  s.tDoubt = {}
  s.tPathHistory = {}
  s.tFenceHistory = {}
  s.bSettled = false
  s.tAllFlags = {}
  s.tSeenFlags = {}
  s.nIgnoreFenceUntil = -1
  s.nLastPathDy = nil
  s.tPremadePathWatch = nil
  s.tPremadePathBox = nil
  s.tPremadeFenceBox = nil
  s.nPremadePathLast = -1
end

-- Park reload / resync baseline: drop queued region changes, ground samples, and restart the startup ignore window.
RegionSync.ResetSnapshot = function()
  RegionSync.ResetTransient()
  s.tGroundMem = {}
  s.nStartedAt = s.nClock
end

-- Autotest: last measured path bottom offset (cm) of a remote path apply, then cleared.
RegionSync.TakeLastPathDy = function()
  local n = s.nLastPathDy
  s.nLastPathDy = nil
  return n
end

-- ---- repairs: the host's state of an area, for everyone (ConflictSync) ------------------------------------------
local c_nGroundTileM = 40
local c_nGroundRepairMarginM = 2 -- brushes fall off past their size
local c_nGroundMaxTiles = 36

-- Ground no path covers, as height grids; what lies under a path travels with the path.
local Job_SendGround = function(_r)
  for x = _r.x0, _r.x1, c_nGroundTileM do
    for z = _r.z0, _r.z1, c_nGroundTileM do
      -- Whole metres: the receiver's grid must name the same points.
      local rTile = {x0 = math.floor(x), z0 = math.floor(z), x1 = math.floor(math.min(x + c_nGroundTileM - 1, _r.x1)),
        z1 = math.floor(math.min(z + c_nGroundTileM - 1, _r.z1)), y0 = _r.y0, y1 = _r.y1}
      local g = SampleGround(rTile)
      local c = {}
      for k = 1, g.nx * g.nz do
        if type(g.tH[k]) == "number" then
          table.insert(c, k)
          table.insert(c, Cm(g.tH[k]))
        end
      end
      if #c > 0 then
        local fnArr = api.json.GetArrayMetatable
        local tData = RegionFields({k = "ground"}, rTile)
        tData.tg = {x0 = Cm(g.x0), z0 = Cm(g.z0), nx = g.nx, nz = g.nz, c = setmetatable(c, fnArr and fnArr() or nil)}
        Bridge.SendPacket(c_nRegionPacket, nil, tData)
      end
      coroutine.yield()
    end
  end
end

local Job_ApplyGround = function(_tData)
  local g = Logic.GroundTarget(_tData.tg, 0, c_nGroundStepM)
  if g == nil then
    Log("malformed ground repair dropped")
    return
  end
  local r = RegionFromData(_tData)
  if not BuildSync.IsUndoFree() then
    BuildSync.RequestRetry()
    return
  end
  Yielding_RestoreGround(r, g, function(_x, _z) return Logic.GroundTargetY(g, _x, _z) end)
  BuildSync.Count("applied ground repair")
end

-- ---- what stands here (DriftSync) --------------------------------------------------------------------------------
RegionSync.GroundY = TerrainY

RegionSync.HasPath = function(_r)
  return #QueryHits(_r, s.tFlags.path) > 0
end

-- Fence posts with their position (cm).
RegionSync.ListPosts = function(_r)
  local tOut = {}
  if type(s.tFlags.fence) ~= "number" or api.world.GetWorldAPIs().habitatboundary == nil then
    return tOut
  end
  local bOk, tPosts = pcall(QueryFencePieces, _r)
  for _, o in pairs(bOk and tPosts or {}) do
    pcall(function()
      local x, y, z = Vec3(o:GetAllData().vPos)
      table.insert(tOut, {sName = "", x = Cm(x), y = Cm(y), z = Cm(z)})
    end)
  end
  return tOut
end

-- _fnReport(what): this part cannot be repaired by sending an area.
RegionSync.SendRepair = function(_r, _bPath, _bFence, _fnReport)
  Log("repair of " .. RegionText(_r) .. (_bPath and " path" or "") .. (_bFence and " fence" or "") .. " ground")
  BuildSync.Count("sent repair")
  local r = Expand(_r, c_nMarginM)
  if _bPath then
    BuildSync.QueueJob(function() Job_SendPath(r, true, nil, nil, true) end, true)
  end
  if _bFence then
    BuildSync.QueueJob(function()
      local _, _, tHabitats = QueryFencePieces(r)
      if next(tHabitats) ~= nil then
        _fnReport("habitat") -- replacing a whole habitat for a conflict: not proven safe for its animals
        return
      end
      Job_SendFence(r, nil, nil, true)
    end)
  end
  local rGround = Expand(_r, c_nGroundRepairMarginM)
  local nTiles = math.ceil((rGround.x1 - rGround.x0 + 1) / c_nGroundTileM) * math.ceil((rGround.z1 - rGround.z0 + 1) / c_nGroundTileM)
  if nTiles > c_nGroundMaxTiles then
    _fnReport("terrain")
  else
    BuildSync.QueueJob(function() Job_SendGround(rGround) end, true)
  end
end

RegionSync.OnPacket = function(_tMsg)
  if _tMsg.nType ~= c_nRegionPacket or type(_tMsg.tData) ~= "table" then
    return false
  end
  local tData = _tMsg.tData
  if type(tData.x0) ~= "number" or type(tData.x1) ~= "number" then
    Log("region packet without a region dropped")
    return true
  end
  local sFile = _tMsg.sFile
  local tArea = nil -- footprint (cm) for the queue's order check
  if type(tData.z0) == "number" and type(tData.z1) == "number" then
    local nDx = tData.ox or 0
    tArea = {x0 = tData.x0 + nDx, x1 = tData.x1 + nDx, z0 = tData.z0, z1 = tData.z1}
  end
  local fnMine = BuildSync.ClaimFile(sFile)
  if BuildSync.NoteRemoteEdit ~= nil and tArea ~= nil then
    BuildSync.NoteRemoteEdit(tArea, tData.cx, tData.cy, tData.cz, nil, _tMsg.nSender ~= nil)
  end
  if tData.k == "ground" then
    if tArea ~= nil and type(tData.y0) == "number" and type(tData.y1) == "number" then
      BuildSync.QueueRemote(function() Job_ApplyGround(tData) end, false, false, tArea)
    end
  elseif tData.k == "path" then
    BuildSync.QueueRemote(function()
      if fnMine() then
        Job_ApplyPath(sFile, tData)
      end
    end, sFile ~= nil, true, tArea)
  elseif tData.k == "fence" and not c_bApplyFences then
    Log("received fence change (" .. tostring(tData.mode or "habitat") .. ", " .. tostring(tData.n) ..
      " items) not applied: fence apply is switched off")
  elseif tData.k == "fence" and tData.mode == "pieces" then
    tData.posts = tData.posts or {}
    tData.panels = tData.panels or {}
    BuildSync.QueueRemote(function()
      RememberRemoteFence(tData, Job_ApplyFencePieces(tData) == true)
    end, false, c_bLiveFences, tArea)
  elseif tData.k == "fence" then
    BuildSync.QueueRemote(function()
      if fnMine() then
        RememberRemoteFence(tData, false, Job_ApplyFence(sFile, tData) == true)
      end
    end, sFile ~= nil, false, tArea)
  else
    Log("unknown region kind " .. tostring(tData.k))
  end
  return true
end

-- ---- detection -------------------------------------------------------------------------------------------
-- A premade blueprint travels whole (BuildSync k = "bp"): its fences and paths are never sent as regions,
-- which mirrored an aviary's walls + net without decoration and could remove the host's net on apply.
-- _tBox (m): only what touches that blueprint.
local IsPremadeQuiet = function(_tBox)
  if not BuildSync.IsPremadeQuiet() then
    s.bPremadeLogged = false
    return false
  end
  if _tBox == nil or not BuildSync.InPremade(Cm(_tBox.x0), Cm(_tBox.z0), Cm(_tBox.x1), Cm(_tBox.z1)) then
    return false
  end
  if not s.bPremadeLogged then
    s.bPremadeLogged = true
    Log("changes belong to a premade blueprint sent whole, not sent as regions")
  end
  return true
end

-- The late walls and paths of a friend's premade, while the player's own premade holds the window.
local IsOtherPremade = function(_tBox)
  return BuildSync.InOtherPremade(Cm(_tBox.x0), Cm(_tBox.z0), Cm(_tBox.x1), Cm(_tBox.z1))
end

-- The area of an own premade's walls for its undo step. One change message can span both this premade and something far
-- away (the friend's premade of the same moment), so the area ends at this premade's own box.
local PremadeFenceArea = function(_a)
  local p = s.tPremadeOwnBox -- cm; grows with the premade's real walls (BuildSync GrowPremade)
  if p == nil then
    return Expand(_a, c_nMarginM)
  end
  return Expand({x0 = math.max(_a.x0, p.x0 / 100), z0 = math.max(_a.z0, p.z0 / 100), x1 = math.min(_a.x1, p.x1 / 100),
    z1 = math.min(_a.z1, p.z1 / 100), y0 = _a.y0, y1 = _a.y1}, c_nMarginM)
end

-- A change during a remote apply, unless it is too far from it to be its effect: then it is the player's own.
local IsRemoteChange = function(_tBox)
  return Bridge.IsApplying() and (_tBox == nil or
    BuildSync.InRemoteArea(Cm(_tBox.x0), Cm(_tBox.z0), Cm(_tBox.x1), Cm(_tBox.z1)))
end

-- A change beside a remote edit applied moments ago is usually its after-effect (a facility's footprint, re-joined path
-- chunks). It is the player's own when their path / fence tool commits right then: held until that is known.
local c_nDoubtWindow = 3.0
local c_nDoubtMarginM = 5
local TakeDoubt = function()
  for _, t in ipairs(s.tDoubt) do
    local bTool = IsOwnTool(t.sKind)
    local tAcc = s.tAcc[t.sKind]
    if bTool and s.nClock - t.nTime <= c_nDoubtWindow and (tAcc == nil or Overlaps(Expand(tAcc, c_nDoubtMarginM), t.r)) then
      s.tAcc[t.sKind] = BoxUnion(tAcc, t.r)
      s.tAccBase[t.sKind] = s.tAccBase[t.sKind] or t.b
      s.nLastChange = s.nClock
    end
  end
  s.tDoubt = {}
end

local OnSpatialChanged = function(_tMessages)
  if type(_tMessages) ~= "table" or not s.bSending or
      s.nClock < s.nStartedAt + c_nStartupIgnore then
    return
  end
  -- PERF-01: SpatialDatabase fires ~1,400 callbacks/sec from moving entities. Filter on the cached path|fence
  -- bitmask in O(1) BEFORE reading vAABBMin/vAABBMax vectors, allocating boxes, or checking ignore lists.
  local nWatchMask = s.nWatchMask
  local nPathBit, nFenceBit = s.tFlags.path, s.tFlags.fence
  for _, tMessage in pairs(_tMessages) do
    if type(tMessage) == "table" and tMessage.sType == "SpatialDatabase" then
      local nFlags = tMessage.nFlags
      if type(nFlags) == "number" and nWatchMask ~= 0 and (nFlags & nWatchMask) ~= 0 then
        local tBox = Grow(nil, tMessage.vAABBMin, tMessage.vAABBMax)
        if tBox ~= nil then
          if IsPremadeQuiet(tBox) then
            -- Premade travels whole via BuildSync k = "bp", so never emit a duplicate path region packet;
            -- for a LOCAL premade, record its embedded path box so Ctrl+Z/Ctrl+Y can undo/redo those paths (BLD-12).
            if not BuildSync.IsPremadeRemote() and nPathBit ~= nil and HasFlag(nFlags, nPathBit) then
              s.tPremadePathBox = BoxUnion(s.tPremadePathBox, tBox)
              s.nPremadePathLast = s.nClock
            end
            if not BuildSync.IsPremadeRemote() and nFenceBit ~= nil and HasFlag(nFlags, nFenceBit) then
              s.tPremadeFenceBox = BoxUnion(s.tPremadeFenceBox, tBox)
              s.nPremadeFenceLast = s.nClock
            end
          elseif not IsRemoteChange(tBox) and not IsOtherPremade(tBox) then
            if IsIgnored(tBox) or BuildSync.IsNearRecentRemote(tMessage.vAABBMin, tMessage.vAABBMax) then
              if nPathBit ~= nil and HasFlag(nFlags, nPathBit) and not IsIgnored(tBox, true) then
                table.insert(s.tDoubt, {sKind = "path", r = tBox, nTime = s.nClock, b = Bridge.GetBase()})
              end
              if nFenceBit ~= nil and HasFlag(nFlags, nFenceBit) and not IsIgnored(tBox, true) and
                  s.nClock >= s.nIgnoreFenceUntil then
                table.insert(s.tDoubt, {sKind = "fence", r = tBox, nTime = s.nClock, b = Bridge.GetBase()})
              end
            else
              s.tAllFlags[nFlags] = (s.tAllFlags[nFlags] or 0) + 1
              for sKind, nBit in pairs(s.tFlags) do
                if HasFlag(nFlags, nBit) and not (sKind == "fence" and s.nClock < s.nIgnoreFenceUntil) then
                  local tBefore = s.tAcc[sKind]
                  s.tAccBase[sKind] = s.tAccBase[sKind] or Bridge.GetBase()
                  s.tAcc[sKind] = BoxUnion(tBefore, tBox)
                  if s.tAcc[sKind] ~= nil then
                    s.nLastChange = s.nClock
                    if tBefore == nil then
                      s.tSeenFlags[nFlags] = (s.tSeenFlags[nFlags] or 0) + 1
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end
end

-- Habitats a remote apply formed (the partner's walls, blueprints, aquariums) are known, never sent: unknown, the
-- next empty gate message sent all of them with the player's edit as one pieces send (36 posts over 166 m, the
-- friend's aquarium lost; cold mirror_place 2026-12-06). Learned during every remote apply and c_nLearnAfterApply
-- after it, from RegionSync.Update. ponytail: the player's own new habitat in that window is not caught by the
-- empty-message fallback (explicit habitat messages still are); track habitat creation order if that shows up.
local c_nLearnAfterApply = 1.5
local LearnHabitats = function()
  pcall(function()
    for _, nHabEntity in pairs(api.world.GetWorldAPIs().facilities:GetAllHabitatsEntityIDs() or {}) do
      s.tKnownHabitats[nHabEntity] = true
    end
  end)
end

-- The premade blueprint's habitat exists now: its real walls widen the premade's footprint, and walls already taken for
-- the player's own edit go back to the premade (BLD-21, report #13).
local ClaimPremadeWalls = function(_tBox)
  if not BuildSync.GrowPremade(Cm(_tBox.x0), Cm(_tBox.z0), Cm(_tBox.x1), Cm(_tBox.z1)) then
    return
  end
  local a, r = s.tAcc.fence, Expand(_tBox, 5) -- 5 m: GrowPremade's own margin
  if a ~= nil and a.x0 >= r.x0 and a.x1 <= r.x1 and a.z0 >= r.z0 and a.z1 <= r.z1 then
    s.tAcc.fence, s.tAccBase.fence = nil, nil
    if not BuildSync.IsPremadeRemote() then
      s.tPremadeFenceBox = BoxUnion(s.tPremadeFenceBox, a)
      s.nPremadeFenceLast = s.nClock
    end
  end
end

local OnHabitatEvent = function(_tMessages)
  if type(_tMessages) ~= "table" or not s.bSending or s.nClock < s.nIgnoreFenceUntil or
      s.nClock < s.nStartedAt + c_nStartupIgnore then
    return
  end
  local tWorldAPIs = api.world.GetWorldAPIs()
  local bFoundExplicit = false
  local QueueHab = function(_nHabEntity)
    if type(_nHabEntity) ~= "number" or tWorldAPIs.habitat == nil then
      return
    end
    local bOk, nHabID = pcall(tWorldAPIs.habitat.GetHabitatIDFromEntityID, tWorldAPIs.habitat, _nHabEntity)
    if bOk and nHabID ~= nil then
      local tBox = HabitatBoundaryBox(nHabID)
      if tBox ~= nil then
        ClaimPremadeWalls(tBox)
      end
      if tBox ~= nil and not IsPremadeQuiet(tBox) and not IsRemoteChange(tBox) and not IsOtherPremade(tBox) and
          not IsIgnored(tBox) then
        s.tAcc.fence = BoxUnion(s.tAcc.fence, tBox)
        s.tAccBase.fence = s.tAccBase.fence or Bridge.GetBase()
        s.nLastChange = s.nClock
        bFoundExplicit = true
      end
    end
  end
  for _, tMessage in pairs(_tMessages) do
    local nHabEntity = type(tMessage) == "table" and tMessage.nHabitatEntityID or nil
    if type(nHabEntity) == "number" then
      s.tKnownHabitats[nHabEntity] = true
      QueueHab(nHabEntity)
    end
  end
  -- MsgType_HabitatGateCreatedMessage arrives with an empty payload in retail: catch newly formed habitats.
  if not bFoundExplicit and tWorldAPIs.facilities ~= nil then
    pcall(function()
      for _, nHabEntity in pairs(tWorldAPIs.facilities:GetAllHabitatsEntityIDs() or {}) do
        if not s.tKnownHabitats[nHabEntity] then
          s.tKnownHabitats[nHabEntity] = true
          QueueHab(nHabEntity)
        end
      end
    end)
  end
end

-- Captures the walls and paths of the own premade without waiting for them to be quiet. True when there were any.
local JournalPremadeNow = function()
  local bAny = false
  if s.tPremadePathBox ~= nil then
    local rPath, tWatch = s.tPremadePathBox, s.tPremadePathWatch
    s.tPremadePathBox = nil
    s.tPremadePathWatch = nil
    s.nPremadePathLast = -1
    BuildSync.QueueJob(function() Job_JournalPremadePath(rPath, tWatch) end, true)
    bAny = true
  end
  if s.tPremadeFenceBox ~= nil then
    local rFence = PremadeFenceArea(s.tPremadeFenceBox)
    s.tPremadeFenceBox = nil
    BuildSync.QueueJob(function() Job_SendFence(rFence, nil, nil, false, true) end, true)
    bAny = true
  end
  return bAny
end

local OnPremadeEvent = function(_sPhase, _tBoxCm)
  if _sPhase == "before" and _tBoxCm ~= nil then
    JournalPremadeNow() -- an earlier premade placed moments ago keeps its own walls and paths
    s.tPremadeOwnBox = _tBoxCm
    local r = {
      x0 = _tBoxCm.x0 / 100 - c_nMarginM, x1 = _tBoxCm.x1 / 100 + c_nMarginM,
      z0 = _tBoxCm.z0 / 100 - c_nMarginM, z1 = _tBoxCm.z1 / 100 + c_nMarginM,
      y0 = -50, y1 = 500,
    }
    local bHas = RegionSync.HasPath(r)
    local tPrev = bHas and FindPrevHistory(s.tPathHistory, r) or nil
    s.tPremadePathWatch = {r = r, bHasPathBefore = bHas, tPrev = tPrev}
    s.tPremadePathBox = nil
    s.tPremadeFenceBox = nil
    s.nPremadePathLast = -1
  end
end

local FlushPendingForUndo = function()
  local bFlushed = JournalPremadeNow()
  if s.tAcc.path ~= nil then
    local r = Expand(s.tAcc.path, c_nMarginM)
    local b = s.tAccBase.path
    s.tAcc.path = nil
    s.tAccBase.path = nil
    BuildSync.QueueJob(function() Job_SendPath(r, false, nil, b) end, true)
    bFlushed = true
  end
  return bFlushed
end

RegionSync.Install = function()
  if s.bInstalled then
    return
  end
  local spatial = api.world.GetWorldAPIs().spatial
  s.tFlags = {path = spatial.Flag_Path, fence = spatial.Flag_HabitatBoundary}
  s.nWatchMask = (type(s.tFlags.path) == "number" and s.tFlags.path or 0) |
    (type(s.tFlags.fence) == "number" and s.tFlags.fence or 0)
  s.tAcc = {}
  s.tIgnore = {}
  s.tDoubt = {}
  s.tPathHistory = {}
  s.tFenceHistory = {}
  s.tPremadePathWatch = nil
  s.tPremadePathBox = nil
  s.tPremadeFenceBox = nil
  s.nPremadePathLast = -1
  s.bSettled = false
  s.nStartedAt = s.nClock
  s.fnReceiver = function(_tMessages)
    local bOk, sError = pcall(OnSpatialChanged, _tMessages)
    if not bOk then
      Log("detector error: " .. tostring(sError))
    end
  end
  api.messaging.RegisterReceiver(api.messaging.MsgType_SpatialVolumeChangedMessage, s.fnReceiver)
  if api.messaging.MsgType_HabitatBoundaryUpdatedMessage ~= nil then
    s.fnHabReceiver = function(_tMessages) pcall(OnHabitatEvent, _tMessages) end
    api.messaging.RegisterReceiver(api.messaging.MsgType_HabitatBoundaryUpdatedMessage, s.fnHabReceiver)
  end
  if api.messaging.MsgType_HabitatGateCreatedMessage ~= nil then
    s.fnGateReceiver = function(_tMessages) pcall(OnHabitatEvent, _tMessages) end
    api.messaging.RegisterReceiver(api.messaging.MsgType_HabitatGateCreatedMessage, s.fnGateReceiver)
  end
  BuildSync.SetSettleListener(function(_bLocal)
    s.bSettled = true
    if _bLocal and #s.tDoubt > 0 then
      TakeDoubt()
    end
    -- Detection fallback: a path/fence tool committed but no change carried the expected bit. The flag
    -- values that did arrive are logged so the right bits can be read off the next diag.log.
    local sTool = string.lower(BuildSync.GetTool())
    local bShapeTool = string.find(sTool, "volume", 1, true) or string.find(sTool, "boundary", 1, true) or
      string.find(sTool, "path", 1, true) or string.find(sTool, "demolish", 1, true)
    if bShapeTool and next(s.tAcc) == nil and next(s.tAllFlags) ~= nil and s.nMissLogs < 20 then
      s.nMissLogs = s.nMissLogs + 1
      local tSeen = {}
      for nFlags, n in pairs(s.tAllFlags) do
        table.insert(tSeen, tostring(nFlags) .. "x" .. n)
      end
      Log("tool " .. BuildSync.GetTool() .. " committed, no path/fence bit seen; change flags: " .. table.concat(tSeen, " "))
    end
    s.tAllFlags = {}
  end)
  BuildSync.SetPremadeListener(OnPremadeEvent)
  BuildSync.SetUndoFlushListener(FlushPendingForUndo)
  -- Remote build/region jobs wait while an own path/fence change is still being captured (Client AV +0x1B1A5C3).
  BuildSync.SetLocalPendingCheck(function() return not RegionSync.IsIdle() end)
  s.bInstalled = true
  Log("installed, spatial flags Path=" .. tostring(s.tFlags.path) .. " HabitatBoundary=" .. tostring(s.tFlags.fence))
end

RegionSync.Uninstall = function()
  if s.fnReceiver ~= nil then
    api.messaging.UnregisterReceiver(api.messaging.MsgType_SpatialVolumeChangedMessage, s.fnReceiver)
    s.fnReceiver = nil
  end
  if s.fnHabReceiver ~= nil then
    api.messaging.UnregisterReceiver(api.messaging.MsgType_HabitatBoundaryUpdatedMessage, s.fnHabReceiver)
    s.fnHabReceiver = nil
  end
  if s.fnGateReceiver ~= nil then
    api.messaging.UnregisterReceiver(api.messaging.MsgType_HabitatGateCreatedMessage, s.fnGateReceiver)
    s.fnGateReceiver = nil
  end
  BuildSync.SetSettleListener(nil)
  BuildSync.SetPremadeListener(nil)
  BuildSync.SetUndoFlushListener(nil)
  BuildSync.SetLocalPendingCheck(nil)
  s.bInstalled = false
end

RegionSync.IsIdle = function()
  return next(s.tAcc) == nil and s.tPremadePathBox == nil
end

RegionSync.Update = function(_nDeltaTime, _bSending)
  s.nClock = s.nClock + _nDeltaTime
  s.bSending = _bSending
  -- The startup window too: habitats the zoo loaded with are known, never "new". Unknown, a premade's empty gate
  -- message sent them all as one 374-post pieces packet and froze the host (reports #10/#11).
  if Bridge.IsApplying() or s.nClock < s.nIgnoreFenceUntil or s.nClock < s.nStartedAt + c_nStartupIgnore then
    s.nLearnUntil = s.nClock + c_nLearnAfterApply
  end
  if s.nClock < (s.nLearnUntil or -1) then
    LearnHabitats()
  end
  while s.tDoubt[1] ~= nil and s.nClock - s.tDoubt[1].nTime > c_nDoubtWindow do
    table.remove(s.tDoubt, 1)
  end
  if Bridge.IsGuestResyncPending ~= nil and Bridge.IsGuestResyncPending() then
    if next(s.tAcc) ~= nil then
      s.tAcc = {}
      s.bSettled = false
    end
    s.tPremadePathBox = nil
    s.tPremadeFenceBox = nil
    s.tPremadePathWatch = nil
    return
  end
  if s.tPremadePathBox ~= nil and s.nClock - s.nPremadePathLast >= c_nQuiet then
    local rPath, tWatch = s.tPremadePathBox, s.tPremadePathWatch
    s.tPremadePathBox = nil
    s.tPremadePathWatch = nil
    s.nPremadePathLast = -1
    BuildSync.QueueJob(function() Job_JournalPremadePath(rPath, tWatch) end, true)
  end
  if s.tPremadeFenceBox ~= nil and s.nClock - s.nPremadeFenceLast >= c_nQuiet and not BuildSync.IsPremadeQuiet() then
    local rFence = PremadeFenceArea(s.tPremadeFenceBox)
    s.tPremadeFenceBox = nil
    BuildSync.QueueJob(function() Job_SendFence(rFence, nil, nil, false, true) end, true)
  end
  if next(s.tAcc) == nil then
    s.bSettled = false
    return
  end
  local nQuietFor = s.nClock - s.nLastChange
  local bReady = (s.bSettled and nQuietFor >= c_nQuiet) or (nQuietFor >= c_nQuietUnsettled and BuildSync.IsUndoFree())
  if not bReady then
    return
  end
  local tSeen = {}
  for nFlags, n in pairs(s.tSeenFlags) do
    table.insert(tSeen, tostring(nFlags) .. "x" .. n)
  end
  s.tSeenFlags = {}
  for sKind, tRegion in pairs(s.tAcc) do
    local r = Expand(tRegion, c_nMarginM)
    local b = s.tAccBase[sKind]
    s.tAccBase[sKind] = nil
    Log(sKind .. " change detected in " .. RegionText(r) .. " (settled=" .. tostring(s.bSettled) .. ", flags " ..
      table.concat(tSeen, " ") .. ")")
    if sKind == "path" then
      BuildSync.QueueJob(function() Job_SendPath(r, false, nil, b) end, true)
    else
      BuildSync.QueueJob(function() Job_SendFence(r, nil, b) end, true)
    end
  end
  s.tAcc = {}
  s.bSettled = false
end
