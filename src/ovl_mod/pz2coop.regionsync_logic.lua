-- Pure region-sync logic (box math, packet checks, path chunk planning); hot-swappable via --hot-logic.
-- Rules: no api.* calls, no receivers, no undo wrappers, no require, no state.
local global = _G
local math = global.math
local string = global.string
local table = global.table
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local type = global.type
local rawget = global.rawget
local rawset = global.rawset

local Logic = rawget(global, "__PZ2CoopRegionSyncLogic")
if Logic == nil then
  Logic = {}
  rawset(global, "__PZ2CoopRegionSyncLogic", Logic)
end
-- Loaded by require (game or offline harness): register the module name the vanilla way.
local sModuleName = ...
if sModuleName ~= nil and rawget(global, "module") ~= nil then
  global.module(sModuleName)
end

Logic.c_nMaxRegionM = 400 -- larger "changes" are park-wide refreshes, not edits
Logic.c_nInsideTolM = 1.0 -- receiver: chunks may reach this far past the area and still count as inside
Logic.c_nPathMeasureExpandYM = 3 -- vertical query margin (m) when measuring newly landed path Y offset (BLD-08)
Logic.c_nMaxPathHeightFixCm = 250 -- sanity clamp (cm): never blindly jump a path > 2.5 m vertically (BLD-08)

Logic.Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

Logic.HasFlag = function(_nFlags, _nBit)
  local bOk, bHas = pcall(function()
    return (math.tointeger(_nFlags) & math.tointeger(_nBit)) ~= 0
  end)
  return bOk and bHas
end

Logic.Vec3 = function(_v)
  local bOk, x, y, z = pcall(function()
    return _v:GetX(), _v:GetY(), _v:GetZ()
  end)
  if bOk and type(x) == "number" and type(y) == "number" and type(z) == "number" then
    return x, y, z
  end
  return nil
end

-- ---- boxes (metres) --------------------------------------------------------------------------------------
Logic.Grow = function(_t, _vMin, _vMax)
  local x0, y0, z0 = Logic.Vec3(_vMin)
  local x1, y1, z1 = Logic.Vec3(_vMax)
  if x0 == nil or x1 == nil then
    return _t
  end
  if x1 - x0 > Logic.c_nMaxRegionM or z1 - z0 > Logic.c_nMaxRegionM then
    return _t
  end
  if _t == nil then
    return {x0 = x0, y0 = y0, z0 = z0, x1 = x1, y1 = y1, z1 = z1}
  end
  _t.x0, _t.y0, _t.z0 = math.min(_t.x0, x0), math.min(_t.y0, y0), math.min(_t.z0, z0)
  _t.x1, _t.y1, _t.z1 = math.max(_t.x1, x1), math.max(_t.y1, y1), math.max(_t.z1, z1)
  return _t
end

Logic.BoxUnion = function(_a, _b)
  if _a == nil then
    return _b
  end
  if _b == nil then
    return _a
  end
  return {x0 = math.min(_a.x0, _b.x0), y0 = math.min(_a.y0, _b.y0), z0 = math.min(_a.z0, _b.z0),
    x1 = math.max(_a.x1, _b.x1), y1 = math.max(_a.y1, _b.y1), z1 = math.max(_a.z1, _b.z1)}
end

Logic.Expand = function(_r, _n)
  return {x0 = _r.x0 - _n, y0 = _r.y0 - _n, z0 = _r.z0 - _n, x1 = _r.x1 + _n, y1 = _r.y1 + _n, z1 = _r.z1 + _n}
end

Logic.ExpandY = function(_r, _nExtraY)
  return {x0 = _r.x0, y0 = _r.y0 - _nExtraY, z0 = _r.z0, x1 = _r.x1, y1 = _r.y1 + _nExtraY, z1 = _r.z1}
end

-- True when a newly landed path hit belongs to _r's footprint and expected vertical band (BLD-08).
Logic.PathMeasureHitFits = function(_tHitBox, _r)
  if _tHitBox == nil or _r == nil then
    return false
  end
  local cx = (_tHitBox.x0 + _tHitBox.x1) / 2
  local cz = (_tHitBox.z0 + _tHitBox.z1) / 2
  if cx < _r.x0 or cx > _r.x1 or cz < _r.z0 or cz > _r.z1 then
    return false
  end
  return _tHitBox.y1 >= _r.y0 - Logic.c_nPathMeasureExpandYM and _tHitBox.y0 <= _r.y1 + Logic.c_nPathMeasureExpandYM
