-- Terrain stroke & stamp sync (packet 0x23 ACTION_TERRAIN_STROKE, docs/ARCHITECTURE.md §3.D).
--   detect:  1) wraps Editors.Terrain.TerrainEditMode (TransitionIn/TransitionOut/Advance) to install a
--               metatable proxy on self.GameTerrainAPI capturing all sculpt/noise/paint/modifier dabs while
--               self.bMouseHeld == true, coalesced and batched every 0.35 s or 48 dabs.
--            2) wraps Editors.Terrain.TerrainShapeStampMode & TerrainHeightStampMode (TransitionIn/Out/
--               FeaturePlaced) so large shape stamps (cube/sphere/cylinder/pyramid/wedge) and height stamps
--               (mountains/valleys/canyons) sync cleanly across peers.
--   safety:  prevents concurrent terrain-preview crashes (PlanetZoo2.exe+0x6e75372) in BOTH directions:
--            - Remote terrain jobs wait in a dedicated queue while the local player is actively sculpting or
--              holding a stamp preview (never calling Breadcrumb/yield between IsUndoFree and PreviewChangeList).
--            - Local TerrainEditMode.Advance pauses preview creation for the 1-2 frames while Bridge.IsApplying()
--              is committing a remote terrain edit.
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
local rawget = global.rawget
local rawset = global.rawset
local setmetatable = global.setmetatable
local coroutine = global.coroutine
local require = global.require
local bHasV2, Vector2 = pcall(require, "Vector2")
if not bHasV2 then
  Vector2 = nil
end
local Vector3 = require("Vector3")
local Quaternion = require("Quaternion")
local TransformQ = require("TransformQ")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")

local TerrainSync = module(...)

local c_nTerrainPacket = 0x23
local c_nFlushInterval = 0.35
local c_nMaxDabsPerPacket = 48
local c_nMaxPacketDabs = 64
local c_nMaxReceiveDabs = 128
local c_nMaxGroundCells = 20000 -- heights in one ground packet (a 128 m habitat has about 4200)
local c_nMaxRestoreDabs = 1024 -- small flatten dabs (Ctrl+Z / Ctrl+Y of ground): cheap, thousands at once
local c_nMaxRemoteQueueDabs = 8192 -- three players sculpting while this one holds a preview for minutes
local c_nMinCommitInterval = 0.45 -- cap remote CommitChangeListSync voxel rebuilds to ~2.2/s
local c_nRemoteCoalesceWindow = 0.10 -- brief window so burst packets merge into one commit
local c_nCoalesceSizeEpsCm = 10
local c_nCoalesceMinPosEpsCm = 15
local c_nCoalesceMaxPosEpsCm = 100
local c_nCoalescePosFrac = 0.08
local c_nCoalesceMaxInt = 1000
local c_nMaxBrushSizeM = 200.0
local c_nMinBrushSizeM = 0.1
local c_nMaxIntensity = 5.0
local c_nLogLimit = 300
local c_nUndoStepM = 2.0
local c_nUndoMaxCells = 400 -- cap pre-stroke ground samples so huge brushes stay fast
local c_nUndoSamplePerDab = 64 -- bound synchronous raycasts per dab to avoid sender frame hitches

local c_tHeightlessOps = {
  paint = true,
  paintgrad = true,
  autopaint = true,
  smoothpaint = true,
  modifier = true,
  modgrad = true,
}

local c_tAllowedOps = {
  pushpull = true,
  noisy = true,
  flatten = true,
  chisel = true,
  smooth = true,
  smoothbrush = true,
  roughen = true,
  terrace = true,
  gradient = true,
  pinch = true,
  attract = true,
  curl = true,
  sharpen = true,
  paint = true,
  paintgrad = true,
  autopaint = true,
  smoothpaint = true,
  modifier = true,
  modgrad = true,
}

local c_tAllowedShapes = {
  cube = true,
  sphere = true,
  cylinder = true,
  pyramid = true,
  wedge = true,
}

