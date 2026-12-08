-- Conflicting edits (docs/four_player/step_3_conflicts.md): host only.
--
-- Every zoo edit (0x20-0x23) carries q = the sender's own count of edits and b = how many edits of each player its zoo
-- held when the edit was made (pz2coop.bridge.lua). Two edits conflict when neither player had seen the other's, so
-- players applied them in different orders. Paths, fences and ground: once the area is quiet the host sends its own
-- final state of it to everyone. Two moves of one object: the first one here wins, the other copy is removed everywhere.
-- What cannot be repaired that way (habitats, very large areas) is reported, and the host may resync those players.
local global = _G
local table = global.table
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local RegionSync = require("PZ2Coop.RegionSync")
local TerrainSync = require("PZ2Coop.TerrainSync")

local ConflictSync = module(...)

local c_nPlaceObject, c_nDeleteSpatial, c_nRegion, c_nTerrain = 0x20, 0x21, 0x22, 0x23
local c_nMaxLog = 300
local c_nQuiet = 1.5 -- s without a new conflict in an area before it is repaired
local c_nSameObjectCm = 25
local c_nStampHalfCm = 5000 -- a height stamp's asset gives no size
local c_nMaxSideCm = 20000 -- a larger area is reported instead of repaired
local c_nMaxPerMinute = 20 -- repairs one player can cause; more are reported instead

local s = {
  nClock = 0,
  tLog = {}, -- oldest first: {nSlot, sId, q, b, sKind, tArea, tFrom, sName, mv}
  tDropped = {}, -- slot -> highest q that fell out of the log
  tLosers = {}, -- "slot:mv" of moves that lost
  tRepairs = {}, -- {tArea (cm), y0, y1 (cm), bPath, bFence, tSlots, nTime}
  tCaused = {}, -- slot -> times of its recent conflicts
  nRepairs = 0,
  fnReport = nil, -- (slots, what): differences the host should resync
}

local Log = function(_s)
  Bridge.Log("conflict: " .. _s)
end

local IsNum = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

local Touch = function(_a, _b)
  return _a.x0 <= _b.x1 and _a.x1 >= _b.x0 and _a.z0 <= _b.z1 and _a.z1 >= _b.z0
end

local PlayerId = function(_nSlot)
  local t = Bridge.GetPlayers()[_nSlot]
  return t and t.sId or nil
end

-- Had the maker of _b (a packet field) seen edit _q of player _nSlot?
local HasSeen = function(_b, _nSlot, _q)
  local n = type(_b) == "table" and _b[_nSlot + 1] or 0
  return type(n) == "number" and n >= _q
end

-- What a packet changes, or nil when it cannot conflict.
local EntryOf = function(_nType, _d)
  if _nType == c_nRegion and (_d.k == "path" or _d.k == "fence") and IsNum(_d.x0) and IsNum(_d.x1) and
      IsNum(_d.z0) and IsNum(_d.z1) then
    return {sKind = "ground", bPath = _d.k == "path", bFence = _d.k == "fence",
      tArea = {x0 = _d.x0, x1 = _d.x1, z0 = _d.z0, z1 = _d.z1},
      y0 = IsNum(_d.y0) and _d.y0 or nil, y1 = IsNum(_d.y1) and _d.y1 or nil}
  elseif _nType == c_nRegion and _d.k == "water" and IsNum(_d.x) and IsNum(_d.z) then
    return {sKind = "water", tArea = BuildSync.AreaAround(_d.x, _d.z, 300),
      y0 = IsNum(_d.y) and _d.y or nil, y1 = IsNum(_d.y) and _d.y or nil}
  elseif _nType == c_nTerrain and _d.k == "terrain" then
    local tArea, y = TerrainSync.PacketArea(_d)
    if tArea == nil and IsNum(_d.x) and IsNum(_d.z) then
      tArea = BuildSync.AreaAround(_d.x, _d.z, c_nStampHalfCm)
      y = _d.y
    end
    return tArea ~= nil and {sKind = "ground", tArea = tArea, y0 = IsNum(y) and y or nil, y1 = IsNum(y) and y or nil} or nil
  elseif _nType == c_nPlaceObject and _d.k == "gmove" and IsNum(_d.x) and IsNum(_d.y) and IsNum(_d.z) then
    return {sKind = "move", mv = _d.mv, sName = _d.n, m = IsNum(_d.m) and _d.m or nil,
      tFrom = {x = _d.x, y = _d.y, z = _d.z},
      tTo = IsNum(_d.nx) and {x = _d.nx, y = _d.ny, z = _d.nz} or nil, bGmove = true}
  elseif _nType == c_nDeleteSpatial and IsNum(_d.mv) and IsNum(_d.x) and IsNum(_d.y) and IsNum(_d.z) then
    return {sKind = "move", mv = _d.mv, sName = _d.n, m = IsNum(_d.m) and _d.m or nil,
      tFrom = {x = _d.x, y = _d.y, z = _d.z}}
  elseif _nType == c_nDeleteSpatial and IsNum(_d.x) and IsNum(_d.y) and IsNum(_d.z) then
    return {sKind = "delete", sName = _d.n, m = IsNum(_d.m) and _d.m or nil,
      tFrom = {x = _d.x, y = _d.y, z = _d.z}}
  end
  return nil