end

-- True only for a sane, non-reseat blueprint Y offset that should trigger a one-shot height correction (BLD-08).
Logic.ShouldCorrectPathHeight = function(_nDy, _nTolCm, _bReseat, _nBy0)
  return _nDy ~= nil and not _bReseat and _nBy0 ~= nil and
    math.abs(_nDy) > _nTolCm and math.abs(_nDy) <= Logic.c_nMaxPathHeightFixCm
end

-- BLD-15: ignore vertical dy when only one end of a sloped path shifted (adjacent seam chunk re-tessellated).
Logic.ConsistentPathDy = function(_nDy0, _nDy1, _nTolCm)
  if _nDy0 == nil then return nil end
  if _nDy1 == nil then return _nDy0 end
  local nTol = _nTolCm or 15
  if math.abs(_nDy0) <= nTol or math.abs(_nDy1) <= nTol then return 0 end
  if (_nDy0 > 0) ~= (_nDy1 > 0) then return 0 end
  if math.abs(_nDy0 - _nDy1) > math.max(nTol * 2, 30) then return 0 end
  return _nDy0
end

-- BLD-15: fallback volumes.TerrainActionType_* list after bMalformedPathPart[_Tunnel] refusal.
Logic.PathRetryActions = function(_nTa)
  return _nTa == 0 and {} or (_nTa == 3 and {0} or {3, 0})
end

Logic.IsValidRegion = function(_r)
  if type(_r) ~= "table" then return false end
  local F = Logic.IsFiniteNum
  if not (F(_r.x0) and F(_r.y0) and F(_r.z0) and F(_r.x1) and F(_r.y1) and F(_r.z1)) then return false end
  local m = Logic.c_nMaxRegionM * 2
  return math.abs(_r.x1 - _r.x0) <= m and math.abs(_r.y1 - _r.y0) <= m and math.abs(_r.z1 - _r.z0) <= m
end

-- Union of _r and _r shifted vertically by -_nDyCm (the direction CorrectPathHeight moves the path).
Logic.ShiftedRegionY = function(_r, _nDyCm)
  local nShiftM = -(_nDyCm or 0) / 100
  return Logic.BoxUnion(_r, {x0 = _r.x0, x1 = _r.x1, z0 = _r.z0, z1 = _r.z1,
    y0 = _r.y0 + nShiftM, y1 = _r.y1 + nShiftM})
end

Logic.Shift = function(_r, _nDx)
  return {x0 = _r.x0 + _nDx, y0 = _r.y0, z0 = _r.z0, x1 = _r.x1 + _nDx, y1 = _r.y1, z1 = _r.z1}
end

Logic.RegionText = function(_r)
  return string.format("(%.1f,%.1f,%.1f)-(%.1f,%.1f,%.1f)", _r.x0, _r.y0, _r.z0, _r.x1, _r.y1, _r.z1)
end

Logic.Overlaps = function(_a, _b)
  return _a.x0 <= _b.x1 and _a.x1 >= _b.x0 and _a.y0 <= _b.y1 and _a.y1 >= _b.y0 and _a.z0 <= _b.z1 and _a.z1 >= _b.z0
end

-- XZ only: _a lies inside _b.
Logic.Inside = function(_a, _b)
  return _a.x0 >= _b.x0 and _a.x1 <= _b.x1 and _a.z0 >= _b.z0 and _a.z1 <= _b.z1
end

Logic.Centre = function(_t)
  return {x = Logic.Cm((_t.x0 + _t.x1) / 2), y = Logic.Cm((_t.y0 + _t.y1) / 2), z = Logic.Cm((_t.z0 + _t.z1) / 2)}
end

-- ---- packet fields --------------------------------------------------------------------------------------
Logic.RegionFromData = function(_t)
  local x0, x1 = _t.x0 / 100, _t.x1 / 100
  local y0, y1 = _t.y0 / 100, _t.y1 / 100
  local z0, z1 = _t.z0 / 100, _t.z1 / 100
  if Logic.IsFiniteNum(x0) and Logic.IsFiniteNum(x1) and x0 > x1 then x0, x1 = x1, x0 end
  if Logic.IsFiniteNum(y0) and Logic.IsFiniteNum(y1) and y0 > y1 then y0, y1 = y1, y0 end
  if Logic.IsFiniteNum(z0) and Logic.IsFiniteNum(z1) and z0 > z1 then z0, z1 = z1, z0 end
  return {x0 = x0, y0 = y0, z0 = z0, x1 = x1, y1 = y1, z1 = z1}