local s = {
  bInstalled = false,
  bSending = false,
  nClock = 0,
  nFlushTimer = 0,
  nNextCommitAt = 0,
  nQueueFirstAt = nil,
  nLogs = 0,
  tPendingDabs = {},
  tRemoteQueue = {}, -- remote terrain edits waiting for the terrain tool, in arrival order: {dab, ox} or {stamp}, nSender
  bRemoteJobQueued = false,
  tActiveMode = nil, -- active TerrainEditMode instance
  nStampSeq = 0, -- ids of own stamps, so a friend's game can find the one to undo
  tActiveStampMode = nil, -- active TerrainShapeStampMode or TerrainHeightStampMode instance
  tStrokePre = nil, -- cell key "ix,iz" -> {ix, iz, h} sampled right before the stroke mutates voxel terrain
  nStrokeCells = 0,
  tStrokeArea = nil, -- {x0, x1, z0, z1} cm
  tLastSampleBounds = nil,
  nPendingMerged = 0, -- remote dabs coalesced since last committed batch
  nStatsCommits = 0,
  nStatsDabsApplied = 0,
  nStatsDabsCoalesced = 0,
  nStatsSenderCoalesced = 0,
  nStatsPacketsSent = 0,
  nStatsPreSamples = 0,
  tPremadeGround = nil, -- BLD-19: {ix0, ix1, iz0, iz1, tPre, nAt} ground sampled before a local premade commits
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("terrain sync: " .. _s)
  end
end

local IsFinite = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

local IsSafeIdent = function(_v)
  return type(_v) == "string" and #_v > 0 and #_v <= 64 and string.match(_v, "^[%w_%-]+$") ~= nil
end

local Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

local Milli = function(_n)
  return math.floor(_n * 1000 + 0.5)
end

local Vec3Coords = function(_v)
  if _v == nil then
    return nil
  end
  local bOk, x, y, z = pcall(function()
    if _v.GetX ~= nil then
      return _v:GetX(), _v:GetY(), _v:GetZ()
    end
    return _v:X(), _v:Y(), _v:Z()
  end)
  if bOk and IsFinite(x) and IsFinite(y) and IsFinite(z) then
    return x, y, z
  end
  return nil
end

local TransformCoords = function(_tr)
  if _tr == nil then
    return nil
  end
  local bOk, x, y, z, yaw, pitch, roll = pcall(function()
    local vPos = _tr.GetPos and _tr:GetPos() or _tr:Pos()
    local px, py, pz = Vec3Coords(vPos)
    if px == nil then
      return nil
    end
    local q = _tr.GetOr and _tr:GetOr() or nil
    local yw, pt, rl = 0, 0, 0
    if q ~= nil and q.ToYawPitchRoll ~= nil then
      local vYpr = q:ToYawPitchRoll()
      local a, b, c = Vec3Coords(vYpr)
      if a ~= nil then
        yw, pt, rl = a, b, c
      end
    end
    return px, py, pz, yw, pt, rl
  end)
  if bOk and x ~= nil then
    return x, y, z, yaw, pitch, roll
  end
  return nil
end

-- True while the local player is actively sculpting or has an in-flight TerrainEditMode/stamp preview.
-- Prevents concurrent terrain PreviewChangeList calls that crash the engine (PlanetZoo2.exe+0x6e75372).
local IsLocalTerrainBusy = function()
  local m = s.tActiveMode
  if m ~= nil then
    if m.bMouseHeld == true or m.undoBusyToken ~= nil or m.previewToken ~= nil then
      return true
    end
    if type(m.nMouseHeldFrames) == "number" and m.nMouseHeldFrames > 0 then
      return true
    end
  end
  if s.tActiveStampMode ~= nil then
    return true
  end
  return false
end

TerrainSync.IsLocalTerrainBusy = IsLocalTerrainBusy

local CopyDab = function(_tDab)
  local tCopy = {}
  for k, v in pairs(_tDab) do
    tCopy[k] = v
  end
  return tCopy
end

-- Merges consecutive near-identical dabs in-place into _tPrev while preserving brush intensity & sculpt fidelity.
-- Height-deforming ops merge only while summed intensity stays within c_nCoalesceMaxInt (1.0), so full-strength
-- strokes and 2-pass undo flatten dabs never lose depth. Paint/modifier ops cap merged intensity at 1.0.
local TryCoalesceDab = function(_tPrev, _tCur)
  if type(_tPrev) ~= "table" or type(_tCur) ~= "table" or _tPrev.op ~= _tCur.op then
    return false
  end
  if not (IsFinite(_tPrev.x) and IsFinite(_tPrev.y) and IsFinite(_tPrev.z) and IsFinite(_tPrev.sz) and IsFinite(_tPrev.int)
      and IsFinite(_tCur.x) and IsFinite(_tCur.y) and IsFinite(_tCur.z) and IsFinite(_tCur.sz) and IsFinite(_tCur.int)) then
    return false
  end
  if math.abs(_tPrev.sz - _tCur.sz) > c_nCoalesceSizeEpsCm then
    return false
  end
  if (_tPrev.int >= 0) ~= (_tCur.int >= 0) then
    return false
  end
  local nPosEps = math.max(c_nCoalesceMinPosEpsCm, math.min(c_nCoalesceMaxPosEpsCm, math.floor(math.abs(_tPrev.sz) * c_nCoalescePosFrac)))
  if math.abs(_tPrev.x - _tCur.x) > nPosEps or math.abs(_tPrev.y - _tCur.y) > nPosEps or math.abs(_tPrev.z - _tCur.z) > nPosEps then
    return false
  end
  if _tPrev.layer ~= _tCur.layer or _tPrev.keep ~= _tCur.keep or _tPrev.mod ~= _tCur.mod or _tPrev.grad ~= _tCur.grad
      or _tPrev.tile ~= _tCur.tile or _tPrev.th ~= _tCur.th or _tPrev.bo ~= _tCur.bo or _tPrev.sl ~= _tCur.sl
      or _tPrev.dx ~= _tCur.dx or _tPrev.dy ~= _tCur.dy or _tPrev.dz ~= _tCur.dz then
    return false
  end
  if _tPrev.op == "flatten" or _tPrev.op == "chisel" then
    if math.abs((_tPrev.ox0 or 0) - (_tCur.ox0 or 0)) > nPosEps
        or math.abs((_tPrev.oy0 or 0) - (_tCur.oy0 or 0)) > nPosEps
        or math.abs((_tPrev.oz0 or 0) - (_tCur.oz0 or 0)) > nPosEps then
      return false
    end
  end
  local nSum = _tPrev.int + _tCur.int
  if c_tHeightlessOps[_tPrev.op] then
    _tPrev.int = _tPrev.int >= 0 and math.min(c_nCoalesceMaxInt, nSum) or math.max(-c_nCoalesceMaxInt, nSum)
  else
    if math.abs(nSum) > c_nCoalesceMaxInt then
      return false
    end
    _tPrev.int = nSum
  end
  _tPrev.x, _tPrev.y, _tPrev.z = _tCur.x, _tCur.y, _tCur.z
  return true
end

local FlushPending = function()
  if #s.tPendingDabs == 0 or Bridge.IsApplying() then
    return -- kept until the remote apply ends
  end
  local tDabs = setmetatable(s.tPendingDabs, api.json and api.json.GetArrayMetatable and api.json.GetArrayMetatable() or nil)
  s.tPendingDabs = {}
  s.nFlushTimer = 0
  if not s.bSending then
    return
  end
  s.nStatsPacketsSent = (s.nStatsPacketsSent or 0) + 1
  BuildSync.Count("sent terrain stroke")
  Bridge.SendPacket(c_nTerrainPacket, nil, {
    k = "terrain",
    dabs = tDabs,
    b = s.tDabBase,
  })
end

local GetTerrainRayContext = function()
  local bOk, vt, nTerrainId = pcall(function()
    local tWorld = api.world.GetWorldAPIs()
    if tWorld.CameraModeManager == nil or tWorld.voxelterrain == nil then
      return nil, nil
    end
    return tWorld.voxelterrain, tWorld.CameraModeManager:GetVoxelTerrainID()
  end)
  if not bOk or vt == nil or nTerrainId == nil then
    return nil, nil, nil
  end
  return vt, nTerrainId, Vector3:new(0, -1, 0)
end

-- Samples un-visited 2 m cells under a terrain brush BEFORE the engine mutates voxel terrain.
local SampleBrushPre = function(_tDab)
  if _tDab == nil or not (IsFinite(_tDab.x) and IsFinite(_tDab.z) and IsFinite(_tDab.sz)) then
    return
  end
  local rCm = math.max(100, math.min(math.abs(_tDab.sz), 4000))
  local x0, x1 = _tDab.x - rCm, _tDab.x + rCm
  local z0, z1 = _tDab.z - rCm, _tDab.z + rCm
  if s.tStrokeArea == nil then
    s.tStrokeArea = {x0 = x0, x1 = x1, z0 = z0, z1 = z1}
  else
    s.tStrokeArea.x0 = math.min(s.tStrokeArea.x0, x0)
    s.tStrokeArea.x1 = math.max(s.tStrokeArea.x1, x1)
    s.tStrokeArea.z0 = math.min(s.tStrokeArea.z0, z0)
    s.tStrokeArea.z1 = math.max(s.tStrokeArea.z1, z1)
  end
  if c_tHeightlessOps[_tDab.op] or s.nStrokeCells >= c_nUndoMaxCells then
    return
  end
  local cx, cz, rM = _tDab.x / 100, _tDab.z / 100, rCm / 100
  local ix0 = math.floor((cx - rM) / c_nUndoStepM)
  local ix1 = math.ceil((cx + rM) / c_nUndoStepM)
  local iz0 = math.floor((cz - rM) / c_nUndoStepM)
  local iz1 = math.ceil((cz + rM) / c_nUndoStepM)
  local bLast = s.tLastSampleBounds
  if bLast ~= nil and ix0 >= bLast.ix0 and ix1 <= bLast.ix1 and iz0 >= bLast.iz0 and iz1 <= bLast.iz1 then
    return
  end
  local vt, nTerrainId, vDown = GetTerrainRayContext()
  if vt == nil then
    return
  end
  s.tStrokePre = s.tStrokePre or {}
  local nSampledThisDab = 0
  local bHitCap = false
  pcall(function()
    for ix = ix0, ix1 do
      for iz = iz0, iz1 do
        if s.nStrokeCells >= c_nUndoMaxCells or nSampledThisDab >= c_nUndoSamplePerDab then
          bHitCap = true
          return
        end
        local sKey = ix .. "," .. iz
        if s.tStrokePre[sKey] == nil then
          local wx, wz = ix * c_nUndoStepM, iz * c_nUndoStepM
          local nDist = vt:RayCast(nTerrainId, Vector3:new(wx, 400, wz), vDown, 800)
          nSampledThisDab = nSampledThisDab + 1
          s.nStatsPreSamples = (s.nStatsPreSamples or 0) + 1
          if type(nDist) == "number" then
            s.tStrokePre[sKey] = {ix = ix, iz = iz, h = 400 - nDist}
            s.nStrokeCells = s.nStrokeCells + 1
          end
        end
      end
    end
  end)
  if not bHitCap then
    s.tLastSampleBounds = {ix0 = ix0, ix1 = ix1, iz0 = iz0, iz1 = iz1}
  end
end

-- Dabs 2.5 x the grid step, two passes: one pass of 1.5 x step refilled only 64 cm of a 95 cm pit, this leaves 1 cm
-- (tools/eval_probes/terrain_undo_restore.lua, 2026-12-04).
-- _nPasses: 2 by default; a premade's deep cut (4.4 m live, mp_rotated_aviary_premade) needs 4, the last two narrower: on two PCs
-- (2026-12-26) the redo of a habitat was then 6 cm off on average (worst 46) instead of 12 (worst 101).
-- In a fixed order: overlapping dabs give another ground in another order, and both PCs must end up the same.
local BuildFlattenDabsFromGrid = function(_tGrid, _nPasses)
  local tDabs, tCells = {}, {}
  for _, c in pairs(_tGrid) do
    table.insert(tCells, c)
  end
  table.sort(tCells, function(a, b)
    if a.ix ~= b.ix then
      return a.ix < b.ix
    end
    return a.iz < b.iz
  end)
  local nSzCm = Cm(c_nUndoStepM * 2.5)
  for _, c in ipairs(tCells) do
    local wx, wz = c.ix * c_nUndoStepM, c.iz * c_nUndoStepM
    local hWant = c.h
    if IsFinite(hWant) then
      local cX0, cX1 = _tGrid[(c.ix - 1) .. "," .. c.iz], _tGrid[(c.ix + 1) .. "," .. c.iz]
      local cZ0, cZ1 = _tGrid[c.ix .. "," .. (c.iz - 1)], _tGrid[c.ix .. "," .. (c.iz + 1)]
      local dx = ((cX1 and cX1.h or hWant) - (cX0 and cX0.h or hWant)) / (2 * c_nUndoStepM)
      local dz = ((cZ1 and cZ1.h or hWant) - (cZ0 and cZ0.h or hWant)) / (2 * c_nUndoStepM)
      local nLen = math.sqrt(dx * dx + 1 + dz * dz)
      table.insert(tDabs, {
        op = "flatten", x = Cm(wx), y = Cm(hWant), z = Cm(wz), sz = nSzCm, int = 1000,
        dx = math.floor(-dx / nLen * 1000 + 0.5), dy = math.floor(1 / nLen * 1000 + 0.5),
        dz = math.floor(-dz / nLen * 1000 + 0.5), ox0 = Cm(wx), oy0 = Cm(hWant), oz0 = Cm(wz),
      })
    end
  end
  local nOnePass = #tDabs
  local nNarrowCm = Cm(c_nUndoStepM * 1.5)
  for nPass = 2, _nPasses or 2 do
    for i = 1, nOnePass do
      local tDab = tDabs[i]
      if nPass > 2 then
        tDab = {}
        for k, v in pairs(tDabs[i]) do
          tDab[k] = v
        end
        tDab.sz = nNarrowCm
      end
      table.insert(tDabs, tDab)
    end
  end
  return tDabs
end

-- The dabs of a ground packet: cells = {ix, iz, height in cm, ...} on the 2 m grid, n = passes. nil when it is not valid.
local DabsOfGround = function(_tData)
  local t = _tData.cells
  if type(t) ~= "table" or #t == 0 or #t % 3 ~= 0 or #t > 3 * c_nMaxGroundCells or not IsFinite(_tData.n) then
    return nil
  end
  local tGrid = {}
  for i = 1, #t, 3 do
    if not (IsFinite(t[i]) and IsFinite(t[i + 1]) and IsFinite(t[i + 2])) then
      return nil
    end
    local ix, iz = math.floor(t[i]), math.floor(t[i + 1])
    tGrid[ix .. "," .. iz] = {ix = ix, iz = iz, h = t[i + 2] / 100}
  end
  local nPasses = math.max(1, math.min(6, math.floor(_tData.n)))
  local tDabs = BuildFlattenDabsFromGrid(tGrid, nPasses)
  local nWide, tParts = #tDabs / nPasses * math.min(2, nPasses), {{}}
  local nOxCm, tShifted = IsFinite(_tData.ox) and _tData.ox or 0, {} -- solo loopback; two passes share a dab
  for i, tDab in ipairs(tDabs) do
    if not tShifted[tDab] then
      tShifted[tDab] = true
      tDab.x, tDab.ox0 = tDab.x + nOxCm, tDab.ox0 + nOxCm
    end
    if i == nWide + 1 then
      table.insert(tParts, {})
    end
    table.insert(tParts[#tParts], tDab)
  end
  return tParts
end

-- The wide passes and the narrow ones are two changes: in one change the narrow ones left a bump of 19 cm where a habitat
-- had raised the ground 4.6 m, as a second change 3 cm (two PCs, 2026-12-26). _tState.nDone: changes already made.
-- Then each PC looks at its own ground and does the squares that are still off once more, on their own: after an aviary's
-- 4.6 m hill some were 6 cm off on both (two PCs, 2026-12-27).
local c_nGroundOffM, c_nGroundTouchUps = 0.03, 2
local GroundStillOff = function(_tDabs)
  local tOff, tSeen = {}, {}
  pcall(function()
    local vt, nTerrainId, vDown = GetTerrainRayContext()
    for _, tDab in ipairs(vt ~= nil and _tDabs or {}) do
      local sKey = tDab.x .. "," .. tDab.z
      if not tSeen[sKey] then
        tSeen[sKey] = true
        local nDist = vt:RayCast(nTerrainId, Vector3:new(tDab.x / 100, 400, tDab.z / 100), vDown, 800)
        if IsFinite(nDist) and math.abs(400 - nDist - tDab.y / 100) > c_nGroundOffM then
          table.insert(tOff, tDab)
        end
      end
    end
  end)
  return tOff
end
local Yielding_ApplyGround = function(_tParts, _tState)
  for i = (_tState.nDone or 0) + 1, #_tParts do
    local bDone = TerrainSync.Yielding_ApplyDabs(_tParts[i])
    if bDone ~= true then
      return bDone
    end
    _tState.nDone = i
  end
  for _ = 1, c_nGroundTouchUps do
    local tOff = GroundStillOff(_tParts[#_tParts])
    if #tOff == 0 or TerrainSync.Yielding_ApplyDabs(tOff) ~= true then
      break -- the restore itself is done; what is left is a few cm
    end
  end
  return true
end

local ReplayTerrainGrid = function(_tEntry, _bUndo)
  -- Undo flattens back to the sampled 2 m before-grid; redo replays the stroke's own dabs (TER-03: the after-grid
  -- flatten did not restore the edit 1:1).
  local tMt = api.json and api.json.GetArrayMetatable and api.json.GetArrayMetatable() or nil
  if _bUndo or type(_tEntry.tDabs) ~= "table" or #_tEntry.tDabs == 0 then
    -- The heights travel once and whole, and both PCs make the same dabs of them in one change. As dabs a habitat was
    -- 340 KB, took the friend 15 s, and the ground of the two PCs ended up to 7 cm apart.
    local tCells = {}
    for _, c in pairs(_bUndo and _tEntry.tBefore or _tEntry.tAfter) do
      table.insert(tCells, c.ix)
      table.insert(tCells, c.iz)
      table.insert(tCells, Cm(c.h))
    end
    if #tCells == 0 then
      return
    end
    local tData = {k = "terrain", op = "ground", cells = tMt ~= nil and setmetatable(tCells, tMt) or tCells,
      n = _tEntry.nPasses or 2}
    Bridge.SendPacket(c_nTerrainPacket, nil, tData)
    local tParts = DabsOfGround(tData)
    BuildSync.QueueRemote(function()
      Yielding_ApplyGround(tParts, {})
    end, false, false, _tEntry.tArea)
    return
  end
  local tDabs = _tEntry.tDabs
  for i = 1, #tDabs, c_nMaxDabsPerPacket do
    local tChunk = {}
    for j = i, math.min(#tDabs, i + c_nMaxDabsPerPacket - 1) do
      table.insert(tChunk, tDabs[j])
    end
    if tMt ~= nil then
      setmetatable(tChunk, tMt)
    end
    Bridge.SendPacket(c_nTerrainPacket, nil, {k = "terrain", dabs = tChunk})
  end
  BuildSync.QueueRemote(function()
    TerrainSync.Yielding_ApplyDabs(tDabs)
  end, false, false, _tEntry.tArea)
end

local FinalizeTerrainStroke = function()
  if s.tStrokeArea == nil then
    return
  end
  local tPre, tArea, tStrokeDabs = s.tStrokePre, s.tStrokeArea, s.tStrokeDabs
  s.tStrokePre = nil
  s.tStrokeDabs = nil
  s.nStrokeCells = 0
  s.tStrokeArea = nil
  s.tLastSampleBounds = nil
  if BuildSync.JournalRegion == nil then
    return
  end
  local tAfter = nil
  if tPre ~= nil then
    local vt, nTerrainId, vDown = GetTerrainRayContext()
    if vt ~= nil then
      local nChanged = 0
      tAfter = {}
      pcall(function()
        for sKey, c in pairs(tPre) do
          local nDist = vt:RayCast(nTerrainId, Vector3:new(c.ix * c_nUndoStepM, 400, c.iz * c_nUndoStepM), vDown, 800)
          if type(nDist) == "number" then
            local hNow = 400 - nDist
            tAfter[sKey] = {ix = c.ix, iz = c.iz, h = hNow}
            if math.abs(hNow - c.h) >= 0.02 then
              nChanged = nChanged + 1
            end
          end
        end
      end)
      if nChanged == 0 then
        tAfter = nil
      end
    end
  end
  local tEntry = {tArea = tArea}
  if tPre ~= nil and tAfter ~= nil then
    tEntry.tBefore = tPre
    tEntry.tAfter = tAfter
    tEntry.tDabs = tStrokeDabs
    tEntry.fnReplay = function(_bUndo) ReplayTerrainGrid(tEntry, _bUndo) end
  end
  BuildSync.JournalRegion("terrain", tEntry)
end

-- TER-01: a stamp is undone by the game's own undo on both sides; the id names it in the friend's history.
local JournalStamp = function(_nId, _x, _y, _z, _nHalf)
  if BuildSync.JournalRegion == nil then
    return
  end
  BuildSync.JournalRegion("terrain", {
    tArea = {x0 = _x - _nHalf, x1 = _x + _nHalf, z0 = _z - _nHalf, z1 = _z + _nHalf},
    fnNative = function(_bUndo)
      Bridge.SendOwnEdit(c_nTerrainPacket, nil,
        {k = "terrain", op = _bUndo and "stampundo" or "stampredo", id = _nId, x = _x, y = _y, z = _z})
    end,
  })
end

-- BLD-19: the ground a local premade blueprint flattens joins that premade's undo step, so one Ctrl+Z restores
-- it on both PCs (the premade travels whole as BuildSync k = "bp"; its terrain edit is not a brush stroke).
-- shortcut: only the central 128 m of a larger premade box is sampled; upgrade if huge premades leave ground behind.
local c_nPremadeHalfM = 64
local c_nPremadeSettle = 0.5 -- s after the absorb window closes before the after-sample

local SampleCells = function(_tCells)
  local vt, nTerrainId, vDown = GetTerrainRayContext()
  if vt == nil then
    return nil
  end
  local tOut = {}
  pcall(function()
    for ix = _tCells.ix0, _tCells.ix1 do
      for iz = _tCells.iz0, _tCells.iz1 do
        local nDist = vt:RayCast(nTerrainId, Vector3:new(ix * c_nUndoStepM, 400, iz * c_nUndoStepM), vDown, 800)
        if type(nDist) == "number" then
          tOut[ix .. "," .. iz] = {ix = ix, iz = iz, h = 400 - nDist}
        end
      end
    end
  end)
  return tOut
end

local FinalizePremadeGround = function()
  local tWatch = s.tPremadeGround
  s.tPremadeGround = nil
  if tWatch == nil or BuildSync.JournalRegion == nil then
    return
  end
  local tNow = SampleCells(tWatch) or {}
  local tBefore, tAfter, tArea, nCells = {}, {}, nil, 0
  local nPadCm = Cm(c_nUndoStepM * 2.5)
  for sKey, c in pairs(tWatch.tPre) do
    local a = tNow[sKey]
    if a ~= nil and math.abs(a.h - c.h) >= 0.02 then
      tBefore[sKey], tAfter[sKey] = c, a
      nCells = nCells + 1
      local x, z = Cm(c.ix * c_nUndoStepM), Cm(c.iz * c_nUndoStepM)
      tArea = tArea or {x0 = x, x1 = x, z0 = z, z1 = z}
      tArea.x0, tArea.x1 = math.min(tArea.x0, x - nPadCm), math.max(tArea.x1, x + nPadCm)
      tArea.z0, tArea.z1 = math.min(tArea.z0, z - nPadCm), math.max(tArea.z1, z + nPadCm)
    end
  end
  if tArea == nil then
    return
  end
  local tEntry = {tArea = tArea, tBefore = tBefore, tAfter = tAfter, nPasses = 4}
  tEntry.fnReplay = function(_bUndo) ReplayTerrainGrid(tEntry, _bUndo) end
  if not BuildSync.JournalFollowUp(nil, tArea, tEntry.fnReplay, nil, true) then
    BuildSync.JournalRegion("terrain", tEntry)
  end
  Log("journaled premade ground: " .. nCells .. " cells for Ctrl+Z/Ctrl+Y")
end

local OnPremadeEvent = function(_sPhase, _tBoxCm)
  if _sPhase ~= "before" or not s.bSending or type(_tBoxCm) ~= "table" then
    return
  end
  FinalizePremadeGround() -- an earlier premade placed moments ago keeps its own capture
  local cx, cz = (_tBoxCm.x0 + _tBoxCm.x1) / 200, (_tBoxCm.z0 + _tBoxCm.z1) / 200
  local hx = math.min((_tBoxCm.x1 - _tBoxCm.x0) / 200, c_nPremadeHalfM)
  local hz = math.min((_tBoxCm.z1 - _tBoxCm.z0) / 200, c_nPremadeHalfM)
  local tCells = {
    ix0 = math.floor((cx - hx) / c_nUndoStepM), ix1 = math.ceil((cx + hx) / c_nUndoStepM),
    iz0 = math.floor((cz - hz) / c_nUndoStepM), iz1 = math.ceil((cz + hz) / c_nUndoStepM),
  }
  tCells.tPre = SampleCells(tCells)
  s.tPremadeGround = tCells.tPre ~= nil and tCells or nil
  if s.tPremadeGround ~= nil then
    s.tPremadeGround.nAt = s.nClock
  end
end

local RecordDab = function(_mode, _tDab)
  if not s.bSending or Bridge.IsApplying() then
    return
  end
  if _mode == nil or not _mode.bMouseHeld then
    return
  end
  local tPrev = s.tPendingDabs[#s.tPendingDabs]
  if tPrev ~= nil and TryCoalesceDab(tPrev, _tDab) then
    s.nStatsSenderCoalesced = (s.nStatsSenderCoalesced or 0) + 1
    return
  end
  SampleBrushPre(_tDab)
  if #s.tPendingDabs == 0 then
    s.tDabBase = Bridge.GetBase()
  end
  table.insert(s.tPendingDabs, _tDab)
  s.tStrokeDabs = s.tStrokeDabs or {}
  table.insert(s.tStrokeDabs, _tDab) -- TER-03: redo replays the real stroke (coalescing edits these same tables)
  if #s.tPendingDabs >= c_nMaxDabsPerPacket then
    FlushPending()
  end
end

local MakeBaseDab = function(_sOp, _vPos, _nSize, _nIntensity)
  local x, y, z = Vec3Coords(_vPos)
  if x == nil or not IsFinite(_nSize) or not IsFinite(_nIntensity) then
    return nil
  end
  return {
    op = _sOp,
    x = Cm(x),
    y = Cm(y),
    z = Cm(z),
    sz = Cm(_nSize),
    int = Milli(_nIntensity),
  }
end

-- Creates a lightweight proxy over raw GameTerrainAPI that captures committed brush dabs from TerrainEditMode.
local WrapGameTerrainAPI = function(_mode, _raw)
  if _raw == nil or rawget(_raw, "__PZ2CoopTerrainProxy") then
    return _raw
  end
  local tHooks = {
    __PZ2CoopTerrainProxy = true,

    AddPushPullWithLakeSupportToChangeList = function(_, _clh, _pinch, _lakeId, _vPos, _nSize, _nIntensity, _nQuad, ...)
      local tDab = MakeBaseDab("pushpull", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddPushPullWithLakeSupportToChangeList(_clh, _pinch, _lakeId, _vPos, _nSize, _nIntensity, _nQuad, ...)
    end,

    AddNoisyBrushWithLakeSupportToChangeList = function(_, _clh, _pinch, _lakeId, _vPos, _nSize, _nIntensity, _nTile, _nQuad, ...)
      local tDab = MakeBaseDab("noisy", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        tDab.tile = IsFinite(_nTile) and Milli(_nTile) or 1000
        RecordDab(_mode, tDab)
      end
      return _raw:AddNoisyBrushWithLakeSupportToChangeList(_clh, _pinch, _lakeId, _vPos, _nSize, _nIntensity, _nTile, _nQuad, ...)
    end,

    AddMaskedBrushWithLakeSupportToChangeList = function(_, _clh, _pinch, _lakeId, _pkg, _vPos, _nSize, _nIntensity, _bFlag, _nQuad, ...)
      local tDab = MakeBaseDab("pushpull", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddMaskedBrushWithLakeSupportToChangeList(_clh, _pinch, _lakeId, _pkg, _vPos, _nSize, _nIntensity, _bFlag, _nQuad, ...)
    end,

    AddPlaneFlattenWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _vDir, _vOrigin, _nQuad, ...)
      local tDab = MakeBaseDab("flatten", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        local dx, dy, dz = Vec3Coords(_vDir)
        local ox, oy, oz = Vec3Coords(_vOrigin)
        if dx ~= nil and ox ~= nil then
          tDab.dx, tDab.dy, tDab.dz = Milli(dx), Milli(dy), Milli(dz)
          tDab.ox0, tDab.oy0, tDab.oz0 = Cm(ox), Cm(oy), Cm(oz)
        end
        RecordDab(_mode, tDab)
      end
      return _raw:AddPlaneFlattenWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _vDir, _vOrigin, _nQuad, ...)
    end,

    AddLowerToPlaneWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _vDir, _vOrigin, _nQuad, ...)
      local tDab = MakeBaseDab("chisel", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        local dx, dy, dz = Vec3Coords(_vDir)
        local ox, oy, oz = Vec3Coords(_vOrigin)
        if dx ~= nil and ox ~= nil then
          tDab.dx, tDab.dy, tDab.dz = Milli(dx), Milli(dy), Milli(dz)
          tDab.ox0, tDab.oy0, tDab.oz0 = Cm(ox), Cm(oy), Cm(oz)
        end
        RecordDab(_mode, tDab)
      end
      return _raw:AddLowerToPlaneWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _vDir, _vOrigin, _nQuad, ...)
    end,

    AddSmoothWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _nQuad, ...)
      local tDab = MakeBaseDab("smooth", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddSmoothWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _nQuad, ...)
    end,

    AddSmoothBrushWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _nQuad, ...)
      local tDab = MakeBaseDab("smoothbrush", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddSmoothBrushWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _nQuad, ...)
    end,

    AddRoughenWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _nTile, _nQuad, ...)
      local tDab = MakeBaseDab("roughen", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        tDab.tile = IsFinite(_nTile) and Milli(_nTile) or 1000
        RecordDab(_mode, tDab)
      end
      return _raw:AddRoughenWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _nTile, _nQuad, ...)
    end,

    AddTerraceWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _nHeight, _bOff, _nQuad, ...)
      local tDab = MakeBaseDab("terrace", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        tDab.th = IsFinite(_nHeight) and Cm(_nHeight) or 100
        tDab.bo = _bOff == true and 1 or 0
        RecordDab(_mode, tDab)
      end
      return _raw:AddTerraceWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _nHeight, _bOff, _nQuad, ...)
    end,

    AddGradientConstrainedBrushToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _nSlope, _nQuad, ...)
      local tDab = MakeBaseDab("gradient", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        tDab.sl = IsFinite(_nSlope) and Milli(_nSlope) or 500
        RecordDab(_mode, tDab)
      end
      return _raw:AddGradientConstrainedBrushToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _nSlope, _nQuad, ...)
    end,

    AddPinchBrushToChangeList = function(_, _op, _vPos, _nIntensity, ...)
      local tDab = MakeBaseDab("pinch", _vPos, 4.0, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddPinchBrushToChangeList(_op, _vPos, _nIntensity, ...)
    end,

    AddAttractBrushWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _bFlag, _nQuad, ...)
      local tDab = MakeBaseDab("attract", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddAttractBrushWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _bFlag, _nQuad, ...)
    end,

    AddCurlBrushWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _bFlag, _nQuad, ...)
      local tDab = MakeBaseDab("curl", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddCurlBrushWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _bFlag, _nQuad, ...)
    end,

    AddSharpenBrushWithLakeSupportToChangeList = function(_, _clh, _lakeId, _vPos, _nSize, _nIntensity, _nQuad, ...)
      local tDab = MakeBaseDab("sharpen", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddSharpenBrushWithLakeSupportToChangeList(_clh, _lakeId, _vPos, _nSize, _nIntensity, _nQuad, ...)
    end,

    AddPaintVoxelColoursToChangeList = function(_, _op, _vPos, _nSize, _nIntensity, _nA, _nLayer, _nB, _nMode, _bKeep, ...)
      local tDab = MakeBaseDab("paint", _vPos, _nSize, _nIntensity)
      if tDab ~= nil and IsFinite(_nLayer) then
        tDab.layer = math.floor(_nLayer + 0.5)
        tDab.keep = _bKeep == true and 1 or 0
        RecordDab(_mode, tDab)
      end
      return _raw:AddPaintVoxelColoursToChangeList(_op, _vPos, _nSize, _nIntensity, _nA, _nLayer, _nB, _nMode, _bKeep, ...)
    end,

    AddGradientConstrainedPaintToChangeList = function(_, _op, _vPos, _nSize, _nIntensity, _nA, _nGrad, _nLayer, _bKeep, ...)
      local tDab = MakeBaseDab("paintgrad", _vPos, _nSize, _nIntensity)
      if tDab ~= nil and IsFinite(_nLayer) and IsFinite(_nGrad) then
        tDab.layer = math.floor(_nLayer + 0.5)
        tDab.grad = Milli(_nGrad)
        tDab.keep = _bKeep == true and 1 or 0
        RecordDab(_mode, tDab)
      end
      return _raw:AddGradientConstrainedPaintToChangeList(_op, _vPos, _nSize, _nIntensity, _nA, _nGrad, _nLayer, _bKeep, ...)
    end,

    AddAutoPaintVoxelColoursToChangeList = function(_, _op, _vPos, _nSize, _nIntensity, ...)
      local tDab = MakeBaseDab("autopaint", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddAutoPaintVoxelColoursToChangeList(_op, _vPos, _nSize, _nIntensity, ...)
    end,

    AddCompoundAutoPaintToChangeList = function(_, _op, _pkg, _vPos, _nSize, _nIntensity, _nGrad, ...)
      local tDab = MakeBaseDab("autopaint", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddCompoundAutoPaintToChangeList(_op, _pkg, _vPos, _nSize, _nIntensity, _nGrad, ...)
    end,

    AddSmoothVoxelColoursToChangeList = function(_, _op, _vPos, _nSize, _nIntensity, ...)
      local tDab = MakeBaseDab("smoothpaint", _vPos, _nSize, _nIntensity)
      if tDab ~= nil then
        RecordDab(_mode, tDab)
      end
      return _raw:AddSmoothVoxelColoursToChangeList(_op, _vPos, _nSize, _nIntensity, ...)
    end,

    AddPaintVoxelModifiersToChangeList = function(_, _op, _vPos, _nSize, _nIntensity, _nModIdx, ...)
      local tDab = MakeBaseDab("modifier", _vPos, _nSize, _nIntensity)
      if tDab ~= nil and IsFinite(_nModIdx) then
        tDab.mod = math.floor(_nModIdx + 0.5)
        RecordDab(_mode, tDab)
      end
      return _raw:AddPaintVoxelModifiersToChangeList(_op, _vPos, _nSize, _nIntensity, _nModIdx, ...)
    end,

    AddGradientConstrainedModifiersToChangeList = function(_, _op, _vPos, _nSize, _nIntensity, _nGrad, _nModIdx, ...)
      local tDab = MakeBaseDab("modgrad", _vPos, _nSize, _nIntensity)
      if tDab ~= nil and IsFinite(_nModIdx) and IsFinite(_nGrad) then
        tDab.mod = math.floor(_nModIdx + 0.5)
        tDab.grad = Milli(_nGrad)
        RecordDab(_mode, tDab)
      end
      return _raw:AddGradientConstrainedModifiersToChangeList(_op, _vPos, _nSize, _nIntensity, _nGrad, _nModIdx, ...)
    end,
  }
  return setmetatable(tHooks, {
    __index = function(_, _k)
      local v = _raw[_k]
      if type(v) == "function" then
        return function(_, ...)
          return v(_raw, ...)
        end
      end
      return v
    end,
  })
end

local InstallTerrainHook = function()
  local bOk, TerrainEditMode = pcall(require, "Editors.Terrain.TerrainEditMode")
  if bOk and type(TerrainEditMode) == "table" and rawget(TerrainEditMode, "__PZ2CoopOriginalTransitionIn") == nil then
    local fnOrigIn = TerrainEditMode.TransitionIn
    local fnOrigOut = TerrainEditMode.TransitionOut
    local fnOrigAdv = TerrainEditMode.Advance
    if type(fnOrigIn) == "function" then
      rawset(TerrainEditMode, "__PZ2CoopOriginalTransitionIn", fnOrigIn)
      TerrainEditMode.TransitionIn = function(self, ...)
        local r = fnOrigIn(self, ...)
        if self.GameTerrainAPI ~= nil then
          self.GameTerrainAPI = WrapGameTerrainAPI(self, self.GameTerrainAPI)
          s.tActiveMode = self
        end
        return r
      end
      if type(fnOrigOut) == "function" then
        rawset(TerrainEditMode, "__PZ2CoopOriginalTransitionOut", fnOrigOut)
        TerrainEditMode.TransitionOut = function(self, ...)
          FlushPending()
          FinalizeTerrainStroke()
          if s.tActiveMode == self then
            s.tActiveMode = nil
          end
          return fnOrigOut(self, ...)
        end
      end
      if type(fnOrigAdv) == "function" then
        rawset(TerrainEditMode, "__PZ2CoopOriginalAdvance", fnOrigAdv)
        TerrainEditMode.Advance = function(self, ...)
          -- Never allow local TerrainEditMode to start a PreviewChangeList on top of an in-flight remote commit!
          if Bridge.IsApplying() then
            return
          end
          if self.GameTerrainAPI ~= nil and not rawget(self.GameTerrainAPI, "__PZ2CoopTerrainProxy") then
            self.GameTerrainAPI = WrapGameTerrainAPI(self, self.GameTerrainAPI)
          end
          s.tActiveMode = self
          return fnOrigAdv(self, ...)
        end
      end
      Log("wrapped TerrainEditMode.TransitionIn/Advance")
    end
  end

  -- Large terrain Shape Stamps (cube/sphere/cylinder/pyramid/wedge).
  local bShapeOk, ShapeStampMode = pcall(require, "Editors.Terrain.TerrainShapeStampMode")
  if bShapeOk and type(ShapeStampMode) == "table" and rawget(ShapeStampMode, "__PZ2CoopStampHook") == nil then
    local fnIn, fnOut, fnPlaced = ShapeStampMode.TransitionIn, ShapeStampMode.TransitionOut, ShapeStampMode.FeaturePlaced
    if type(fnPlaced) == "function" then
      rawset(ShapeStampMode, "__PZ2CoopStampHook", true)
      if type(fnIn) == "function" then
        ShapeStampMode.TransitionIn = function(self, ...)
          s.tActiveStampMode = self
          return fnIn(self, ...)
        end
      end
      if type(fnOut) == "function" then
        ShapeStampMode.TransitionOut = function(self, ...)
          if s.tActiveStampMode == self then
            s.tActiveStampMode = nil
          end
          return fnOut(self, ...)
        end
      end
      ShapeStampMode.FeaturePlaced = function(self, ...)
        if s.bSending and c_tAllowedShapes[self.sShapeType] then
          local tr = self.lastCommittedTransform or (self.cShapeStampMoveObject and self.cShapeStampMoveObject:GetTransform())
          local x, y, z, yaw, pitch, roll = TransformCoords(tr)
          local sx, sy, sz = Vec3Coords(self.vSize)
          if x ~= nil and sx ~= nil then
            BuildSync.Count("sent terrain stamp")
            Log(string.format("local terrain shape stamp %s at (%.1f,%.1f,%.1f) size=(%.1f,%.1f,%.1f)",
              tostring(self.sShapeType), x, y, z, sx, sy, sz))
            s.nStampSeq = s.nStampSeq + 1
            Bridge.SendOwnEdit(c_nTerrainPacket, nil, {
              k = "terrain",
              op = "shapestamp",
              id = s.nStampSeq,
              shape = self.sShapeType,
              sx = Cm(sx),
              sy = Cm(sy),
              sz = Cm(sz),
              fill = self.bFill == true and 1 or 0,
              ang = IsFinite(self.nWedgeAngle) and Milli(self.nWedgeAngle) or 0,
              x = Cm(x),
              y = Cm(y),
              z = Cm(z),
              yaw = Milli(yaw),
              pitch = Milli(pitch),
              roll = Milli(roll),
            })
            local nHalf = math.max(Cm(sx), Cm(sz)) / 2
            JournalStamp(s.nStampSeq, Cm(x), Cm(y), Cm(z), nHalf)
          end
        end
        return fnPlaced(self, ...)
      end
      Log("wrapped TerrainShapeStampMode")
    end
  end

  -- Large terrain Height Stamps (mountains, valleys, canyons, cliffs).
  local bHeightOk, HeightStampMode = pcall(require, "Editors.Terrain.TerrainHeightStampMode")
  if bHeightOk and type(HeightStampMode) == "table" and rawget(HeightStampMode, "__PZ2CoopStampHook") == nil then
    local fnIn, fnOut, fnPlaced = HeightStampMode.TransitionIn, HeightStampMode.TransitionOut, HeightStampMode.FeaturePlaced
    if type(fnPlaced) == "function" then
      rawset(HeightStampMode, "__PZ2CoopStampHook", true)
      if type(fnIn) == "function" then
        HeightStampMode.TransitionIn = function(self, ...)
          s.tActiveStampMode = self
          return fnIn(self, ...)
        end
      end
      if type(fnOut) == "function" then
        HeightStampMode.TransitionOut = function(self, ...)
          if s.tActiveStampMode == self then
            s.tActiveStampMode = nil
          end
          return fnOut(self, ...)
        end
      end
      HeightStampMode.FeaturePlaced = function(self, ...)
        if s.bSending and IsSafeIdent(self.sID) then
          local tr = self.lastCommittedTransform or (self.cMoveObject and self.cMoveObject:GetTransform())
          local x, y, z, yaw, pitch, roll = TransformCoords(tr)
          local bScOk, scx, scz = pcall(function()
            return self.vXZScale:GetX(), self.vXZScale:GetY()
          end)
          local bHOk, nHScale = pcall(function()
            return self:FinalHeightScale()
          end)
          if x ~= nil and bScOk and IsFinite(scx) and IsFinite(scz) and bHOk and IsFinite(nHScale) then
            BuildSync.Count("sent terrain stamp")
            Log(string.format("local terrain height stamp %s at (%.1f,%.1f,%.1f) scale=(%.2f,%.2f) h=%.1f",
              tostring(self.sID), x, y, z, scx, scz, nHScale))
            s.nStampSeq = s.nStampSeq + 1
            Bridge.SendOwnEdit(c_nTerrainPacket, nil, {
              k = "terrain",
              op = "heightstamp",
              id = s.nStampSeq,
              sid = self.sID,
              scx = Milli(scx),
              scz = Milli(scz),
              hs = Cm(nHScale),
              fill = self.bFill == true and 1 or 0,
              mir = self.bMirror == true and 1 or 0,
              dmask = self.bEnableDynamicMask ~= false and 1 or 0,
              x = Cm(x),
              y = Cm(y),
              z = Cm(z),
              yaw = Milli(yaw),
              pitch = Milli(pitch),
              roll = Milli(roll),
            })
            JournalStamp(s.nStampSeq, Cm(x), Cm(y), Cm(z), 5000)
          end
        end
        return fnPlaced(self, ...)
      end
      Log("wrapped TerrainHeightStampMode")
    end
  end
end

-- ---- apply (runs on BuildSync's job queue inside Bridge.BeginApply/EndApply) -----------------------------
local ApplyOneDab = function(_gt, _clh, _op, _tDab, _nOxCm)
  if type(_tDab) ~= "table" or not c_tAllowedOps[_tDab.op] then
    return false
  end
  if not (IsFinite(_tDab.x) and IsFinite(_tDab.y) and IsFinite(_tDab.z) and IsFinite(_tDab.sz) and IsFinite(_tDab.int)) then
    return false
  end
  local nSize = math.max(c_nMinBrushSizeM, math.min(c_nMaxBrushSizeM, _tDab.sz / 100))
  local nIntensity = math.max(-c_nMaxIntensity, math.min(c_nMaxIntensity, _tDab.int / 1000))
  local vPos = Vector3:new((_tDab.x + _nOxCm) / 100, _tDab.y / 100, _tDab.z / 100)
  local sOp = _tDab.op

  if sOp == "pushpull" then
    _gt:AddPushPullWithLakeSupportToChangeList(_clh, nil, nil, vPos, nSize, nIntensity, 0)
  elseif sOp == "noisy" then
    local nTile = IsFinite(_tDab.tile) and (_tDab.tile / 1000) or 1.0
    if _gt.AddNoisyBrushWithLakeSupportToChangeList ~= nil then
      _gt:AddNoisyBrushWithLakeSupportToChangeList(_clh, nil, nil, vPos, nSize, nIntensity, nTile, 0)
    else
      _gt:AddPushPullWithLakeSupportToChangeList(_clh, nil, nil, vPos, nSize, nIntensity, 0)
    end
  elseif sOp == "flatten" or sOp == "chisel" then
    local vDir = Vector3:new(0, 1, 0)
    local vOrigin = vPos
    if IsFinite(_tDab.dx) and IsFinite(_tDab.dy) and IsFinite(_tDab.dz) then
      vDir = Vector3:new(_tDab.dx / 1000, _tDab.dy / 1000, _tDab.dz / 1000)
    end
    if IsFinite(_tDab.ox0) and IsFinite(_tDab.oy0) and IsFinite(_tDab.oz0) then
      vOrigin = Vector3:new((_tDab.ox0 + _nOxCm) / 100, _tDab.oy0 / 100, _tDab.oz0 / 100)
    end
    if sOp == "flatten" then
      _gt:AddPlaneFlattenWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, vDir, vOrigin, 0)
    else
      _gt:AddLowerToPlaneWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, vDir, vOrigin, 0)
    end
  elseif sOp == "smooth" then
    _gt:AddSmoothWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, 0)
  elseif sOp == "smoothbrush" then
    _gt:AddSmoothBrushWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, 0)
  elseif sOp == "roughen" then
    local nTile = IsFinite(_tDab.tile) and (_tDab.tile / 1000) or 1.0
    _gt:AddRoughenWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, nTile, 0)
  elseif sOp == "terrace" then
    local nHeight = IsFinite(_tDab.th) and math.max(0.1, math.min(50.0, _tDab.th / 100)) or 1.0
    _gt:AddTerraceWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, nHeight, _tDab.bo == 1, 0)
  elseif sOp == "gradient" then
    local nSlope = IsFinite(_tDab.sl) and math.max(0, math.min(1.57, _tDab.sl / 1000)) or 0.5
    _gt:AddGradientConstrainedBrushToChangeList(_clh, nil, vPos, nSize, nIntensity, nSlope, 0)
  elseif sOp == "pinch" then
    if _gt.AddPinchBrushToChangeList ~= nil then
      _gt:AddPinchBrushToChangeList(_op, vPos, nIntensity)
    else
      return false
    end
  elseif sOp == "attract" then
    _gt:AddAttractBrushWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, false, 0)
  elseif sOp == "curl" then
    _gt:AddCurlBrushWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, false, 0)
  elseif sOp == "sharpen" then
    _gt:AddSharpenBrushWithLakeSupportToChangeList(_clh, nil, vPos, nSize, nIntensity, 0)
  elseif sOp == "paint" then
    local nLayer = IsFinite(_tDab.layer) and math.max(0, math.min(31, math.floor(_tDab.layer))) or 0
    _gt:AddPaintVoxelColoursToChangeList(_op, vPos, nSize, nIntensity, 1, nLayer, 1,
      _gt.PaintVoxelColoursMode_Lerp or 0, _tDab.keep == 1)
  elseif sOp == "paintgrad" then
    local nLayer = IsFinite(_tDab.layer) and math.max(0, math.min(31, math.floor(_tDab.layer))) or 0
    local nGrad = IsFinite(_tDab.grad) and math.max(0.01, math.min(10.0, _tDab.grad / 1000)) or 1.0
    _gt:AddGradientConstrainedPaintToChangeList(_op, vPos, nSize, nIntensity, 1, nGrad, nLayer, _tDab.keep == 1)
  elseif sOp == "autopaint" then
    _gt:AddAutoPaintVoxelColoursToChangeList(_op, vPos, nSize, nIntensity)
  elseif sOp == "smoothpaint" then
    if _gt.AddSmoothVoxelColoursToChangeList ~= nil then
      _gt:AddSmoothVoxelColoursToChangeList(_op, vPos, nSize, nIntensity)
    else
      return false
    end
  elseif sOp == "modifier" then
    local nMod = IsFinite(_tDab.mod) and math.max(0, math.min(16, math.floor(_tDab.mod))) or 0
    if _gt.AddPaintVoxelModifiersToChangeList ~= nil then
      _gt:AddPaintVoxelModifiersToChangeList(_op, vPos, nSize, nIntensity, nMod)
    else
      return false
    end
  elseif sOp == "modgrad" then
    local nMod = IsFinite(_tDab.mod) and math.max(0, math.min(16, math.floor(_tDab.mod))) or 0
    local nGrad = IsFinite(_tDab.grad) and math.max(0.01, math.min(10.0, _tDab.grad / 1000)) or 1.0
    if _gt.AddGradientConstrainedModifiersToChangeList ~= nil then
      _gt:AddGradientConstrainedModifiersToChangeList(_op, vPos, nSize, nIntensity, nGrad, nMod)
    else
      return false
    end
  else
    return false
  end
  return true
