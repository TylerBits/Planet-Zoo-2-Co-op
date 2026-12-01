-- Comparison of zoos (docs/four_player/step_4_drift_viewers.md). The host sends what it has in one map cell at a time:
-- packet 0x30 {k = "digest", x, z (cell corner, cm), y (ground at its centre, cm), b = its edit counts, o = flat list of
-- objects {name ("" = building), x, y, z (cm), ...}, f = fence posts {x, y, z, ...}, p = path samples ("0"/"1")}. A guest
-- whose zoo holds exactly the same edits compares with tolerances. A cell that differs twice is reported to the host
-- (0x12 k = "session" op = "drift"), which repairs paths and offers a Resync of that player for anything else.
-- Cells edited moments ago come first; between them a slow sweep covers the rest, objects of the loaded save included.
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
local coroutine = global.coroutine
local setmetatable = global.setmetatable
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local RegionSync = require("PZ2Coop.RegionSync")
local TerrainSync = require("PZ2Coop.TerrainSync")
local ConflictSync = require("PZ2Coop.ConflictSync")

local DriftSync = module(...)

local c_nDigestPacket, c_nSessionPacket = 0x30, 0x12
local c_nCellCm = 3200
local c_nHalfHeightCm = 2500 -- above and below the ground; what is further up or down is not compared
local c_nSampleCm = 200
local c_nSamples = c_nCellCm // c_nSampleCm
local c_nSamplesPerFrame = 24
local c_nEditDelay = 8.0 -- s after the last edit in a cell
local c_nRecheckDelay = 5.0
local c_nSweepInterval = 2.0
local c_nSweepCells = 80 -- to each side of the map's centre; maps reach past 1.5 km (live 2026-12-01)
local c_nSweepPerFrame = 4
local c_nObjTolCm, c_nPostTolCm = 60, 100
local c_nMaxObjects = 1500 -- a fuller cell is not compared
local c_nMaxRepairsPerCell = 2
local c_nMaxReportsPerMinute = 30

local s = {
  nClock = 0,
  nSweep = 0,
  nSweepAt = 0,
  tDue = {}, -- cell key -> {cx, cz, nAt}
  worker = nil,
  tRx = nil, -- guest: newest digest to compare
  tBad = {}, -- guest: cell key .. kind -> true (seen once) | "told"
  tSkip = {}, -- host: areas (cm) where it lacks a guest's edit
  tRepaired = {}, -- host: cell key .. slot -> count
  tReports = {}, -- host: slot -> times
  nCompared = 0,
  nSent = 0,
}

local Log = function(_s)
  Bridge.Log("drift: " .. _s)
end

local IsNum = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

local Key = function(_cx, _cz)
  return _cx .. "," .. _cz
end

local Quiet = function()
  return BuildSync.IsIdle() and RegionSync.IsIdle() and TerrainSync.IsIdle() and not Bridge.IsApplying() and not Bridge.IsFenced() and
    ConflictSync.IsIdle()
end

-- Edit counts of the players who are here, as text: equal text = the same edits.
local CountsText = function(_b)
  local tSlots = {}
  for nSlot in pairs((Bridge.GetPlayers())) do
    table.insert(tSlots, nSlot)
  end
  table.sort(tSlots)
  for i, nSlot in ipairs(tSlots) do
    local n = type(_b) == "table" and _b[nSlot + 1] or 0
    tSlots[i] = nSlot .. "=" .. tostring(n or 0)
  end
  return table.concat(tSlots, " ")
end