end

local SameSpot = function(_a, _b)
  local dx, dy, dz = _a.x - _b.x, _a.y - _b.y, _a.z - _b.z
  return dx * dx + dy * dy + dz * dz <= c_nSameObjectCm * c_nSameObjectCm
end

local Conflicts = function(_tOld, _tNew)
  if (_tOld.sKind == "move" or _tOld.sKind == "delete") and (_tNew.sKind == "move" or _tNew.sKind == "delete") then
    if _tOld.sKind == "delete" and _tNew.sKind == "delete" then
      return false -- concurrent delete of the same object converges cleanly
    end
    if _tOld.sName == nil and _tNew.sName == nil and _tOld.m ~= nil and _tNew.m ~= nil and _tOld.m ~= _tNew.m then
      return false -- distinct building groups with different member counts
    end
    return _tOld.sName == _tNew.sName and SameSpot(_tOld.tFrom, _tNew.tFrom)
  end
  if _tOld.sKind ~= _tNew.sKind then
    return false
  end
  return Touch(_tOld.tArea, _tNew.tArea)
end

local Report = function(_tSlots, _sWhat)
  if s.fnReport ~= nil then
    s.fnReport(_tSlots, _sWhat)
  end
end

local Min = function(_a, _b)
  return _a ~= nil and _b ~= nil and math.min(_a, _b) or _a or _b
end

local Max = function(_a, _b)
  return _a ~= nil and _b ~= nil and math.max(_a, _b) or _a or _b
end

-- Adds a repair, merged with those it touches.
local AddRepair = function(_t)
  local i = 1
  while s.tRepairs[i] ~= nil do
    local t = s.tRepairs[i]
    if Touch(t.tArea, _t.tArea) then
      table.remove(s.tRepairs, i)
      _t.tArea = {x0 = math.min(t.tArea.x0, _t.tArea.x0), x1 = math.max(t.tArea.x1, _t.tArea.x1),
        z0 = math.min(t.tArea.z0, _t.tArea.z0), z1 = math.max(t.tArea.z1, _t.tArea.z1)}
      _t.y0, _t.y1 = Min(t.y0, _t.y0), Max(t.y1, _t.y1)
      _t.bPath, _t.bFence = t.bPath or _t.bPath, t.bFence or _t.bFence
      for nSlot in pairs(t.tSlots) do
        _t.tSlots[nSlot] = true
      end
      i = 1 -- the larger area may touch an earlier one
    else
      i = i + 1
    end
  end
  table.insert(s.tRepairs, _t)
end

-- A player who causes many repairs: the rest is reported.
local TakeBudget = function(_nSlot)
  if _nSlot == 0 then
    return true
  end
  local t = s.tCaused[_nSlot] or {}
  s.tCaused[_nSlot] = t
  while t[1] ~= nil and s.nClock - t[1] > 60 do
    table.remove(t, 1)
  end
  if #t >= c_nMaxPerMinute then
    return false
  end
  table.insert(t, s.nClock)
  return true
end