end

-- Remote terrain op setup. Vanilla commits turn the op's grid preview off (BaseEditMode.RequestUndoOperation); left on,
-- the other peer kept a blue grid over the edited ground.
local PrepareTerrainOp = function(_gt, _oOp)
  if _oOp == nil then
    return
  end
  if _gt.SetTerrainEditOpCollisionFlags ~= nil then
    _gt:SetTerrainEditOpCollisionFlags(_oOp, true, false, false, false, false, _gt.CheckLakesMode_Off or 0, false)
  end
  if _gt.SetTerrainEditOpGridRenderingEnabled ~= nil then
    _gt:SetTerrainEditOpGridRenderingEnabled(_oOp, false)
  end
end

local IsRemoteTerrainBlocked = function()
  if IsLocalTerrainBusy() then
    return true
  end
  if BuildSync.IsLocalBuildBusy ~= nil then
    return BuildSync.IsLocalBuildBusy() == true
  end
  if BuildSync.IsEditorChangeActive ~= nil and BuildSync.IsEditorChangeActive() == true then
    return true
  end
  return not BuildSync.IsUndoFree()
end

-- _sStamp: a friend's stamp stays in the undo history under this name, so their Ctrl+Z can undo exactly it here
-- (BuildSync refuses the local player's own Ctrl+Z on it). Every other remote commit clears the history.
local CommitChangeListSync = function(_oChangeList, _sStamp)
  -- Re-verify immediately before PreviewChangeList (no yield allowed between this check and PreviewChangeList!).
  if IsRemoteTerrainBlocked() then
    return nil
  end
  local undo = api.undo
  local busyToken, previewToken = undo.PreviewChangeList(_oChangeList)
  while not undo.IsOperationComplete(busyToken) do
    coroutine.yield()
  end
  local bCanCommit = undo.CanCommitPreview(previewToken)
  while bCanCommit == nil do
    coroutine.yield()
    bCanCommit = undo.CanCommitPreview(previewToken)
  end
  local waitToken = bCanCommit and undo.CommitPreview(previewToken) or undo.CancelPreview(previewToken)
  while not undo.IsOperationComplete(waitToken) do
    coroutine.yield()
  end
  undo.Checkpoint({sMode = "PZ2Coop", sStamp = bCanCommit and _sStamp or nil})
  if not (bCanCommit and _sStamp) then
    BuildSync.ClearUndoHistory() -- deferred while the player's terrain stroke runs
  end
  -- Vanilla clears the terrain preview geometry when a tool exits; a remote commit has no tool exit.
  pcall(function()
    local tWorld = api.world.GetWorldAPIs()
    tWorld.gameterrain:ClearPreviewRenderGeometry(tWorld.voxelterrain:GetPrimaryVoxelTerrainEntityID())
  end)
  return bCanCommit == true
end

-- Our own dabs (RegionSync's ground restore after a path removal) in one change list: committed here when the
-- undo system is free, else handed to the open editor like a remote part edit. nil = not possible right now.
TerrainSync.Yielding_ApplyDabs = function(_tDabs)
  local tWorld = api.world.GetWorldAPIs()
  local gt, editors = tWorld.gameterrain, tWorld.editors
  if gt == nil or editors == nil or editors.CreateTerrainUndoOperationsHierarchy == nil or IsLocalTerrainBusy() then
    return nil
  end
  local AddDabs = function(_clh)
    local oOp = _clh:GetTerrainEditOperation()
    PrepareTerrainOp(gt, oOp)
    local n = 0
    for _, tDab in ipairs(_tDabs) do
      if ApplyOneDab(gt, _clh, oOp, tDab, 0) then
        n = n + 1
      end
    end
    return n
  end
  if BuildSync.IsUndoFree() then
    local bOk, vRes = pcall(function()
      local clh = editors:CreateTerrainUndoOperationsHierarchy()
      if AddDabs(clh) == 0 then
        return false
      end
      return CommitChangeListSync(clh:GetFullUndoChangeList())
    end)
    if not bOk then
      Log("ground restore error: " .. tostring(vRes))
      return false
    end
    return vRes
  end
  local tNote = {x = _tDabs[1] and _tDabs[1].x or 0, y = _tDabs[1] and _tDabs[1].y or 0, z = _tDabs[1] and _tDabs[1].z or 0}
  return BuildSync.Yielding_ModeOperation("ground restore", tNote, function(clh)
    AddDabs(clh)
  end)
end

-- A refused edit goes back to the front of its queue (the order of dabs matters) and is tried again a few times.
local c_nMaxFails = 3
local c_nRetryDelay = 2.0
local PutBack = function(_tEntries)
  for i = #_tEntries, 1, -1 do
    table.insert(s.tRemoteQueue, 1, _tEntries[i])
  end
end

local RetryOrReport = function(_tEntries)
  s.nFails = (s.nFails or 0) + 1
  if s.nFails <= c_nMaxFails then
    BuildSync.Count("apply retry")
    s.nNotBefore = s.nClock + c_nRetryDelay
    PutBack(_tEntries)
  else
    s.nFails = 0
    BuildSync.NeedRepair("terrain", nil)
  end
end

local Job_ApplyTerrainBatch = function(_tBatch)
  if IsRemoteTerrainBlocked() then
    -- Put dabs back at the front of the queue without dropping them.
    PutBack(_tBatch)
    return
  end
  local tWorld = api.world.GetWorldAPIs()
  local gt = tWorld.gameterrain
  local editors = tWorld.editors
  if gt == nil or editors == nil or editors.CreateTerrainUndoOperationsHierarchy == nil then
    Log("terrain APIs unavailable; stroke dropped")
    return
  end
  local nApplied = 0
  local bCommitted = false
  local bDeferred = false
  local bOk, sError = pcall(function()
    local clh = editors:CreateTerrainUndoOperationsHierarchy()
    local oChangeList = clh:GetFullUndoChangeList()
    local oOp = clh:GetTerrainEditOperation()
    PrepareTerrainOp(gt, oOp)
    for i = 1, #_tBatch do
      local tItem = _tBatch[i]
      if ApplyOneDab(gt, clh, oOp, tItem.dab, tItem.ox) then
        nApplied = nApplied + 1
      end
    end
    if nApplied == 0 then
      return
    end
    local res = CommitChangeListSync(oChangeList)
    if res == nil then
      bDeferred = true
    else
      bCommitted = res == true
    end
  end)
  if bDeferred then
    PutBack(_tBatch)
    return
  end
  if not bOk then
    Log("terrain stroke error: " .. tostring(sError))
  end
  local nMerged = s.nPendingMerged or 0
  if bCommitted then
    s.nFails = 0
    s.nPendingMerged = 0
    s.nNextCommitAt = s.nClock + c_nMinCommitInterval
    s.nStatsCommits = (s.nStatsCommits or 0) + 1
    s.nStatsDabsApplied = (s.nStatsDabsApplied or 0) + nApplied
    BuildSync.Count("applied terrain stroke")
  elseif nApplied > 0 then
    RetryOrReport(_tBatch)
  end
  Log(string.format("remote terrain stroke (%d dabs, merged=%d, q=%d) %s",
    nApplied, nMerged, #s.tRemoteQueue, bCommitted and "applied" or "rejected"))
end

-- The friend's Ctrl+Z / Ctrl+Y of a stamp: the game's undo, only while that stamp is next in this history.
local Job_UndoTerrainStamp = function(_tEntry, _sStamp)
  if IsRemoteTerrainBlocked() then
    PutBack({_tEntry})
    return
  end
  local bUndo = _tEntry.stamp.op == "stampundo"
  local undo = api.undo
  local bOk, sError = pcall(function()
    local tTop = (bUndo and undo.GetCheckpointData or undo.GetUndoneCheckpointData)()
    if type(tTop) ~= "table" or tTop.sStamp ~= _sStamp then
      global.error("the zoo changed since that stamp", 0)
    end
    local tToken = (bUndo and undo.Undo or undo.Redo)()
    while not undo.IsOperationComplete(tToken) do
      coroutine.yield()
    end
  end)
  Log(string.format("remote terrain %s %s %s", _tEntry.stamp.op, _sStamp, bOk and "applied" or tostring(sError)))
  if bOk then
    BuildSync.Count("applied terrain stamp undo")
  else
    BuildSync.NeedRepair("terrain", nil, _tEntry.nSender)
  end
end

local Job_ApplyTerrainStamp = function(_tEntry)
  local _tData = _tEntry.stamp
  local sStamp = math.type(_tData.id) == "integer" and (tostring(_tEntry.nSender or 0) .. ":" .. _tData.id) or nil
  if _tData.op == "stampundo" or _tData.op == "stampredo" then
    if sStamp ~= nil then
      Job_UndoTerrainStamp(_tEntry, sStamp)
    end
    return
  end
  if IsRemoteTerrainBlocked() then
    PutBack({_tEntry})
    return
  end
  if _tData.op == "ground" then
    local tParts = DabsOfGround(_tData)
    if tParts == nil then
      Log("bad ground packet dropped")
      return
    end
    local bDone = Yielding_ApplyGround(tParts, _tEntry)
    if bDone == nil then
      PutBack({_tEntry})
    elseif bDone then
      s.nFails = 0
      BuildSync.Count("applied ground")
    else
      RetryOrReport({_tEntry})
    end
    Log(string.format("remote ground (%d changes) %s", #tParts, bDone and "applied" or bDone == nil and "waits" or "rejected"))
    return
  end
  local tWorld = api.world.GetWorldAPIs()
  local gt = tWorld.gameterrain
  local editors = tWorld.editors
  if gt == nil or editors == nil then
    return
  end
  local nOxCm = IsFinite(_tData.ox) and _tData.ox or 0
  local vPos = Vector3:new((_tData.x + nOxCm) / 100, _tData.y / 100, _tData.z / 100)
  local vYpr = Vector3:new((_tData.yaw or 0) / 1000, (_tData.pitch or 0) / 1000, (_tData.roll or 0) / 1000)
  local tr = TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(vYpr), vPos)
  local bCommitted = false
  local bDeferred = false

  if _tData.op == "shapestamp" then
    if not c_tAllowedShapes[_tData.shape] or not (IsFinite(_tData.sx) and IsFinite(_tData.sy) and IsFinite(_tData.sz)) then
      return
    end
    local bOk, sErr = pcall(function()
      local clh = editors:CreateUndoOperationsHierarchy()
      PrepareTerrainOp(gt, clh.GetTerrainEditOperation and clh:GetTerrainEditOperation() or nil)
      local vSize = Vector3:new(
        math.max(0.5, math.min(c_nMaxBrushSizeM, _tData.sx / 100)),
        math.max(0.5, math.min(c_nMaxBrushSizeM, _tData.sy / 100)),
        math.max(0.5, math.min(c_nMaxBrushSizeM, _tData.sz / 100)))
      local nAngle = IsFinite(_tData.ang) and (_tData.ang / 1000) or 0
      local moveObj = clh:CreateTerrainShapeStamp(_tData.shape, vSize, _tData.fill == 1, nAngle)
      if moveObj == nil then
        return
      end
      moveObj:SetTransform(tr, {})
      local res = CommitChangeListSync(clh:GetFullUndoChangeList(), sStamp)
      if res == nil then
        bDeferred = true
      else
        bCommitted = res == true
      end
    end)
    if not bOk then
      Log("terrain shape stamp error: " .. tostring(sErr))
    end
  elseif _tData.op == "heightstamp" then
    if not IsSafeIdent(_tData.sid) or not (IsFinite(_tData.scx) and IsFinite(_tData.scz) and IsFinite(_tData.hs)) then
      return
    end
    local oPkg, oPrev = nil, nil
    local bOk, sErr = pcall(function()
      local vt = tWorld.voxelterrain
      if vt == nil or vt.GetPrimaryVoxelTerrainEntityID == nil or gt.CreateHeightStampPackage == nil then
        return
      end
      oPkg = gt:CreateHeightStampPackage(_tData.sid)
      if oPkg == nil then
        return
      end
      local nWait = 0
      while oPkg:AdvanceLoading() and nWait < 300 do
        nWait = nWait + 1
        BuildSync.YieldOpen()
      end
      if not oPkg:IsReady() then
        return
      end
      if IsRemoteTerrainBlocked() then
        bDeferred = true
        return
      end
      local nTerrainId = vt:GetPrimaryVoxelTerrainEntityID()
      oPrev = gt:CreateHeightStampEditPreview(nTerrainId)
      local clh = editors:CreateUndoOperationsHierarchy()
      PrepareTerrainOp(gt, clh.GetTerrainEditOperation and clh:GetTerrainEditOperation() or nil)
      if Vector2 == nil then
        return
      end
      local vXZScale = Vector2:new(
        math.max(0.05, math.min(20.0, _tData.scx / 1000)),
        math.max(0.05, math.min(20.0, _tData.scz / 1000)))
      local nHeightScale = math.max(-200.0, math.min(200.0, _tData.hs / 100))
      local moveObj = gt:CreateMoveObjectHeightStamp(clh, oPkg, oPrev, vXZScale, nHeightScale,
        _tData.fill == 1, _tData.mir == 1, _tData.dmask ~= 0)
      if moveObj == nil then
        return
      end
      moveObj:SetTransform(tr, {})
      local nOpWait = 0
      while gt.AreMoveObjectTerrainEditOpsBusy ~= nil and gt:AreMoveObjectTerrainEditOpsBusy(moveObj) and nOpWait < 300 do
        nOpWait = nOpWait + 1
        coroutine.yield()
      end
      if gt.BuildLakeHighLevelChangeListsForMoveObject ~= nil then
        gt:BuildLakeHighLevelChangeListsForMoveObject(moveObj)
      end
      if gt.BuildVoxelChangeListsForMoveObject ~= nil then
        local tok = gt:BuildVoxelChangeListsForMoveObject(moveObj)
        while tok ~= nil and not api.undo.IsOperationComplete(tok) do
          coroutine.yield()
        end
      end
      local res = CommitChangeListSync(clh:GetFullUndoChangeList(), sStamp)
      if res == nil then
        bDeferred = true
      else
        bCommitted = res == true
      end
    end)
    if oPrev ~= nil then
      pcall(function() oPrev:ReleaseContents() end)
    end
    if oPkg ~= nil then
      pcall(function() oPkg:ReleaseContents() end)
    end
    if not bOk then
      Log("terrain height stamp error: " .. tostring(sErr))
    end
  end

  if bDeferred then
    PutBack({_tEntry})
    return
  end
  if bCommitted then
    s.nFails = 0
    BuildSync.Count("applied terrain stamp")
  else
    RetryOrReport({_tEntry})
  end
  Log(string.format("remote terrain %s %s", tostring(_tData.op), bCommitted and "applied" or "rejected"))
end

-- Footprint (cm) of queued terrain edits; nil (anywhere) for a height stamp, whose asset gives no size.
local AreaOf = function(_tEntries)
  local a = nil
  local Add = function(_x, _z, _nHalf)
    if not (IsFinite(_x) and IsFinite(_z) and IsFinite(_nHalf)) then
      return -- refused by the apply as well
    end
    a = a or {x0 = _x, x1 = _x, z0 = _z, z1 = _z}
    a.x0, a.x1 = math.min(a.x0, _x - _nHalf), math.max(a.x1, _x + _nHalf)
    a.z0, a.z1 = math.min(a.z0, _z - _nHalf), math.max(a.z1, _z + _nHalf)
  end
  for _, t in ipairs(_tEntries) do
    local d = t.stamp
    if d ~= nil and d.op == "shapestamp" and IsFinite(d.sx) and IsFinite(d.sy) and IsFinite(d.sz) then
      Add((IsFinite(d.x) and d.x or 0) + (IsFinite(d.ox) and d.ox or 0), d.z, math.min(c_nMaxBrushSizeM * 100, math.max(d.sx, d.sy, d.sz)))
    elseif d ~= nil and d.op == "ground" and type(d.cells) == "table" then
      for i = 1, #d.cells - 2, 3 do
        if IsFinite(d.cells[i]) and IsFinite(d.cells[i + 1]) then
          Add(d.cells[i] * c_nUndoStepM * 100 + (IsFinite(d.ox) and d.ox or 0), d.cells[i + 1] * c_nUndoStepM * 100, c_nUndoStepM * 250)
        end
      end
    elseif d ~= nil then
      return nil
    elseif type(t.dab) == "table" and IsFinite(t.dab.x) and IsFinite(t.dab.sz) then
      Add(t.dab.x + t.ox, t.dab.z, math.min(c_nMaxBrushSizeM * 100, t.dab.sz))
    end
  end
  return a
end

-- The area (cm) and height (cm) of a received terrain packet; nil for a height stamp.
TerrainSync.PacketArea = function(_d)
  if type(_d.dabs) ~= "table" then
    return AreaOf({{stamp = _d}}), _d.y
  end
  local tEntries = {}
  for i = 1, math.min(#_d.dabs, c_nMaxPacketDabs) do
    table.insert(tEntries, {dab = _d.dabs[i], ox = 0})
  end
  return AreaOf(tEntries), type(_d.dabs[1]) == "table" and _d.dabs[1].y or nil
end

TerrainSync.LowestWaiting = function(_nSlot)
  local n = nil
  for _, t in ipairs(s.tRemoteQueue) do
    if t.nSender == _nSlot and type(t.nQ) == "number" then
      n = math.min(n or t.nQ, t.nQ)
    end
  end
  return n
end

-- True while a batch of _n queued entries may take this one too.
local FitsBatch = function(_n, _tNext)
  if _n < c_nMaxReceiveDabs then
    return true
  end
  local tDab = _tNext.dab
  return _n < c_nMaxRestoreDabs and type(tDab) == "table" and tDab.op == "flatten" and IsFinite(tDab.sz) and
    tDab.sz <= Cm(c_nUndoStepM * 2.5)
end

local PumpRemoteQueue = function()
  if s.bRemoteJobQueued or s.nClock < (s.nNotBefore or 0) or IsRemoteTerrainBlocked() then
    return
  end
  local tHead = s.tRemoteQueue[1]
  if tHead == nil then
    return
  end
  -- Cap remote stroke CommitChangeListSync cadence (~2.2/s) and wait a brief coalesce window so rapid
  -- incoming packets merge into a single voxel/navmesh rebuild. Stamps dispatch immediately in arrival order.
  if tHead.stamp == nil then
    if s.nClock < (s.nNextCommitAt or 0) then
      return
    end
    local nRun = 0
    local nFirstSender = tHead.nSender
    while nRun < c_nMaxReceiveDabs and s.tRemoteQueue[nRun + 1] ~= nil do
      local tCur = s.tRemoteQueue[nRun + 1]
      if tCur.stamp ~= nil or tCur.nSender ~= nFirstSender then
        break
      end
      nRun = nRun + 1
    end
    local bBarrierAfter = s.tRemoteQueue[nRun + 1] ~= nil
    if nRun < c_nMaxReceiveDabs and not bBarrierAfter then
      if s.nQueueFirstAt ~= nil and s.nClock < s.nQueueFirstAt + c_nRemoteCoalesceWindow then
        return
      end
    end
  end
  -- Strictly in arrival order: one stamp, or the strokes up to the next stamp of the same player.
  local tBatch = {}
  while s.tRemoteQueue[1] ~= nil and FitsBatch(#tBatch, s.tRemoteQueue[1]) do
    local tNext, tFirst = s.tRemoteQueue[1], tBatch[1]
    if tFirst ~= nil and (tFirst.stamp ~= nil or tNext.stamp ~= nil or tNext.nSender ~= tFirst.nSender) then
      break
    end
    table.insert(tBatch, table.remove(s.tRemoteQueue, 1))
  end
  if tBatch[1] == nil then
    return
  end
  if #s.tRemoteQueue == 0 then
    s.nQueueFirstAt = nil
  else
    s.nQueueFirstAt = s.nClock
  end
  s.bRemoteJobQueued = true
  BuildSync.SetSender(tBatch[1].nSender, tBatch[1].nQ)
  BuildSync.QueueRemote(function()
    local bOk, sError
    if tBatch[1].stamp ~= nil then
      bOk, sError = pcall(Job_ApplyTerrainStamp, tBatch[1])
    else
      bOk, sError = pcall(Job_ApplyTerrainBatch, tBatch)
    end
    s.bRemoteJobQueued = false -- also after an error: the queue must go on
    if not bOk then
      Log("terrain job error: " .. tostring(sError))
      BuildSync.NeedRepair("terrain", nil)
    end
  end, false, false, AreaOf(tBatch))
  BuildSync.SetSender(nil)
end

-- ---- module API ------------------------------------------------------------------------------------------
TerrainSync.Install = function()
  if s.bInstalled then
    return
  end
  s.tPendingDabs = {}
  s.tRemoteQueue = {}
  s.bRemoteJobQueued = false
  s.nFlushTimer = 0
  s.nNextCommitAt = 0
  s.nQueueFirstAt = nil
  s.tStrokePre = nil
  s.tStrokeDabs = nil
  s.nStrokeCells = 0
  s.tStrokeArea = nil
  s.tLastSampleBounds = nil
  s.nPendingMerged = 0
  s.nStatsCommits = 0
  s.nStatsDabsApplied = 0
  s.nStatsDabsCoalesced = 0
  s.nStatsSenderCoalesced = 0
  s.nStatsPacketsSent = 0
  s.nStatsPreSamples = 0
  InstallTerrainHook()
  if BuildSync.SetExternalBusyCheck ~= nil then
    BuildSync.SetExternalBusyCheck(IsLocalTerrainBusy)
  end
  s.tPremadeGround = nil
  if BuildSync.SetPremadeListener ~= nil then
    BuildSync.SetPremadeListener(OnPremadeEvent, "terrain")
    BuildSync.SetUndoFlushListener(function() FinalizePremadeGround() return false end, "terrain")
  end
  s.bInstalled = true
  Log("installed")
end

TerrainSync.Uninstall = function()
  FlushPending()
  FinalizeTerrainStroke()
  if BuildSync.SetExternalBusyCheck ~= nil then
    BuildSync.SetExternalBusyCheck(nil)
  end
  if BuildSync.SetPremadeListener ~= nil then
    BuildSync.SetPremadeListener(nil, "terrain")
    BuildSync.SetUndoFlushListener(nil, "terrain")
  end
  s.tPremadeGround = nil
  s.bInstalled = false
  s.tPendingDabs = {}
  s.tRemoteQueue = {}
  s.bRemoteJobQueued = false
  s.nNextCommitAt = 0
  s.nQueueFirstAt = nil
  s.tActiveMode = nil
  s.tActiveStampMode = nil
  s.tStrokePre = nil
  s.tStrokeDabs = nil
  s.nStrokeCells = 0
  s.tStrokeArea = nil
  s.tLastSampleBounds = nil
  s.nPendingMerged = 0
end

TerrainSync.ResetSnapshot = function()
  s.tPendingDabs = {}
  s.tRemoteQueue = {}
  s.bRemoteJobQueued = false
  s.nFlushTimer = 0
  s.nNextCommitAt = 0
  s.nQueueFirstAt = nil
  s.tStrokePre = nil
  s.tStrokeDabs = nil
  s.nStrokeCells = 0
  s.tStrokeArea = nil
  s.tLastSampleBounds = nil
  s.nPendingMerged = 0
  s.nStatsCommits = 0
  s.nStatsDabsApplied = 0
  s.nStatsDabsCoalesced = 0
  s.nStatsSenderCoalesced = 0
  s.nStatsPacketsSent = 0
  s.nStatsPreSamples = 0
end

TerrainSync.GetStats = function()
  return {
    nCommits = s.nStatsCommits or 0,
    nDabsApplied = s.nStatsDabsApplied or 0,
    nDabsCoalesced = s.nStatsDabsCoalesced or 0,
    nSenderCoalesced = s.nStatsSenderCoalesced or 0,
    nPacketsSent = s.nStatsPacketsSent or 0,
    nQueueLen = #s.tRemoteQueue,
    nPreSamples = s.nStatsPreSamples or 0,
  }
end

-- Autotest stand-in for the terrain tool: _mode ({bMouseHeld = true}) becomes the active tool and the returned proxy
-- records dabs like the wrapped TerrainEditMode.GameTerrainAPI. bMouseHeld = false ends the stroke; nil drops the tool.
TerrainSync.TestToolProxy = function(_mode)
  s.tActiveMode = _mode
  return _mode ~= nil and WrapGameTerrainAPI(_mode, api.world.GetWorldAPIs().gameterrain) or nil
end

TerrainSync.IsIdle = function()
  return #s.tPendingDabs == 0 and #s.tRemoteQueue == 0 and not s.bRemoteJobQueued
end

TerrainSync.Update = function(_nDt, _bSending)
  if not s.bInstalled then
    return
  end
  s.nClock = s.nClock + _nDt
  s.bSending = _bSending
  InstallTerrainHook()
  local bReleased = s.tActiveMode == nil or not s.tActiveMode.bMouseHeld
  if #s.tPendingDabs > 0 then
    s.nFlushTimer = s.nFlushTimer + _nDt
    if bReleased or s.nFlushTimer >= c_nFlushInterval then
      FlushPending()
    end
  end
  if bReleased and s.tStrokeArea ~= nil then
    FinalizeTerrainStroke()
  end
  if s.tPremadeGround ~= nil and not BuildSync.IsPremadeQuiet() and s.nClock - s.tPremadeGround.nAt >= c_nPremadeSettle then
    FinalizePremadeGround()
  end
  PumpRemoteQueue()
end

TerrainSync.OnPacket = function(_tMsg)
  if _tMsg.nType ~= c_nTerrainPacket or type(_tMsg.tData) ~= "table" or _tMsg.tData.k ~= "terrain" then
    return false
  end
  local d = _tMsg.tData
  if d.op == "shapestamp" or d.op == "heightstamp" or d.op == "stampundo" or d.op == "stampredo" then
    if not (IsFinite(d.x) and IsFinite(d.y) and IsFinite(d.z)) then
      Log("terrain stamp without position dropped")
      return true
    end
    if BuildSync.NoteRemoteEdit ~= nil then
      local tArea = TerrainSync.PacketArea(d) or {x0 = d.x - 5000, x1 = d.x + 5000, z0 = d.z - 5000, z1 = d.z + 5000}
      BuildSync.NoteRemoteEdit(tArea, d.x, d.y, d.z, nil, _tMsg.nSender ~= nil)
    end
    if #s.tRemoteQueue < c_nMaxRemoteQueueDabs then
      table.insert(s.tRemoteQueue, {stamp = d, nSender = _tMsg.nSender, nQ = d.q})
    else
      BuildSync.NeedRepair("terrain", nil, _tMsg.nSender)
    end
    PumpRemoteQueue()
    return true
  end
  if d.op == "ground" then
    if BuildSync.NoteRemoteEdit ~= nil then
      BuildSync.NoteRemoteEdit(TerrainSync.PacketArea(d), nil, nil, nil, nil, _tMsg.nSender ~= nil)
    end
    table.insert(s.tRemoteQueue, {stamp = d, nSender = _tMsg.nSender, nQ = d.q})
    PumpRemoteQueue()
    return true
  end
  if type(d.dabs) ~= "table" or #d.dabs == 0 then
    Log("empty terrain stroke dropped")
    return true
  end
  if BuildSync.NoteRemoteEdit ~= nil then
    local tArea = TerrainSync.PacketArea(d)
    if tArea ~= nil then
      BuildSync.NoteRemoteEdit(tArea, nil, nil, nil, nil, _tMsg.nSender ~= nil)
    end
  end
  local nOxCm = IsFinite(d.ox) and d.ox or 0
  local bWasEmpty = #s.tRemoteQueue == 0
  for i = 1, math.min(#d.dabs, c_nMaxPacketDabs) do
    local tDab = d.dabs[i]
    local tLast = s.tRemoteQueue[#s.tRemoteQueue]
    if tLast ~= nil and tLast.stamp == nil and tLast.nSender == _tMsg.nSender and tLast.ox == nOxCm
        and TryCoalesceDab(tLast.dab, tDab) then
      s.nPendingMerged = (s.nPendingMerged or 0) + 1
      s.nStatsDabsCoalesced = (s.nStatsDabsCoalesced or 0) + 1
    elseif #s.tRemoteQueue < c_nMaxRemoteQueueDabs then
      table.insert(s.tRemoteQueue, {dab = type(tDab) == "table" and CopyDab(tDab) or tDab, ox = nOxCm, nSender = _tMsg.nSender, nQ = d.q})
    else
      BuildSync.NeedRepair("terrain", nil, _tMsg.nSender)
      break
    end
  end
  if bWasEmpty and #s.tRemoteQueue > 0 then
    s.nQueueFirstAt = s.nClock
  end
  PumpRemoteQueue()
  return true
end