end

-- wp = 1: the blueprint is placed where it was saved (+ ox, + the kdy height fix), not re-targeted to cx/cy/cz.
Logic.TargetOf = function(_tData)
  return {x = _tData.cx + (_tData.ox or 0), y = _tData.cy, z = _tData.cz, by0 = _tData.by0,
    bKeep = _tData.wp == 1, ox = _tData.ox or 0, dy = _tData.kdy or 0}
end

Logic.HabitatTypeFor = function(_sBoundaryType)
  local sType = string.lower(global.tostring(_sBoundaryType))
  if string.find(sType, "acrylic", 1, true) then
    return "Aquarium"
  end
  return "Standard"
end

-- A path terrain action from a packet: volumes.TerrainActionType_* is 0-4 (None, FlattenOnGround, Tunnel,
-- PathJoinPartFlatten, FillGround; retail 2026-11-29). Anything else = nil.
Logic.PathTerrainAction = function(_n)
  if type(_n) == "number" and _n == math.floor(_n) and _n >= 0 and _n <= 4 then
    return _n
  end
  return nil
end

-- Packet field tg: the sender's terrain heights under its path (BLD-07), {x0, z0 (cm), nx, nz, c = {cell, height
-- cm, ...}}, cell = i * nz + j + 1 on a grid of _nStepM from (x0, z0). Decoded for RegionSync's ground restore:
-- tH[cell] = false where the sender gave a height (restore it), true elsewhere; tWant[cell] = height (m).
-- nil when malformed. _nOxCm: the loopback x shift.
Logic.c_nGroundTargetMaxCells = 2500
Logic.GroundTarget = function(_tg, _nOxCm, _nStepM)
  local IsInt = function(_n, _nMin, _nMax)
    return type(_n) == "number" and _n == math.floor(_n) and _n >= _nMin and _n <= _nMax
  end
  if type(_tg) ~= "table" or not Logic.IsFiniteNum(_tg.x0) or not Logic.IsFiniteNum(_tg.z0) or
      not IsInt(_tg.nx, 1, Logic.c_nGroundTargetMaxCells) or not IsInt(_tg.nz, 1, Logic.c_nGroundTargetMaxCells) or
      _tg.nx * _tg.nz > Logic.c_nGroundTargetMaxCells or type(_tg.c) ~= "table" or #_tg.c % 2 ~= 0 then
    return nil
  end
  local nCells = _tg.nx * _tg.nz
  local nOx = Logic.IsFiniteNum(_nOxCm) and _nOxCm or 0
  local g = {x0 = (_tg.x0 + nOx) / 100, z0 = _tg.z0 / 100, nx = _tg.nx, nz = _tg.nz, nStep = _nStepM, tH = {}, tWant = {}}
  for k = 1, nCells do
    g.tH[k] = true
  end
  local nGiven = 0
  for k = 1, #_tg.c, 2 do
    local nCell, nH = _tg.c[k], _tg.c[k + 1]
    if not IsInt(nCell, 1, nCells) or not Logic.IsFiniteNum(nH) then
      return nil
    end
    g.tH[nCell], g.tWant[nCell] = false, nH / 100
    nGiven = nGiven + 1
  end
  return nGiven > 0 and g or nil
end

-- The sender's height (m) at the grid point nearest (x, z), nil off the grid or where it gave none.
Logic.GroundTargetY = function(_g, _x, _z)
  local i = math.floor((_x - _g.x0) / _g.nStep + 0.5)
  local j = math.floor((_z - _g.z0) / _g.nStep + 0.5)
  if i < 0 or i >= _g.nx or j < 0 or j >= _g.nz then
    return nil
  end
  return _g.tWant[i * _g.nz + j + 1]
end

-- Keeps only cells whose 4 grid neighbours also have a height (tH[cell] = true for the rest); tWant stays,
-- so slopes still read the edge heights.
Logic.GroundTargetInterior = function(_g)
  local tDrop = {}
  for i = 0, _g.nx - 1 do
    for j = 0, _g.nz - 1 do
      local k = i * _g.nz + j + 1
      if _g.tH[k] == false and not (i > 0 and i < _g.nx - 1 and j > 0 and j < _g.nz - 1 and
          _g.tWant[k - _g.nz] and _g.tWant[k + _g.nz] and _g.tWant[k - 1] and _g.tWant[k + 1]) then
        table.insert(tDrop, k)
      end
    end
  end
  for _, k in ipairs(tDrop) do
    _g.tH[k] = true
  end
  return _g