-- A 2 m grid over the cell and one sample around it (the guest's tolerance).
local Yielding_Paths = function(_x, _z, _y, _nMargin)
  local r = {x0 = _x / 100 - 2, x1 = (_x + c_nCellCm) / 100 + 2, z0 = _z / 100 - 2, z1 = (_z + c_nCellCm) / 100 + 2,
    y0 = (_y - c_nHalfHeightCm) / 100, y1 = (_y + c_nHalfHeightCm) / 100}
  local t = {}
  if not RegionSync.HasPath(r) then
    return t -- none in the cell
  end
  local n = 0
  for i = -_nMargin, c_nSamples - 1 + _nMargin do
    t[i] = {}
    for j = -_nMargin, c_nSamples - 1 + _nMargin do
      local x, z = (_x + (i + 0.5) * c_nSampleCm) / 100, (_z + (j + 0.5) * c_nSampleCm) / 100
      t[i][j] = RegionSync.HasPath({x0 = x - 0.25, x1 = x + 0.25, z0 = z - 0.25, z1 = z + 0.25, y0 = r.y0, y1 = r.y1})
      n = n + 1
      if n % c_nSamplesPerFrame == 0 then
        coroutine.yield()
      end
    end
  end
  return t
end

local At = function(_t, _i, _j)
  return _t[_i] ~= nil and _t[_i][_j] == true
end

local Any = function(_t, _i, _j)
  for di = -1, 1 do
    for dj = -1, 1 do
      if At(_t, _i + di, _j + dj) then
        return true
      end
    end
  end
  return false
end

local Inside = function(_t, _x, _z, _y, _nMargin)
  return _t.x >= _x + _nMargin and _t.x < _x + c_nCellCm - _nMargin and _t.z >= _z + _nMargin and
    _t.z < _z + c_nCellCm - _nMargin and math.abs(_t.y - _y) <= c_nHalfHeightCm - _nMargin
end

-- Objects and fence posts in and around the cell.
local Yielding_Objects = function(_x, _z, _y)
  local xc, zc = _x + c_nCellCm / 2, _z + c_nCellCm / 2
  local tObjs = BuildSync.Yielding_ListNear(xc, _y, zc, 3600)
  local r = {x0 = _x / 100 - 2, x1 = (_x + c_nCellCm) / 100 + 2, z0 = _z / 100 - 2, z1 = (_z + c_nCellCm) / 100 + 2,
    y0 = (_y - c_nHalfHeightCm) / 100, y1 = (_y + c_nHalfHeightCm) / 100}
  return tObjs, RegionSync.ListPosts(r)
end

-- ---- host ------------------------------------------------------------------------------------------------
local Array = function(_t)
  return setmetatable(_t, api.json.GetArrayMetatable and api.json.GetArrayMetatable() or nil)
end

local Job_SendDigest = function(_cx, _cz)
  local x, z = _cx * c_nCellCm, _cz * c_nCellCm
  for _, a in ipairs(s.tSkip) do
    if a.x0 <= x + c_nCellCm and a.x1 >= x and a.z0 <= z + c_nCellCm and a.z1 >= z then
      return
    end
  end
  local sBefore = CountsText(Bridge.GetBase())
  local yGround = RegionSync.GroundY((x + c_nCellCm / 2) / 100, (z + c_nCellCm / 2) / 100)
  if yGround == nil then
    return -- off the map
  end
  local y = math.floor(yGround * 100 + 0.5)
  local tObjs, tPosts = Yielding_Objects(x, z, y)
  local o, f = {}, {}
  for _, t in ipairs(tObjs) do
    if Inside(t, x, z, y, 0) then
      table.insert(o, t.sName)
      table.insert(o, t.x)
      table.insert(o, t.y)
      table.insert(o, t.z)
    end
  end
  for _, t in ipairs(tPosts) do
    if Inside(t, x, z, y, 0) then
      table.insert(f, t.x)
      table.insert(f, t.y)
      table.insert(f, t.z)
    end
  end
  local tPath = Yielding_Paths(x, z, y, 0)
  local tBits = {}
  if next(tPath) ~= nil then
    for i = 0, c_nSamples - 1 do
      for j = 0, c_nSamples - 1 do
        table.insert(tBits, At(tPath, i, j) and "1" or "0")
      end
    end
  end
  if #o > c_nMaxObjects * 4 or not Quiet() or CountsText(Bridge.GetBase()) ~= sBefore then
    return -- changed while it was read
  end
  s.nSent = s.nSent + 1
  Bridge.SendPacket(c_nDigestPacket, nil, {k = "digest", x = x, z = z, y = y, b = Bridge.GetBase(), o = Array(o), f = Array(f),
    p = table.concat(tBits)})
end

-- Host: an edit (own or received) changed this area (cm).
DriftSync.NoteArea = function(_tArea)
  if Bridge.GetRole() ~= "host" or not (IsNum(_tArea.x0) and IsNum(_tArea.x1) and IsNum(_tArea.z0) and IsNum(_tArea.z1)) then
    return
  end
  local x0, x1 = _tArea.x0 // c_nCellCm, _tArea.x1 // c_nCellCm
  local z0, z1 = _tArea.z0 // c_nCellCm, _tArea.z1 // c_nCellCm
  if x1 - x0 > 8 or z1 - z0 > 8 then
    return -- the sweep covers it
  end
  for cx = x0, x1 do
    for cz = z0, z1 do
      local i, j = math.floor(cx), math.floor(cz)
      s.tDue[Key(i, j)] = {cx = i, cz = j, nAt = s.nClock + c_nEditDelay}
    end
  end
end

-- Host: a guest found a difference. First a second look; then the repair or a report.
DriftSync.OnReport = function(_d, _nSender, _fnReport)
  if Bridge.GetRole() ~= "host" or (_nSender or 0) <= 0 or math.type(_d.cx) ~= "integer" or math.type(_d.cz) ~= "integer" or
      math.abs(_d.cx) > 10000 or math.abs(_d.cz) > 10000 then
    return
  end
  local tTimes = s.tReports[_nSender] or {}
  s.tReports[_nSender] = tTimes
  while tTimes[1] ~= nil and s.nClock - tTimes[1] > 60 do
    table.remove(tTimes, 1)
  end
  if #tTimes >= c_nMaxReportsPerMinute then
    return
  end
  table.insert(tTimes, s.nClock)
  local sCell = Key(_d.cx, _d.cz)
  if _d.first == true then
    s.tDue[sCell] = {cx = _d.cx, cz = _d.cz, nAt = s.nClock + c_nRecheckDelay}
    return
  end
  local sWhat = _d.w == "path" and "paths" or _d.w == "fence" and "fences" or "objects"
  Log("player " .. _nSender .. "'s zoo differs in cell " .. sCell .. ": " .. sWhat)
  local sCount = sCell .. ":" .. _nSender
  local nDone = s.tRepaired[sCount] or 0
  if _d.w == "path" and nDone < c_nMaxRepairsPerCell then
    s.tRepaired[sCount] = nDone + 1
    local x, z = _d.cx * c_nCellCm, _d.cz * c_nCellCm
    local y = RegionSync.GroundY((x + c_nCellCm / 2) / 100, (z + c_nCellCm / 2) / 100)
    if y ~= nil then
      ConflictSync.RequestRepair({x0 = x, x1 = x + c_nCellCm, z0 = z, z1 = z + c_nCellCm}, y * 100 - c_nHalfHeightCm,
        y * 100 + c_nHalfHeightCm, true, false, {[_nSender] = true})
      s.tDue[sCell] = {cx = _d.cx, cz = _d.cz, nAt = s.nClock + c_nEditDelay * 2}
      return
    end
  end
  _fnReport({[_nSender] = true}, sWhat)
end

-- ---- guest -----------------------------------------------------------------------------------------------
local Differs = function(_sCell, _cx, _cz, _sWhat, _sDetail)
  local sKey = _sCell .. ":" .. _sWhat
  local sState = s.tBad[sKey]
  if sState == "told" then
    return
  end
  Log("cell " .. _sCell .. " " .. _sWhat .. " differs from the host's" .. (sState and " again" or "") .. ": " .. _sDetail)
  s.tBad[sKey] = sState and "told" or "first"
  Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "drift", cx = _cx, cz = _cz, w = _sWhat, first = sState == nil})