-- An edit as this host learns of it: a guest's as it is handed over, an own one as it is sent.
ConflictSync.OnEdit = function(_nSlot, _nType, _d)
  if Bridge.GetRole() ~= "host" or Bridge.IsLoopback() or type(_d) ~= "table" or not IsNum(_d.q) then
    return
  end
  if _nType == c_nPlaceObject and _d.k ~= "gmove" and IsNum(_d.mv) then
    local sKey = _nSlot .. ":" .. tostring(_d.mv)
    if s.tLosers[sKey] then
      s.tLosers[sKey] = nil
      Log("player " .. _nSlot .. "'s move lost, its copy is removed")
      BuildSync.RemoveMoved(_d, function()
        Report({[_nSlot] = true}, "moved object")
      end)
    end
    return
  end
  local tNew = EntryOf(_nType, _d)
  if tNew == nil then
    return
  end
  -- G1: the host's own repair (rp = 1) is its final state of an area, not a player's edit. Logged, every guest
  -- stroke made in that area before the repair reached it counted as a new conflict and sent the next repair: one
  -- repair per stroke (path flicker on everyone at 350+ ms).
  if _nSlot == 0 and _d.rp == 1 then
    return
  end
  tNew.nSlot, tNew.sId, tNew.q = _nSlot, PlayerId(_nSlot), _d.q
  local tHit = nil -- the area of a repair: both edits
  local AddHit = function(_tOld)
    tHit = tHit or {tArea = {x0 = tNew.tArea.x0, x1 = tNew.tArea.x1, z0 = tNew.tArea.z0, z1 = tNew.tArea.z1},
      y0 = tNew.y0, y1 = tNew.y1, bPath = tNew.bPath, bFence = tNew.bFence, tSlots = {[_nSlot] = true}, nTime = s.nClock}
    local a = tHit.tArea
    if _tOld ~= nil then
      local b = _tOld.tArea
      a.x0, a.x1, a.z0, a.z1 = math.min(a.x0, b.x0), math.max(a.x1, b.x1), math.min(a.z0, b.z0), math.max(a.z1, b.z1)
      tHit.y0, tHit.y1 = Min(tHit.y0, _tOld.y0), Max(tHit.y1, _tOld.y1)
      tHit.bPath, tHit.bFence = tHit.bPath or _tOld.bPath, tHit.bFence or _tOld.bFence
      tHit.tSlots[_tOld.nSlot] = true
    end
  end
  for _, tOld in ipairs(s.tLog) do
    if tOld.nSlot ~= _nSlot and tOld.sId == PlayerId(tOld.nSlot) and not HasSeen(_d.b, tOld.nSlot, tOld.q) and
        Conflicts(tOld, tNew) then
      if tNew.sKind == "move" then
        if tNew.bGmove and tNew.tTo ~= nil then
          Log("player " .. _nSlot .. "'s group move lost, reporting")
          Report({[_nSlot] = true, [tOld.nSlot] = true}, "moved object")
        else
          s.tLosers[_nSlot .. ":" .. tostring(_d.mv)] = true
        end
      elseif tNew.sKind == "delete" then
        Log("player " .. _nSlot .. "'s delete raced player " .. tOld.nSlot .. "'s move")
        if tOld.mv ~= nil then
          s.tLosers[tOld.nSlot .. ":" .. tostring(tOld.mv)] = true
        end
        Report({[_nSlot] = true, [tOld.nSlot] = true}, "deleted/moved object")
      elseif tNew.sKind == "water" then
        Log("players edited water in one area at once")
        Report({[_nSlot] = true, [tOld.nSlot] = true}, "water")
      else
        AddHit(tOld)
      end
    end
  end
  if tNew.sKind == "ground" then
    for nSlot, q in pairs(s.tDropped) do
      if nSlot ~= _nSlot and not HasSeen(_d.b, nSlot, q) then
        AddHit(nil) -- older than the log reaches
      end
    end
  end
  table.insert(s.tLog, tNew)
  if #s.tLog > c_nMaxLog then
    local tOld = table.remove(s.tLog, 1)
    s.tDropped[tOld.nSlot] = tOld.q
  end
  if tHit ~= nil then
    Log("players edited one area at once, the last edit is player " .. _nSlot .. "'s")
    if TakeBudget(_nSlot) then
      AddRepair(tHit)
    else
      Report(tHit.tSlots, "edits")
    end
  end
end

-- Also used by the comparison of zoos: makes everyone's paths (or fences) and ground in an area like the host's.
ConflictSync.RequestRepair = function(_tArea, _y0, _y1, _bPath, _bFence, _tSlots)
  AddRepair({tArea = _tArea, y0 = _y0, y1 = _y1, bPath = _bPath, bFence = _bFence, tSlots = _tSlots, nTime = s.nClock})
end

-- A player's slot was given up: its count of edits starts again.
ConflictSync.ForgetSlot = function(_nSlot)
  s.tDropped[_nSlot] = nil
  s.tCaused[_nSlot] = nil
  for i = #s.tLog, 1, -1 do
    if s.tLog[i].nSlot == _nSlot then
      table.remove(s.tLog, i)
    end
  end
end

ConflictSync.Reset = function()
  s.tLog, s.tDropped, s.tLosers, s.tRepairs, s.tCaused = {}, {}, {}, {}, {}
end

ConflictSync.SetReportListener = function(_fn)
  s.fnReport = _fn
end

ConflictSync.IsIdle = function()
  return #s.tRepairs == 0
end

ConflictSync.CountRepairs = function()
  return s.nRepairs
end

ConflictSync.Update = function(_nDt)
  s.nClock = s.nClock + _nDt
  if Bridge.GetRole() ~= "host" or #s.tRepairs == 0 then
    return
  end
  if not Bridge.IsPeerConnected() then
    s.tRepairs = {}
    return
  end
  local t = s.tRepairs[1]
  if s.nClock - t.nTime < c_nQuiet or Bridge.IsFenced() or not (BuildSync.IsIdle() and RegionSync.IsIdle() and
      TerrainSync.IsIdle()) then
    return
  end
  table.remove(s.tRepairs, 1)
  local a = t.tArea
  if a.x1 - a.x0 > c_nMaxSideCm or a.z1 - a.z0 > c_nMaxSideCm then
    Report(t.tSlots, "edits in a large area")
    return
  end
  s.nRepairs = s.nRepairs + 1
  local r = {x0 = a.x0 / 100, x1 = a.x1 / 100, z0 = a.z0 / 100, z1 = a.z1 / 100,
    y0 = (t.y0 or -100000) / 100, y1 = (t.y1 or 100000) / 100}
  local bOk, sError = pcall(RegionSync.SendRepair, r, t.bPath, t.bFence, function(_sWhat)
    Report(t.tSlots, _sWhat)
  end)
  if not bOk then
    Log("repair failed: " .. tostring(sError))
  end
end
