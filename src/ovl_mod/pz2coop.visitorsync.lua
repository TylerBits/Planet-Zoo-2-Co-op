-- Park visitor mirror: around the friend's camera the guest sees the host's visitors (NPC-02). Host-authoritative.
--   roster  host -> guest, reliable 0x30 {k="crowd", n=serial, p=part, c=parts, t=visitors in the park, x=, z=, r= (the
--           area it covers, m), m= further areas {x, z, r} (several players), a=rows}; row = {handle, age, gender, key, x, y, z (cm), yaw (mrad)}. The handle is only a
--           label for the stream: the guest finds its own copy by key (the visitor's name, kept in the shared save), else
--           the nearest free visitor of that age and gender stands in.
--   poses   host -> guest, field v of the 0x31 k="mobs" packet (the DLL keeps only the newest 0x31 per 50 ms, so a second
--           packet would push out the animals); row = {handle, x, y, z (cm), yaw (mrad)}.
--   show    the pose is laid over the visitor's "Visuals" child (the engine never writes its local transform); its own
--           simulation goes on underneath. The walk / stand clip is set with blend time 0: with a blend the engine's own
--           clip wins (live probe). Local visitors inside the area that the host does not have there are hidden.
--   size    the guest's visitor cap follows the host's number of visitors.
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
local setmetatable = global.setmetatable
local require = global.require
local Vector3 = require("Vector3")
local Quaternion = require("Quaternion")
local TransformQ = require("TransformQ")
local Bridge = require("PZ2Coop.Bridge")
local Presence = require("PZ2Coop.Presence")

local VisitorSync = module(...)

local c_nEventPacket = 0x30
local c_nRosterInterval = 5.0
local c_nPartInterval = 0.2
local c_nRowsPerPart = 50
local c_nMaxParts = 8
local c_nMaxVisitors = 200
local c_nRowsPerTick = 40
local c_nIdleResend = 2.0
local c_nAreaM, c_nKeepM = 120.0, 150.0
local c_nNearM = 25.0
local c_nScanPerFrame = 300
local c_nWakeDur = 0.2
local c_nSwapCooldown = 0.5
-- A pool rebuild reads every visitor (13 ms for 1,129 in a Career zoo, live 2026-12-07); at 0.5 s it cost ~0.9 ms a
-- frame there. Stale spots only pick a less near stand-in: the body is drawn at the host's pose either way.
local c_nSwapPoolS = 5.0
local c_nSnapM = 8.0
local c_nAnimInterval = 0.5
local c_nMaxCrowd = 100000
local c_nWalkMps = 1.2
local c_nLogLimit = 100
local c_tAge = {[0] = "C", [1] = "T", [2] = "A"}

local s = {
  bInstalled = false,
  bTestGuest = false,
  bMirror = false,
  nClock = 0,
  nLogs = 0,
  nRosterTimer = c_nRosterInterval,
  nPartTimer = 0,
  nSerial = 0,
  nCursorClose = 0,
  nCursorFar = 0,
  tScan = nil, -- host: time-sliced crowd scan state
  tParts = {}, -- host: roster packets waiting to go out
  tNear = {}, -- host: visitors in the current roster, and as a set
  tNearClose = {}, -- host: visitors within c_nNearM (boosted update rate)
  tNearFar = {}, -- host: remaining synced visitors
  tNearSet = {},
  tSent = {}, -- host: handle -> {x, y, z, yaw, nTime} last streamed
  tRx = nil, -- guest: roster being received
  tSeen = {}, -- guest: handle -> visitor
  tBound = {}, -- guest: entity -> handle
  tHidden = {}, -- guest: entity -> true
  tSwapPool = nil, -- guest: cached unbound local visitors for shop-entry hot-swap
  nSwapPoolAt = -1,
  tCap = nil, -- guest: own {nCap, bUse} while the host's number applies
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("visitor sync: " .. _s)
  end
end

local Round = function(_n)
  return math.floor(_n + 0.5)
end

local IsNumber = function(_n, _nMin, _nMax)
  return type(_n) == "number" and _n == _n and _n >= _nMin and _n <= _nMax
end

local MaxVisitors = function()
  local tPrefs = Bridge.GetPrefs and Bridge.GetPrefs()
  local n = tPrefs and tonumber(tPrefs.visitor_cap)
  if n == nil then
    return c_nMaxVisitors
  end
  return math.max(0, math.min(c_nMaxVisitors, math.floor(n)))
end

local IsInt = function(_n, _nMin, _nMax)
  return IsNumber(_n, _nMin, _nMax) and _n == math.floor(_n)
end

local IsCm = function(_n)
  return IsNumber(_n, -1e7, 1e7)
end

local Array = function(_t)
  return setmetatable(_t or {}, api.json and api.json.GetArrayMetatable and api.json.GetArrayMetatable() or nil)
end

local World = function()
  return api.world.GetWorldAPIs()
end

-- Every visitor in the park. There is no list call: SelectAndEditComponent (Lua) keeps the type of every selectable entity
-- and its world API shows only methods, so one of them is borrowed to reach the table.
-- shortcut: walks all selectable entities (27,000 take 2 ms, every 5 s); keep an own list if huge zoos hitch.
local ListVisitors = function(_tWorld)
  local tOut = {}
  local bOk, sError = pcall(function()
    local Component = require("Components.UI.SelectAndEditComponent")
    local fnFind = Component.FindParentWithComponent
    local tSelf
    Component.FindParentWithComponent = function(self)
      tSelf = self
    end
    local bCall, sCall = pcall(function()
      _tWorld.SelectAndEditComponent:GetTypeOfEntity(-1)
    end)
    Component.FindParentWithComponent = fnFind
    if tSelf == nil then
      Log("no visitor list: " .. tostring(bCall) .. " " .. tostring(sCall))
      return
    end
    for nEnt, sType in pairs(tSelf.tEntities) do
      if sType == "Guest" then
        table.insert(tOut, nEnt)
      end
    end
  end)
  if not bOk then
    Log("visitor list error: " .. tostring(sError))
  end
  table.sort(tOut)
  return tOut
end

-- The visible body (nil when it is not loaded). _nKnown: the body found last frame, whose transform needs no new check
-- (one engine call less per shown visitor and frame).
local BodyOf = function(_tWorld, _nEnt, _nKnown)
  local bOk, nVis = pcall(_tWorld.guests.GetGuestVisualEntityID, _tWorld.guests, _nEnt)
  if not bOk or type(nVis) ~= "number" or nVis == 0 or (nVis ~= _nKnown and not _tWorld.transform:HasTransform(nVis)) then
    return nil
  end
  return nVis
end

local PoseOf = function(_tWorld, _nEnt)
  local tr = _tWorld.transform:CalculateWorldTransform(_nEnt)
  local p, f = tr:GetPos(), tr:GetF()
  return p:GetX(), p:GetY(), p:GetZ(), math.atan(f:GetX(), f:GetZ())
end

-- "[GuestName_Default:Forename=[GuestName_Forename_Male_01264]:Surname=[GuestName_Surname_00849]]" -> "Male_01264_00849"
local KeyOf = function(_tWorld, _nEnt)
  local bOk, sName = pcall(_tWorld.guests.GetGuestUIName, _tWorld.guests, _nEnt)
  if not bOk or type(sName) ~= "string" then
    return ""
  end
  local sFore, sSur = string.match(sName, "Forename_(%a+_%d+)%].-Surname_(%d+)")
  if sFore ~= nil then
    sName = sFore .. "_" .. sSur
  end
  return #sName <= 64 and sName or ""
end

-- {nEnt, nAge, nGender, sKey, x, y, z, yaw} or nil.
local Describe = function(_tWorld, _nEnt)
  local bOk, t = pcall(function()
    if BodyOf(_tWorld, _nEnt) == nil then
      return nil
    end
    local d = _tWorld.guests:GetGuestData(_nEnt)
    if c_tAge[d.nAge] == nil then
      return nil
    end
    local x, y, z, yaw = PoseOf(_tWorld, _nEnt)
    return {nEnt = _nEnt, nAge = d.nAge, nGender = d.nGender == 1 and 1 or 0, sKey = KeyOf(_tWorld, _nEnt), x = x, y = y,
      z = z, yaw = yaw}
  end)
  return bOk and t or nil
end

local RatingManager = function()
  local tScript = api.world.GetScript(api.world.GetActive())
  return tScript.tEnvironment:RequestInterface("Interfaces.IParkRatingManager")
end

-- ---- host ------------------------------------------------------------------------------------------------
-- The visitors around the given points {x, z}: nearest first, those already streamed kept a little longer so nobody
-- flickers at the edge. One cap for all points, a fair share each; a visitor near two points counts once. Returns them
-- and sets nRadius of each point: inside it the list is complete.
local BeginScan = function(_tWorld, _tPoints)
  local tLists = {}
  for i, c in ipairs(_tPoints) do
    tLists[i], c.nRadius = {}, c_nAreaM
  end
  return {tPoints = _tPoints, tLists = tLists, tIds = ListVisitors(_tWorld), nIdx = 1}
end

local ScanRange = function(_tWorld, _tScan, _nLimit)
  local tIds, tPoints, tLists = _tScan.tIds, _tScan.tPoints, _tScan.tLists
  local nEnd = math.min(#tIds, _tScan.nIdx + _nLimit - 1)
  for k = _tScan.nIdx, nEnd do
    local nEnt = tIds[k]
    local bOk, x, _, z = pcall(PoseOf, _tWorld, nEnt)
    for i, c in ipairs(bOk and tPoints or {}) do
      local d = math.sqrt((x - c.x) ^ 2 + (z - c.z) ^ 2)
      local nBonus = s.tNearSet[nEnt] and c_nKeepM - c_nAreaM or 0
      if d - nBonus <= c_nAreaM then
        table.insert(tLists[i], {nEnt = nEnt, d = d, nRank = d - nBonus})
      end
    end
  end
  _tScan.nIdx = nEnd + 1
  return _tScan.nIdx > #tIds
end

local FinishNear = function(_tWorld, _tPoints, _tLists)
  for _, tList in ipairs(_tLists) do
    table.sort(tList, function(p, q)
      if p.nRank ~= q.nRank then
        return p.nRank < q.nRank
      end
      return p.nEnt < q.nEnt
    end)
  end
  local tOut, tTaken, nAt = {}, {}, 0
  local bMore = true
  while bMore do
    bMore = false
    nAt = nAt + 1
    for i, tList in ipairs(_tLists) do
      local t = tList[nAt]
      if t ~= nil then
        bMore = true
        if tTaken[t.nEnt] == nil then
          local nCap = MaxVisitors()
          if #tOut < nCap then
            local tVisitor = Describe(_tWorld, t.nEnt)
            tTaken[t.nEnt] = tVisitor ~= nil
            if tVisitor ~= nil then
              tVisitor.bClose = t.d <= c_nNearM
              table.insert(tOut, tVisitor)
            end
          else
            _tPoints[i].nRadius = math.min(_tPoints[i].nRadius, t.d)
          end
        end
      end
    end
  end
  return tOut
end

local PackRoster = function(_tWorld, _tNear, _tPoints)
  local tAreas = nil
  for i = 2, #_tPoints do
    tAreas = tAreas or Array()
    table.insert(tAreas, Array({Round(_tPoints[i].x), Round(_tPoints[i].z), math.floor(_tPoints[i].nRadius)}))
  end
  local nRadius = _tPoints[1] and _tPoints[1].nRadius or 0
  s.tNear, s.tNearClose, s.tNearFar, s.tNearSet = {}, {}, {}, {}
  for _, t in ipairs(_tNear) do
    table.insert(s.tNear, t.nEnt)
    table.insert(t.bClose and s.tNearClose or s.tNearFar, t.nEnt)
    s.tNearSet[t.nEnt] = true
  end
  for h in pairs(s.tSent) do
    if not s.tNearSet[h] then
      s.tSent[h] = nil
    end
  end
  s.nSerial = s.nSerial + 1
  local nParts = math.max(1, math.ceil(#_tNear / c_nRowsPerPart))
  local nTotal = _tWorld.guests:GetNumGuests()
  local x0, z0 = _tPoints[1] and _tPoints[1].x or 0, _tPoints[1] and _tPoints[1].z or 0
  local tOut = {}
  for p = 1, nParts do
    local a = Array()
    for i = (p - 1) * c_nRowsPerPart + 1, math.min(#_tNear, p * c_nRowsPerPart) do
      local t = _tNear[i]
      table.insert(a, Array({t.nEnt, t.nAge, t.nGender, t.sKey, Round(t.x * 100), Round(t.y * 100), Round(t.z * 100),
        Round(t.yaw * 1000)}))
    end
    table.insert(tOut, {k = "crowd", n = s.nSerial, p = p, c = nParts, t = nTotal, x = Round(x0), z = Round(z0),
      r = math.floor(nRadius), m = tAreas, a = a})
  end
  return tOut
end

-- Roster packets for the visitors around a point (nil: only the number of visitors) and the further points {x, z}.
VisitorSync.BuildRoster = function(_x, _z, _tMore)
  local tWorld = World()
  local tPoints = {}
  if _x ~= nil then
    tPoints[1] = {x = _x, z = _z}
    for _, c in ipairs(_tMore or {}) do
      table.insert(tPoints, {x = c.x, z = c.z})
    end
  end
  local tScan = BeginScan(tWorld, tPoints)
  ScanRange(tWorld, tScan, math.max(1, #tScan.tIds))
  return PackRoster(tWorld, FinishNear(tWorld, tPoints, tScan.tLists), tPoints)
end

local FillRows = function(_tWorld, _tList, _sCursorKey, _a, _nLimit, _tPicked)
  local nTotal = #_tList
  if nTotal == 0 or #_a >= _nLimit then
    return
  end
  local nFrom = s[_sCursorKey] or 0
  for i = 1, nTotal do
    local nAt = (nFrom + i - 1) % nTotal + 1
    local h = _tList[nAt]
    if not _tPicked[h] then
      local bOk, x, y, z, yaw = pcall(PoseOf, _tWorld, h)
      if bOk then
        local tLast = s.tSent[h]
        local bTurned = tLast ~= nil and math.abs((tLast.yaw - yaw + math.pi) % (2 * math.pi) - math.pi) > 0.1
        if tLast == nil or math.abs(tLast.x - x) + math.abs(tLast.y - y) + math.abs(tLast.z - z) > 0.05 or bTurned or
          s.nClock - tLast.nTime >= c_nIdleResend then
          s.tSent[h] = {x = x, y = y, z = z, yaw = yaw, nTime = s.nClock}
          _tPicked[h] = true
          table.insert(_a, Array({h, Round(x * 100), Round(y * 100), Round(z * 100), Round(yaw * 1000)}))
          if #_a >= _nLimit then
            s[_sCursorKey] = nAt -- round robin, so a crowded place still updates everybody in turn
            break
          end
        end
      end
    end
  end
end

-- MobSync puts these into its pose packet (nil: nothing to send).
VisitorSync.TakeRows = function()
  if #s.tNear == 0 then
    return nil
  end
  local tWorld = World()
  local a, tPicked = Array(), {}
  local nClose, nFar = #s.tNearClose, #s.tNearFar
  if nClose == 0 then
    FillRows(tWorld, s.tNearFar, "nCursorFar", a, c_nRowsPerTick, tPicked)
  elseif nFar == 0 then
    FillRows(tWorld, s.tNearClose, "nCursorClose", a, c_nRowsPerTick, tPicked)
  else
    -- 1.5x priority weight for visitors within c_nNearM while guaranteeing outer visitors never starve.
    local nCloseBudget = math.min(nClose, math.max(10, math.min(28,
      math.ceil(c_nRowsPerTick * (nClose * 1.5) / (nClose * 1.5 + nFar)))))
    FillRows(tWorld, s.tNearClose, "nCursorClose", a, nCloseBudget, tPicked)
    FillRows(tWorld, s.tNearFar, "nCursorFar", a, c_nRowsPerTick, tPicked)
    if #a < c_nRowsPerTick then
      FillRows(tWorld, s.tNearClose, "nCursorClose", a, c_nRowsPerTick, tPicked)
      FillRows(tWorld, s.tNearFar, "nCursorFar", a, c_nRowsPerTick, tPicked)
    end
  end
  return #a > 0 and a or nil
end

local HostUpdate = function(_nDt)
  s.nRosterTimer = s.nRosterTimer + _nDt
  s.nPartTimer = s.nPartTimer + _nDt
  if #s.tParts > 0 then
    if s.nPartTimer >= c_nPartInterval and not Bridge.IsApplying() then
      s.nPartTimer = 0
      Bridge.SendPacket(c_nEventPacket, nil, table.remove(s.tParts, 1))
    end
  elseif s.tScan ~= nil then
    local tWorld = World()
    if ScanRange(tWorld, s.tScan, c_nScanPerFrame) then
      s.tParts = PackRoster(tWorld, FinishNear(tWorld, s.tScan.tPoints, s.tScan.tLists), s.tScan.tPoints)
      s.tScan = nil
    end
  elseif s.nRosterTimer >= c_nRosterInterval then
    s.nRosterTimer = 0
    local tPoints = {}
    for nSlot in pairs(Bridge.GetPlayers and Bridge.GetPlayers() or {}) do
      local t = nSlot > 0 and Presence.GetFriendPose(nSlot) or nil
      if t ~= nil and (t.x or t.px) ~= nil then
        table.insert(tPoints, {nSlot = nSlot, x = t.x or t.px, z = t.z or t.pz})
      end
    end
    if #tPoints == 0 then
      local t = Presence.GetFriendPose()
      tPoints[1] = t and {nSlot = 0, x = t.x or t.px, z = t.z or t.pz} or nil
    end
    table.sort(tPoints, function(p, q) return p.nSlot < q.nSlot end)
    local tWorld = World()
    local tScan = BeginScan(tWorld, tPoints)
    if ScanRange(tWorld, tScan, c_nScanPerFrame) then
      s.tParts = PackRoster(tWorld, FinishNear(tWorld, tPoints, tScan.tLists), tPoints)
    else
      s.tScan = tScan
    end
  end
end

-- ---- guest: bodies ---------------------------------------------------------------------------------------
local SetHidden = function(_nEnt, _bHidden)
  if (s.tHidden[_nEnt] == true) ~= _bHidden then
    s.tHidden[_nEnt] = _bHidden or nil
    local guests = World().guests
    pcall(guests.SetPeepHidden, guests, _nEnt, _bHidden)
  end
end

-- The engine sets its own clip only when the visitor's activity changes, so ours is repeated twice a second.
local SetClip = function(_m, _nVis, _bMoving, _nSpeed)
  local nRate = _bMoving and math.max(0.6, math.min(1.6, Round(_nSpeed / c_nWalkMps * 5) / 5)) or 1.0
  local sClip = _bMoving and _m.sWalk or _m.sStand
  if sClip ~= _m.sClip or nRate ~= _m.nRate or s.nClock >= _m.nAnimAt then
    api.animationcontrol.SetBaseAnimation(_nVis, sClip, nRate, false, 0.0, true)
    if sClip == _m.sClip and nRate ~= _m.nRate then
      api.animationcontrol.SetPlaybackRate(_nVis, nRate)
    end
    _m.sClip, _m.nRate, _m.nAnimAt = sClip, nRate, s.nClock + c_nAnimInterval
  end
end

-- Gives the local visitor back to its own simulation.
local Release = function(_m, _bEntityGone)
  local nEnt, nVis = _m.nEnt, _m.nVis
  if nEnt == nil then
    return
  end
  s.tBound[nEnt] = nil
  if not _bEntityGone and nVis ~= nil then
    pcall(function()
      local tWorld = World()
      if BodyOf(tWorld, nEnt) == nVis then
        tWorld.transform:SetTransform(nVis, _m.trLocal)
        _m.nAnimAt = 0
        SetClip(_m, nVis, _m.nSimSpeed > 0.3, _m.nSimSpeed)
      end
    end)
  end
  _m.nEnt, _m.nVis, _m.trLocal, _m.tSim = nil, nil, nil, nil
end

local Stop = function(_bEntitiesGone)
  for _, m in pairs(s.tSeen) do
    Release(m, _bEntitiesGone)
  end
  if not _bEntitiesGone then
    for nEnt in pairs(s.tHidden) do
      SetHidden(nEnt, false)
    end
    if s.tCap ~= nil then
      pcall(function()
        RatingManager():SetGuestCap(s.tCap.nCap, s.tCap.bUse)
      end)
    end
  end
  if s.bMirror then
    Log("mirror off")
  end
  s.tSeen, s.tBound, s.tHidden, s.tRx, s.tCap, s.bMirror = {}, {}, {}, nil, nil, false
  s.tSwapPool, s.nSwapPoolAt = nil, -1
end

local IsGuest = function()
  return s.bTestGuest or (Bridge.GetRole() == "client" and Bridge.IsPeerConnected())
end

local ApplyCap = function(_nTotal)
  local tManager = RatingManager()
  if tManager == nil then
    return
  end
  if s.tCap == nil then
    local nCap, bUse = tManager:GetGuestCap()
    s.tCap = {nCap = nCap, bUse = bUse == true}
  end
  tManager:SetGuestCap(math.max(1, _nTotal), true)
end

-- ---- guest: receive --------------------------------------------------------------------------------------
local Bind = function(_m, _tLocal)
  Release(_m, false)
  _m.nEnt = _tLocal.nEnt
  _m.sPrefix = c_tAge[_m.nAge] .. (_m.nGender == 1 and "F" or "M")
  _m.sWalk, _m.sStand = _m.sPrefix .. "$WalkBase", _m.sPrefix .. "$StandBaseIdle01" -- built once, not every frame
  _m.sClip, _m.nRate, _m.nAnimAt, _m.nSimSpeed = nil, nil, 0, 0
  s.tBound[_tLocal.nEnt] = _m.h
end

local SetTarget = function(_m, _x, _y, _z, _nYaw)
  local x0, y0, z0, yaw0 = _m.x or _x, _m.y or _y, _m.z or _z, _m.yaw or _nYaw
  local d = math.sqrt((_x - x0) ^ 2 + (_y - y0) ^ 2 + (_z - z0) ^ 2)
  if d > c_nSnapM then
    x0, y0, z0, yaw0, d = _x, _y, _z, _nYaw, 0
  end
  local nTurn = (_nYaw - yaw0 + math.pi) % (2 * math.pi) - math.pi
  local nDt = _m.nAt ~= nil and (s.nClock - _m.nAt) or c_nWakeDur
  local bWasMoving = _m.nSpeed ~= nil and _m.nSpeed > 0.15 and nDt < (_m.nDur or c_nWakeDur) + 0.6
  _m.tFrom, _m.tTo = {x0, y0, z0, yaw0}, {_x, _y, _z, yaw0 + nTurn}
  -- Waking after being idle: do not stretch the first step over a full 1.0 s idle gap.
  if not bWasMoving and nDt > c_nWakeDur then
    _m.nDur = c_nWakeDur
  else
    _m.nDur = math.max(0.1, math.min(1.0, nDt))
  end
  _m.nAt = s.nClock
  _m.nSpeed = d / _m.nDur
  _m.trShow = nil
end

local ApplyRoster = function(_rx)
  local tWorld = World()
  local tByEnt, tByKey, tLocals = {}, {}, {}
  for _, nEnt in ipairs(ListVisitors(tWorld)) do
    local t = Describe(tWorld, nEnt)
    if t ~= nil then
      table.insert(tLocals, t)
      tByEnt[nEnt] = t
      local sIdx = t.nAge .. "|" .. t.nGender .. "|" .. t.sKey
      if t.sKey ~= "" and tByKey[sIdx] == nil then
        tByKey[sIdx] = t
      end
    end
  end
  local tNow = {}
  for _, r in ipairs(_rx.tRows) do
    tNow[r[1]] = true
  end
  for h, m in pairs(s.tSeen) do
    if m.nEnt ~= nil and tByEnt[m.nEnt] == nil then
      Release(m, true) -- left the park here
    end
    if not tNow[h] then
      Release(m, false)
      s.tSeen[h] = nil
    end
  end
  for nEnt in pairs(s.tHidden) do
    if tByEnt[nEnt] == nil then
      s.tHidden[nEnt] = nil
    end
  end
  local tTaken = {}
  for _, r in ipairs(_rx.tRows) do
    local m = s.tSeen[r[1]]
    if m == nil then
      m = {h = r[1], nAge = r[2], nGender = r[3]}
      s.tSeen[m.h] = m
      SetTarget(m, r[5] / 100, r[6] / 100, r[7] / 100, r[8] / 1000)
    end
    local tSame = r[4] ~= "" and tByKey[m.nAge .. "|" .. m.nGender .. "|" .. r[4]] or nil
    if tSame ~= nil and not tTaken[tSame.nEnt] then
      tTaken[tSame.nEnt] = true
      if m.nEnt ~= tSame.nEnt then
        local tOther = s.tSeen[s.tBound[tSame.nEnt] or 0]
        if tOther ~= nil then
          Release(tOther, false) -- was only standing in for somebody else
        end
        Bind(m, tSame)
      end
    end
  end
  for _, r in ipairs(_rx.tRows) do
    local m = s.tSeen[r[1]]
    if m.nEnt == nil then
      local tBest, nBest
      for _, t in ipairs(tLocals) do
        if s.tBound[t.nEnt] == nil and t.nAge == m.nAge and t.nGender == m.nGender then
          local d = (t.x - m.tTo[1]) ^ 2 + (t.z - m.tTo[3]) ^ 2
          if nBest == nil or d < nBest then
            tBest, nBest = t, d
          end
        end
      end
      if tBest ~= nil then
        Bind(m, tBest)
      end
    end
  end
  for _, t in ipairs(tLocals) do
    local bIn = (t.x - _rx.x) ^ 2 + (t.z - _rx.z) ^ 2 < _rx.r ^ 2
    for _, c in ipairs(_rx.m) do
      bIn = bIn or (t.x - c[1]) ^ 2 + (t.z - c[2]) ^ 2 < c[3] ^ 2
    end
    SetHidden(t.nEnt, s.tBound[t.nEnt] == nil and bIn)
  end
  ApplyCap(_rx.t)
end

local IsRow = function(_r)
  return type(_r) == "table" and IsInt(_r[1], 1, 1e15) and IsInt(_r[2], 0, 2) and IsInt(_r[3], 0, 1) and
    type(_r[4]) == "string" and #_r[4] <= 64 and IsCm(_r[5]) and IsCm(_r[6]) and IsCm(_r[7]) and IsNumber(_r[8], -1e4, 1e4)
end

local OnRoster = function(_d)
  if not (IsInt(_d.n, 1, 1e15) and IsInt(_d.c, 1, c_nMaxParts) and IsInt(_d.p, 1, _d.c) and IsInt(_d.t, 0, c_nMaxCrowd) and
    IsNumber(_d.x, -1e5, 1e5) and IsNumber(_d.z, -1e5, 1e5) and IsNumber(_d.r, 0, c_nKeepM)) or type(_d.a) ~= "table" or
    #_d.a > c_nRowsPerPart then
    Log("malformed roster dropped")
    return
  end
  if s.tRx == nil or s.tRx.n ~= _d.n or s.tRx.c ~= _d.c then
    s.tRx = {n = _d.n, c = _d.c, t = _d.t, x = _d.x, z = _d.z, r = _d.r, m = {}, nGot = 0, tSeen = {}, tRows = {}}
  end
  local rx = s.tRx
  if #rx.m == 0 and type(_d.m) == "table" then
    for i = 1, math.min(#_d.m, 9) do
      local c = _d.m[i]
      if type(c) == "table" and IsNumber(c[1], -1e5, 1e5) and IsNumber(c[2], -1e5, 1e5) and IsNumber(c[3], 0, c_nKeepM) then
        table.insert(rx.m, c)
      end
    end
  end
  if rx.tSeen[_d.p] then
    return
  end
  rx.tSeen[_d.p] = true
  rx.nGot = rx.nGot + 1
  for _, r in ipairs(_d.a) do
    if IsRow(r) then
      table.insert(rx.tRows, r)
    else
      rx.bBad = true
    end
  end
  if rx.nGot < rx.c then
    return
  end
  s.tRx = nil
  if rx.bBad then
    Log("roster with bad rows ignored") -- a dropped row would hide a visitor the host has
    return
  end
  if not s.bMirror then
    s.bMirror = true
    Log("mirror on")
  end
  local bOk, sError = pcall(ApplyRoster, rx)
  if not bOk then
    Log("roster error: " .. tostring(sError))
  end
end

-- Field v of a pose packet (called by MobSync).
VisitorSync.OnRows = function(_a)
  local nCap = MaxVisitors()
  if nCap <= 0 or not s.bMirror or not IsGuest() or type(_a) ~= "table" then
    return
  end
  for i = 1, math.min(#_a, nCap) do
    local r = _a[i]
    local m = type(r) == "table" and IsInt(r[1], 1, 1e15) and s.tSeen[r[1]] or nil
    if m ~= nil and IsCm(r[2]) and IsCm(r[3]) and IsCm(r[4]) and IsNumber(r[5], -1e4, 1e4) then
      SetTarget(m, r[2] / 100, r[3] / 100, r[4] / 100, r[5] / 1000)
    end
  end
end

-- When a bound local visitor enters a shop/toilet (visual disappears), swap to another free local of the same age/gender.
local TryHotSwap = function(_tWorld, _m)
  if s.nClock < (_m.nSwapAt or 0) then
    return nil
  end
  _m.nSwapAt = s.nClock + c_nSwapCooldown
  if s.tSwapPool == nil or s.nClock - s.nSwapPoolAt >= c_nSwapPoolS then
    local tPool = {}
    for _, nEnt in ipairs(ListVisitors(_tWorld)) do
      if s.tBound[nEnt] == nil then
        -- Only what the pick below reads (no name or heading: Describe costs twice as much); a body is checked at the pick.
        local bOk, t = pcall(function()
          local d = _tWorld.guests:GetGuestData(nEnt)
          if c_tAge[d.nAge] == nil then
            return nil
          end
          local p = _tWorld.transform:CalculateWorldTransform(nEnt):GetPos()
          return {nEnt = nEnt, nAge = d.nAge, nGender = d.nGender == 1 and 1 or 0, x = p:GetX(), z = p:GetZ()}
        end)
        if bOk and t ~= nil then
          table.insert(tPool, t)
        end
      end
    end
    s.tSwapPool, s.nSwapPoolAt = tPool, s.nClock
  end
  local tBest, nBest
  for _, t in ipairs(s.tSwapPool) do
    if s.tBound[t.nEnt] == nil and t.nAge == _m.nAge and t.nGender == _m.nGender and BodyOf(_tWorld, t.nEnt) ~= nil then
      local d = (t.x - _m.tTo[1]) ^ 2 + (t.z - _m.tTo[3]) ^ 2
      if nBest == nil or d < nBest then
        tBest, nBest = t, d
      end
    end
  end
  if tBest == nil then
    return nil
  end
  Release(_m, true)
  SetHidden(tBest.nEnt, false)
  Bind(_m, tBest)
  return BodyOf(_tWorld, _m.nEnt)
end

-- ---- guest: per frame ------------------------------------------------------------------------------------
local Step = function(_tWorld, _m)
  if _m.trShow == nil then -- kept once the target is reached: most visitors stand
    local k = math.min(1, (s.nClock - _m.nAt) / _m.nDur)
    local f, t = _m.tFrom, _m.tTo
    _m.x, _m.y, _m.z = f[1] + (t[1] - f[1]) * k, f[2] + (t[2] - f[2]) * k, f[3] + (t[3] - f[3]) * k
    _m.yaw = f[4] + (t[4] - f[4]) * k
    local q = Quaternion.FromYawPitchRoll(Vector3:new(_m.yaw, 0, 0))
    _m.trShow = TransformQ.FromOrPos(q, Vector3:new(_m.x, _m.y, _m.z))
    _m.bReached = k == 1
  end
  local trShow = _m.trShow
  if not _m.bReached then
    _m.trShow = nil
  end
  local nVis = _m.nEnt ~= nil and BodyOf(_tWorld, _m.nEnt, _m.nVis) or nil
  if nVis == nil then
    _m.nVis = nil
    if _m.nEnt ~= nil then
      nVis = TryHotSwap(_tWorld, _m)
    end
    if nVis == nil then
      return
    end
  end
  local transform = _tWorld.transform
  if _m.nVis ~= nVis then
    _m.nVis, _m.trLocal, _m.nAnimAt = nVis, transform:GetTransform(nVis), 0 -- put back on release
  end
  local trBody = transform:CalculateWorldTransform(_m.nEnt)
  if _m.tSim == nil or s.nClock - _m.tSim.nAt >= c_nAnimInterval then
    local p = trBody:GetPos()
    if _m.tSim ~= nil then
      _m.nSimSpeed = math.sqrt((p:GetX() - _m.tSim.x) ^ 2 + (p:GetZ() - _m.tSim.z) ^ 2) / (s.nClock - _m.tSim.nAt)
    end
    _m.tSim = {x = p:GetX(), z = p:GetZ(), nAt = s.nClock}
  end
  transform:SetTransform(nVis, trBody:ToLocal(trShow))
  SetClip(_m, nVis, _m.nSpeed > 0.15 and s.nClock - _m.nAt < _m.nDur + 0.6, _m.nSpeed)
end

-- ---- module API ------------------------------------------------------------------------------------------
VisitorSync.Install = function()
  s.bInstalled = true
  s.nRosterTimer = c_nRosterInterval
  s.tScan, s.tSwapPool, s.nSwapPoolAt = nil, nil, -1
  s.tParts, s.tNear, s.tNearClose, s.tNearFar, s.tNearSet, s.tSent = {}, {}, {}, {}, {}, {}
end

VisitorSync.Uninstall = function()
  Stop(false)
  s.bInstalled, s.bTestGuest = false, false
end

-- A park was (re)loaded: the old entities are gone.
VisitorSync.ResetSnapshot = function()
  Stop(true)
  s.nRosterTimer = c_nRosterInterval
  s.tScan, s.tSwapPool, s.nSwapPoolAt = nil, nil, -1
  s.tParts, s.tNear, s.tNearClose, s.tNearFar, s.tNearSet, s.tSent = {}, {}, {}, {}, {}, {}
end

VisitorSync.Update = function(_nDt)
  if not s.bInstalled then
    return
  end
  s.nClock = s.nClock + _nDt
  if IsGuest() then
    if MaxVisitors() <= 0 then
      if s.bMirror then
        Stop(false)
      end
      return
    end
    if s.bMirror then
      local tWorld = World()
      for h, m in pairs(s.tSeen) do
        local bOk, sError = pcall(Step, tWorld, m)
        if not bOk then
          Log("step error " .. tostring(h) .. ": " .. tostring(sError))
          Release(m, false)
        end
      end
    end
    return
  end
  if s.bMirror then
    Stop(false)
  end
  if Bridge.GetRole() == "host" and Bridge.IsPeerConnected() and not Bridge.IsLoopback() then
    HostUpdate(_nDt)
  else
    s.tScan = nil
    s.tParts, s.tNear, s.tNearClose, s.tNearFar, s.tNearSet = {}, {}, {}, {}, {}
  end
end

VisitorSync.OnPacket = function(_tMsg)
  local d = _tMsg.tData
  if _tMsg.nType ~= c_nEventPacket or type(d) ~= "table" or d.k ~= "crowd" then
    return false
  end
  if s.bInstalled and IsGuest() and MaxVisitors() > 0 then
    OnRoster(d)
  end
  return true
end

-- Autotest only: play the guest without a host.
VisitorSync.SetTestGuest = function(_bOn)
  s.bTestGuest = _bOn == true
  if not s.bTestGuest then
    Stop(false)
  end
end

-- Autotest only.
VisitorSync.ListVisitors = function()
  return ListVisitors(World())
end

VisitorSync.GetEntity = function(_h)
  return s.tSeen[_h] and s.tSeen[_h].nEnt or nil
end

-- The entity that shows the host's pose (nil until it is shown).
VisitorSync.GetShown = function(_h)
  return s.tSeen[_h] and s.tSeen[_h].nVis or nil
end

VisitorSync.IsActive = function()
  return s.bMirror == true
end

VisitorSync.IsHidden = function(_nEnt)
  return s.tHidden[_nEnt] == true
end

-- Returns mirrored world (x, y, z, yaw) for a bound local guest entity, or nil if unbound/unmirrored.
VisitorSync.GetMirroredPose = function(_nEnt)
  local h = s.tBound[_nEnt]
  local m = h ~= nil and s.tSeen[h] or nil
  if m == nil or m.x == nil then
    return nil
  end
  return m.x, m.y, m.z, m.yaw
end

VisitorSync.GetStats = function()
  local t = {nSeen = 0, nBound = 0, nShown = 0, nHidden = 0}
  for _, m in pairs(s.tSeen) do
    t.nSeen = t.nSeen + 1
    t.nBound = t.nBound + (m.nEnt ~= nil and 1 or 0)
    t.nShown = t.nShown + (m.nVis ~= nil and 1 or 0)
  end
  for _ in pairs(s.tHidden) do
    t.nHidden = t.nHidden + 1
  end
  return t
end