end

-- Is there one of _tList (flat, _nStep fields per row, position at _nPos) within the tolerance?
local Find = function(_list, _t, _nTol)
  for _, u in ipairs(_list) do
    if u.sName == _t.sName and math.abs(u.x - _t.x) <= _nTol and math.abs(u.y - _t.y) <= _nTol and math.abs(u.z - _t.z) <= _nTol then
      return true
    end
  end
  return false
end

local CompareLists = function(_tTheirs, _tOwn, _x, _z, _y, _nTol)
  local nMissing, nExtra, sExample = 0, 0, nil
  for _, t in ipairs(_tTheirs) do
    if Inside(t, _x, _z, _y, 0) and not Find(_tOwn, t, _nTol) then
      nMissing = nMissing + 1
      sExample = sExample or ("missing " .. tostring(t.sName) .. " at " .. t.x .. "," .. t.y .. "," .. t.z)
    end
  end
  for _, t in ipairs(_tOwn) do
    if Inside(t, _x, _z, _y, _nTol) and not Find(_tTheirs, t, _nTol) then
      nExtra = nExtra + 1
      sExample = sExample or ("extra " .. tostring(t.sName) .. " at " .. t.x .. "," .. t.y .. "," .. t.z)
    end
  end
  return nMissing + nExtra, sExample