end

Logic.IsFiniteNum = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

Logic.IsSafeBoundaryType = function(_v)
  return type(_v) == "string" and #_v > 0 and #_v <= 64 and string.match(_v, "^[%w_]+$") ~= nil
end

-- BLD-16: Null barriers ("Null") have no flexi slots, never modify terrain, and require bHabitatWall=true.
Logic.IsNullBoundaryType = function(_v)
  return type(_v) == "string" and string.lower(_v) == "null"
end

Logic.IsAllNullFence = function(_tData)
  if type(_tData) ~= "table" then return false end
  local n = 0
  for _, tList in ipairs({_tData.posts, _tData.panels}) do
    if type(tList) == "table" then
      for _, tItem in ipairs(tList) do
        local st = type(tItem) == "table" and type(tItem.f) == "table" and tItem.f.sBoundaryType or nil
        if st ~= nil then
          n = n + 1
          if not Logic.IsNullBoundaryType(st) then return false end
        end
      end
    end
  end
  return n > 0
end

Logic.NormalizeBoundaryPiece = function(_tData, _bPanel)
  if type(_tData) ~= "table" or not Logic.IsNullBoundaryType(_tData.sBoundaryType) then return false end
  _tData.sBoundaryType = "Null"
  if _bPanel and _tData.bHabitatWall == nil then _tData.bHabitatWall = true end
  return true
end

Logic.ClampHeightAbove = function(_y, _h, _minH)
  local F = Logic.IsFiniteNum
  return (F(_y) and F(_h) and F(_minH) and _h < _y + _minH) and (_y + _minH) or _h
end

Logic.NormDir = function(_x, _y, _z)
  local len = math.sqrt(_x * _x + _y * _y + _z * _z)
  if len > 1e-5 then
    return _x / len, _y / len, _z / len
  end
  return 0, 0, 1
end

-- ---- path chunks ----------------------------------------------------------------------------------------
-- Sender: select chunks overlapping _r plus any lying inside the grown area. Receiver (_rInside): skip chunks
-- reaching > c_nInsideTolM outside _rInside. Deduplicates chunk IDs.
Logic.PlanPathChunks = function(_r, _rInside, _tOrder, _tBoxByChunk, _tWholeByChunk, _fnShapeBox)
  local nAdded = 0
  if _rInside == nil then
    local rArea = _r
    for _, nChunk in ipairs(_tOrder) do
      rArea = Logic.BoxUnion(rArea, _tWholeByChunk[nChunk] or _tBoxByChunk[nChunk] or nil)
    end
    local bGrew, nPass = true, 0
    while bGrew and nPass < 5 do
      bGrew, nPass = false, nPass + 1
      local rFit = Logic.Expand(rArea, Logic.c_nInsideTolM)
      for nChunk, tWhole in pairs(_tWholeByChunk) do
        if _tBoxByChunk[nChunk] == nil and Logic.Inside(tWhole, rFit) then
          table.insert(_tOrder, nChunk)
          _tBoxByChunk[nChunk] = tWhole
          rArea = Logic.BoxUnion(rArea, tWhole)
          nAdded, bGrew = nAdded + 1, true
        end
      end
    end
  end
  -- Receiver: skip chunks reaching more than c_nInsideTolM outside its area. Deleting a whole chunk that
  -- sticks out removes path the sender never re-sent (the "disconnected path" after a delete).
  local rTol = _rInside and Logic.Expand(_rInside, Logic.c_nInsideTolM) or nil
  local tSelect, tSelected, nKept = {}, {}, 0
  for _, nChunk in ipairs(_tOrder) do
    if not tSelected[nChunk] then
      local tWhole = _tWholeByChunk[nChunk] or _fnShapeBox(nChunk)
      if rTol ~= nil and tWhole ~= nil and not Logic.Inside(tWhole, rTol) then
        nKept = nKept + 1
      else
        tSelected[nChunk] = true
        table.insert(tSelect, nChunk)
      end
    end
  end
  return tSelect, nAdded, nKept
end

return Logic