end

local Rows = function(_list, _bNamed)
  local tOut = {}
  local nStep = _bNamed and 4 or 3
  for i = 1, #_list - nStep + 1, nStep do
    local nAt = _bNamed and i + 1 or i
    local x, y, z = _list[nAt], _list[nAt + 1], _list[nAt + 2]
    if not (IsNum(x) and IsNum(y) and IsNum(z)) or (_bNamed and type(_list[i]) ~= "string") then
      return nil
    end
    table.insert(tOut, {sName = _bNamed and _list[i] or "", x = x, y = y, z = z})
  end
  return tOut
end

local Job_Compare = function(_d)
  local sBefore = CountsText(Bridge.GetBase())
  local tTheirs, tTheirPosts = Rows(_d.o, true), Rows(_d.f, false)
  if tTheirs == nil or tTheirPosts == nil then
    return
  end
  local x, y, z = _d.x, _d.y, _d.z
  local tObjs, tPosts = Yielding_Objects(x, z, y)
  local tPath = Yielding_Paths(x, z, y, 1)
  if not Quiet() or CountsText(Bridge.GetBase()) ~= sBefore or CountsText(_d.b) ~= sBefore then
    return -- edits on their way: this cell comes again
  end
  s.nCompared = s.nCompared + 1
  local cx, cz = math.floor(x // c_nCellCm), math.floor(z // c_nCellCm)
  local sCell = Key(cx, cz)
  local Judge = function(_sWhat, _n, _sDetail)
    if _n > 0 then
      Differs(sCell, cx, cz, _sWhat, _n .. " (" .. tostring(_sDetail) .. ")")
    else
      s.tBad[sCell .. ":" .. _sWhat] = nil
    end
  end
  Judge("object", CompareLists(tTheirs, tObjs, x, z, y, c_nObjTolCm))
  Judge("fence", CompareLists(tTheirPosts, tPosts, x, z, y, c_nPostTolCm))
  local tWant, nPath = {}, 0
  for i = 0, c_nSamples - 1 do
    tWant[i] = {}
    for j = 0, c_nSamples - 1 do
      local n = i * c_nSamples + j + 1
      tWant[i][j] = string.sub(_d.p, n, n) == "1"
    end
  end
  for i = 0, c_nSamples - 1 do
    for j = 0, c_nSamples - 1 do
      local bBorder = i == 0 or j == 0 or i == c_nSamples - 1 or j == c_nSamples - 1 -- the host's neighbours are unknown
      if (At(tWant, i, j) and not Any(tPath, i, j)) or (not bBorder and At(tPath, i, j) and not Any(tWant, i, j)) then
        nPath = nPath + 1
      end
    end
  end
  Judge("path", nPath, "2 m samples")
end

-- ---- module API ------------------------------------------------------------------------------------------
DriftSync.OnPacket = function(_tMsg)
  local d = _tMsg.tData
  if _tMsg.nType ~= c_nDigestPacket or type(d) ~= "table" or d.k ~= "digest" then
    return false
  end
  if Bridge.GetRole() == "client" and (_tMsg.nSender or 0) == 0 and IsNum(d.x) and IsNum(d.y) and IsNum(d.z) and
      type(d.o) == "table" and type(d.f) == "table" and type(d.p) == "string" and
      (#d.p == 0 or #d.p == c_nSamples * c_nSamples) and #d.o <= c_nMaxObjects * 4 and #d.f <= c_nMaxObjects * 3 then
    s.tRx = d
  end
  return true
end

DriftSync.Reset = function()
  s.tSkip = {}
  s.tDue, s.tBad, s.tRepaired, s.tReports, s.worker, s.tRx = {}, {}, {}, {}, nil, nil
end

-- A resynced guest starts over.
DriftSync.ForgetSlot = function(_nSlot)
  s.tReports[_nSlot] = nil
  for sKey in pairs(s.tRepaired) do
    if string.match(sKey, ":(%d+)$") == tostring(_nSlot) then
      s.tRepaired[sKey] = nil
    end
  end
end

DriftSync.SkipArea = function(_tArea)
  if _tArea ~= nil then
    table.insert(s.tSkip, _tArea)
  end
end

DriftSync.ClearSkips = function()
  s.tSkip = {}
end

DriftSync.Counts = function()
  return s.nSent, s.nCompared
end

local NextCell = function()
  local sBest, tBest = nil, nil
  for sKey, t in pairs(s.tDue) do
    if t.nAt <= s.nClock and (tBest == nil or t.nAt < tBest.nAt) then
      sBest, tBest = sKey, t
    end
  end
  if tBest ~= nil then
    s.tDue[sBest] = nil
    return tBest.cx, tBest.cz
  end
  if s.nClock - s.nSweepAt < c_nSweepInterval then
    return nil
  end
  -- shortcut: empty cells are skipped, so an object only a guest has in one is found only if it was edited there.
  local nSide = 2 * c_nSweepCells
  for _ = 1, c_nSweepPerFrame do
    s.nSweep = (s.nSweep + 1) % (nSide * nSide)
    local cx, cz = s.nSweep % nSide - c_nSweepCells, s.nSweep // nSide - c_nSweepCells
    local x, z = (cx + 0.5) * c_nCellCm, (cz + 0.5) * c_nCellCm
    local y = RegionSync.GroundY(x / 100, z / 100)
    if y ~= nil and (BuildSync.HasObjects(x, y * 100, z, 2400) or RegionSync.HasPath({x0 = x / 100 - 16, x1 = x / 100 + 16,
      z0 = z / 100 - 16, z1 = z / 100 + 16, y0 = y - 25, y1 = y + 25})) then
      s.nSweepAt = s.nClock
      return cx, cz
    end
  end
  return nil
end

DriftSync.Update = function(_nDt)
  s.nClock = s.nClock + _nDt
  if s.worker ~= nil then
    local bOk, sError = coroutine.resume(s.worker)
    if not bOk then
      Log("job failed: " .. tostring(sError))
    end
    if not bOk or coroutine.status(s.worker) == "dead" then
      s.worker = nil
    end
    return
  end
  if Bridge.IsLoopback() or not Bridge.IsPeerConnected() or not Quiet() then
    return
  end
  if Bridge.GetRole() == "host" then
    local cx, cz = NextCell()
    if cx ~= nil then
      s.worker = coroutine.create(function() Job_SendDigest(cx, cz) end)
    end
  elseif s.tRx ~= nil then
    local d = s.tRx
    s.tRx = nil
    s.worker = coroutine.create(function() Job_Compare(d) end)
  end
end
