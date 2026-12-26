-- Staff & habitat animal mirror: the guest shows the host's animals and staff (ANI-03, NPC-01). Host-authoritative.
--   roster  host -> guest, reliable 0x30 {k="roster", n=serial, p=part, c=parts, a=rows}; row = {handle, kind (1 animal,
--           2 staff), key (animal GUID / staff name), species / staff type, animal SyncUUID, x, y, z (cm), gender, age,
--           hx, hy, hz (habitat anchor, cm)}. The handle is only a label for the stream: the guest finds its own copy by
--           key (GUIDs and names come with the shared save), else the nearest unmatched one of that species / type.
--   poses   host -> guest, unreliable 0x31 {k="mobs", a=rows}; row = {handle, x, y, z (cm), forward xyz, up xyz (x1000),
--           inside a staff building / transport crate (1/0)}. One packet per 0.1 s: the DLL keeps only the newest 0x31 per 50 ms, so the
--           park visitors travel in the same packet (field v, PZ2Coop.VisitorSync).
--   animals keep their own AI. The host pose is laid over the visual entity every frame (the engine rewrites it from the
--           simulation every frame, so this never reaches the simulation) and navigationrequests:TravelTo makes the body
--           walk along underneath, which gives the right gait.
--   staff   keep their AI and jobs too; the pose is laid over their "Visuals" child (the engine never writes its local
--           transform), with the walk or stand animation picked through the StaffState variable. Never TravelTo: a
--           staff member's own transform is relative to the path chunk it walks on (live: thrown hundreds of metres).
--           Never SetStaffMemberSuspended either: that is the picked-up state, drawn dangling 2 m in the air.
--   quiet   births, deaths and fights are the host's, so the guest's own are switched off with the vanilla park
--           settings (Helpers.ParkSettingsData) and given back on leaving.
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
local setmetatable = global.setmetatable
local require = global.require
local Vector3 = require("Vector3")
local Quaternion = require("Quaternion")
local TransformQ = require("TransformQ")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local StaffSync = require("PZ2Coop.StaffSync")
local AnimalSync = require("PZ2Coop.AnimalSync")
local VisitorSync = require("PZ2Coop.VisitorSync")
local bHasPhysicsSync, PhysicsSync = pcall(require, "PZ2Coop.PhysicsSync")
if not bHasPhysicsSync then
  PhysicsSync = nil
end
local bHasPresence, Presence = pcall(require, "PZ2Coop.Presence")
if not bHasPresence then
  Presence = nil
end

local MobSync = module(...)

local c_nEventPacket, c_nPosePacket = 0x30, 0x31
local c_nAnimal, c_nStaff = 1, 2
local c_nPoseInterval = 0.1
local c_nRowsPerPacket = 24
local c_nIdleResend = 2.0
local c_nCacheInterval = 1.0
local c_nTierNearM, c_nTierMidM = 40.0, 100.0
local c_tTierInterval = {0.0, 0.3, 0.8}
local c_tTierBudget = {18, 4, 2}
local c_nWakeDur = 0.2
local c_nRosterInterval = 5.0
local c_nRosterPartInterval = 0.2
local c_nRosterRowsPerPart = 60
local c_nMaxParts = 64
local c_nSteerInterval = 0.7
local c_nRefreshInterval = 1.0
local c_nSnapM = 8.0
local c_nReorderM = 1.0
local c_nStatusTravelling = 1 -- navigationrequests:GetNavigationStatus (live probe)
local c_nMissingAfter, c_nExtraAfter = 8.0, 20.0
local c_nCreateRetry, c_nMaxCreates = 30.0, 3
local c_nHideDepthM = 50.0
local c_nUnboxAfter, c_nUnboxRetry = 3.0, 5.0
local c_nLogLimit = 200

-- Guest-side values of vanilla park settings while mirroring (name -> value for that setting's own fnApply).
local c_tQuiet = {
  {"EnableDeath", false},
  {"EnableAgeDeath", false},
  {"EnableFights", false},
  {"EnableInfection", false},
  {"EnableHostileInteractions", false},
  {"EnableInjury", false},
  {"EnableEscapes", false},
  {"EnableStaffChoosingToQuit", false},
}

local s = {
  bInstalled = false,
  bTestGuest = false,
  bMirror = false,
  bQuiet = false,
  nClock = 0,
  nLogs = 0,
  nPoseTimer = 0,
  nCacheTimer = c_nCacheInterval,
  nRosterTimer = c_nRosterInterval,
  nPartTimer = 0,
  nSerial = 0,
  tTiers = {{}, {}, {}}, -- host: cached {nKind, nEnt} per distance tier
  tCursors = {0, 0, 0}, -- host: round-robin cursor per tier
  tParts = {}, -- host: roster packets waiting to go out
  tSent = {}, -- host: handle -> {x, y, z, ..., nTime} last streamed
  tRx = nil, -- guest: {n, c, nGot, tSeen = {}, tRows}
  tMobs = {}, -- guest: handle -> mob
  tBound = {}, -- guest: entity -> handle
  tMissing = {}, -- guest: handle -> {nSince, nRosters, nCreates, nNext}
  tExtra = {}, -- guest: entity -> {nSince, nRosters}
  nRefreshTimer = 0,
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("mob sync: " .. _s)
  end
end

local Round = function(_n)
  return math.floor(_n + 0.5)
end

local IsFinite = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

local IsHandle = function(_n)
  return type(_n) == "number" and _n == math.floor(_n) and _n > 0 and _n < 1e15
end

local IsText = function(_v, _nMax)
  return type(_v) == "string" and #_v <= _nMax and string.find(_v, "[%c]") == nil
end

local Array = function()
  return setmetatable({}, api.json and api.json.GetArrayMetatable and api.json.GetArrayMetatable() or nil)
end

local World = function()
  return api.world.GetWorldAPIs()
end

local VecXYZ = function(_v)
  return _v:GetX(), _v:GetY(), _v:GetZ()
end

-- The entity that is seen moving: an animal's own entity keeps a stale position, its visual entity walks.
local BodyOf = function(_tWorld, _nKind, _nEnt)
  local nBody = _nEnt
  if _nKind == c_nAnimal then
    local bOk, nVis = pcall(_tWorld.animals.GetAnimalVisual, _tWorld.animals, _nEnt)
    nBody = bOk and nVis or nil
  end
  if nBody == nil then
    return nil
  end
  local bOk, bHas = pcall(_tWorld.transform.HasTransform, _tWorld.transform, nBody)
  return bOk and bHas == true and nBody or nil
end

-- In its transport crate? The crate is then the visual entity, and it has no navigation (checked first: cheap).
-- animals:IsAnimalBoxed alone is safe in Career zoos (67,044 live calls, 2026-12-14, docs/BUGS.md).
local IsCrated = function(_tWorld, _nEnt, _nBody)
  return _tWorld.navigationrequests:HasNavigationRequests(_nBody) ~= true and
    _tWorld.animals:IsAnimalBoxed(_nEnt) == true
end

local PosOf = function(_tWorld, _nBody)
  local bOk, x, y, z = pcall(function()
    return VecXYZ(_tWorld.transform:CalculateWorldTransform(_nBody):GetPos())
  end)
  if bOk and IsFinite(x) and IsFinite(y) and IsFinite(z) and (x ~= 0 or y ~= 0 or z ~= 0) then
    return x, y, z
  end
  return nil
end

local ListAnimals = function(_tWorld)
  local bOk, t = pcall(function()
    local dh = _tWorld.animalsDataHelpers
    return dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)
  end)
  return bOk and type(t) == "table" and t or {}
end

local ListStaff = function(_tWorld)
  local tOut = {}
  local bOk, t = pcall(function() return _tWorld.staff:GetAllStaffEntities() end)
  for _, nEnt in ipairs(bOk and type(t) == "table" and t or {}) do
    -- Known = placed (no cursor ghosts); a fired one is walking out and belongs to nobody any more.
    local bPreview = StaffSync.IsPreviewOrSpawning ~= nil and StaffSync.IsPreviewOrSpawning(nEnt)
    local bF, bFired = pcall(_tWorld.staff.WasStaffMemberFired, _tWorld.staff, nEnt)
    if StaffSync.IsKnown(nEnt) and not bPreview and not (bF and bFired == true) then
      table.insert(tOut, nEnt)
    end
  end
  return tOut
end

local StaffName = function(_tWorld, _nEnt)
  local bOk, sName = pcall(_tWorld.staff.GetStaffRawName, _tWorld.staff, _nEnt)
  return bOk and IsText(sName, 64) and sName or ""
end

local AnimalGuid = function(_tWorld, _nEnt)
  local bOk, sGuid = pcall(_tWorld.animals.EntityIDToAnimalGUID, _tWorld.animals, _nEnt)
  return bOk and IsText(sGuid, 64) and sGuid or ""
end

local AnimalSpecies = function(_tWorld, _nEnt)
  local bOk, sSp = pcall(_tWorld.animals.GetSpecies, _tWorld.animals, _nEnt)
  return bOk and IsText(sSp, 64) and sSp or nil
end

-- ---- host ------------------------------------------------------------------------------------------------
MobSync.BuildRoster = function()
  local tWorld = World()
  local tRows = Array()
  for _, nEnt in ipairs(ListAnimals(tWorld)) do
    local sSp = AnimalSpecies(tWorld, nEnt)
    if sSp ~= nil and AnimalSync.IsTracked(nEnt) then
      local nBody = BodyOf(tWorld, c_nAnimal, nEnt)
      local x, y, z
      if nBody ~= nil then
        x, y, z = PosOf(tWorld, nBody)
      end
      local g, age, hx, hy, hz = AnimalSync.Describe(nEnt)
      local tRow = Array()
      for i, v in ipairs({nEnt, c_nAnimal, AnimalGuid(tWorld, nEnt), sSp, AnimalSync.GetSyncId(nEnt) or "", Round((x or 0) * 100),
        Round((y or 0) * 100), Round((z or 0) * 100), g, age, hx or 0, hy or 0, hz or 0}) do
        tRow[i] = v
      end
      table.insert(tRows, tRow)
    end
  end
  for _, nEnt in ipairs(ListStaff(tWorld)) do
    local sType = StaffSync.GetType(nEnt)
    local x, y, z = PosOf(tWorld, nEnt)
    if sType ~= nil and x ~= nil then
      local tRow = Array()
      for i, v in ipairs({nEnt, c_nStaff, StaffName(tWorld, nEnt), sType, "", Round(x * 100), Round(y * 100), Round(z * 100), 0, 0,
        0, 0, 0}) do
        tRow[i] = v
      end
      table.insert(tRows, tRow)
    end
  end
  return tRows
end

-- Splits a roster into packets that fit the Lua <-> DLL ring.
MobSync.PackRoster = function(_tRows)
  s.nSerial = s.nSerial + 1
  local nParts = math.max(1, math.ceil(#_tRows / c_nRosterRowsPerPart))
  local tOut = {}
  for p = 1, nParts do
    local a = Array()
    for i = (p - 1) * c_nRosterRowsPerPart + 1, math.min(#_tRows, p * c_nRosterRowsPerPart) do
      table.insert(a, _tRows[i])
    end
    table.insert(tOut, {k = "roster", n = s.nSerial, p = p, c = nParts, a = a})
  end
  return tOut
end

local BuildRow = function(_tWorld, _nKind, _nEnt)
  if _nKind == c_nStaff then
    local bOkFired, bFired = pcall(_tWorld.staff.WasStaffMemberFired, _tWorld.staff, _nEnt)
    if bOkFired and bFired == true then
      return nil
    end
  end
  local nBody = BodyOf(_tWorld, _nKind, _nEnt)
  if nBody == nil then
    return nil
  end
  local bOk, tRow = pcall(function()
    local tr = _tWorld.transform:CalculateWorldTransform(nBody)
    local x, y, z = VecXYZ(tr:GetPos())
    if x == 0 and y == 0 and z == 0 then
      return nil -- no body in the world (fish shoals)
    end
    local fx, fy, fz = VecXYZ(tr:GetF())
    if _nKind == c_nStaff then
      -- Staff walk upright on paths: yaw alone is enough (6 numbers instead of 11).
      local nYaw = Round(math.atan(fx, fz) * 1000)
      local nIn = _tWorld.staff:IsAtStaffBuilding(_nEnt) == true and 1 or 0
      local t = Array()
      for i, v in ipairs({_nEnt, Round(x * 100), Round(y * 100), Round(z * 100), nYaw, nIn}) do
        t[i] = v
      end
      return t
    end
    local ux, uy, uz = VecXYZ(tr:GetU())
    local t = Array()
    for i, v in ipairs({_nEnt, Round(x * 100), Round(y * 100), Round(z * 100), Round(fx * 1000), Round(fy * 1000),
      Round(fz * 1000), Round(ux * 1000), Round(uy * 1000), Round(uz * 1000),
      IsCrated(_tWorld, _nEnt, nBody) and 1 or 0}) do
      t[i] = v
    end
    return t
  end)
  return bOk and tRow or nil
end

MobSync.BuildRows = function()
  local tWorld = World()
  local tRows = {}
  for _, nEnt in ipairs(ListAnimals(tWorld)) do
    local r = BuildRow(tWorld, c_nAnimal, nEnt)
    if r ~= nil then
      table.insert(tRows, r)
    end
  end
  for _, nEnt in ipairs(ListStaff(tWorld)) do
    local r = BuildRow(tWorld, c_nStaff, nEnt)
    if r ~= nil then
      table.insert(tRows, r)
    end
  end
  return tRows
end

local PresencePoints = function()
  if Presence == nil or Presence.GetFriendPose == nil then
    return {}
  end
  local tPoints = {}
  for nSlot in pairs(Bridge.GetPlayers and Bridge.GetPlayers() or {}) do
    local t = nSlot > 0 and Presence.GetFriendPose(nSlot) or nil
    if t ~= nil and (t.x or t.px) ~= nil then
      table.insert(tPoints, {x = t.x or t.px, z = t.z or t.pz})
    end
  end
  if #tPoints == 0 then
    local t = Presence.GetFriendPose()
    if t ~= nil and (t.x or t.px) ~= nil then
      tPoints[1] = {x = t.x or t.px, z = t.z or t.pz}
    end
  end
  return tPoints
end

-- Cache entity lists and distance tiers once a second so 0.1 s pose ticks only transform rows they actually send.
local RefreshHostCache = function(_tWorld)
  local tPoints = PresencePoints()
  local bHasPoints = #tPoints > 0
  local nNear2, nMid2 = c_nTierNearM ^ 2, c_nTierMidM ^ 2
  local tTiers, tAlive = {{}, {}, {}}, {}
  local Add = function(_nKind, _nEnt)
    local nTier = 1
    if bHasPoints then
      local nBody = BodyOf(_tWorld, _nKind, _nEnt)
      if nBody == nil then
        return
      end
      local x, _, z = PosOf(_tWorld, nBody)
      if x == nil then
        return
      end
      local nBest
      for _, c in ipairs(tPoints) do
        local d2 = (x - c.x) ^ 2 + (z - c.z) ^ 2
        if nBest == nil or d2 < nBest then
          nBest = d2
        end
      end
      if nBest > nMid2 then
        nTier = 3
      elseif nBest > nNear2 then
        nTier = 2
      end
    end
    tAlive[_nEnt] = true
    table.insert(tTiers[nTier], {nKind = _nKind, nEnt = _nEnt})
  end
  for _, nEnt in ipairs(ListAnimals(_tWorld)) do
    Add(c_nAnimal, nEnt)
  end
  for _, nEnt in ipairs(ListStaff(_tWorld)) do
    Add(c_nStaff, nEnt)
  end
  s.tTiers = tTiers
  for h in pairs(s.tSent) do
    if not tAlive[h] then
      s.tSent[h] = nil
    end
  end
end

local RowChanged = function(_tLast, _r)
  if _tLast == nil then
    return true
  end
  if math.abs(_tLast.x - _r[2]) + math.abs(_tLast.y - _r[3]) + math.abs(_tLast.z - _r[4]) > 3 then
    return true
  end
  if #_r == 6 then
    local nTurn = (_r[5] - (_tLast.yaw or 0) + 3142) % 6283 - 3142
    return _tLast.nIn ~= _r[6] or math.abs(nTurn) > 60
  end
  return _tLast.nIn ~= _r[11] or math.abs((_tLast.fx or 0) - _r[5]) + math.abs((_tLast.fz or 0) - _r[7]) > 60
end

local RememberRow = function(_r)
  if #_r == 6 then
    s.tSent[_r[1]] = {x = _r[2], y = _r[3], z = _r[4], yaw = _r[5], nIn = _r[6], nTime = s.nClock}
  else
    s.tSent[_r[1]] = {x = _r[2], y = _r[3], z = _r[4], fx = _r[5], fz = _r[7], nIn = _r[11], nTime = s.nClock}
  end
end

local FillTier = function(_tWorld, _nTier, _a, _nLimit, _tPicked)
  local tList = s.tTiers[_nTier]
  local nTotal = #tList
  if nTotal == 0 or #_a >= _nLimit then
    return
  end
  local nInterval = c_tTierInterval[_nTier]
  local nCursor = s.tCursors[_nTier] or 0
  for i = 1, nTotal do
    if #_a >= _nLimit then
      break
    end
    local nAt = (nCursor + i - 1) % nTotal + 1
    local e = tList[nAt]
    if not _tPicked[e.nEnt] then
      local tLast = s.tSent[e.nEnt]
      local bDue = tLast == nil or s.nClock - tLast.nTime + 0.005 >= nInterval
      if bDue then
        local r = BuildRow(_tWorld, e.nKind, e.nEnt)
        if r ~= nil and (RowChanged(tLast, r) or s.nClock - tLast.nTime >= c_nIdleResend) then
          RememberRow(r)
          _tPicked[e.nEnt] = true
          table.insert(_a, r)
          if #_a >= _nLimit then
            s.tCursors[_nTier] = nAt
            break
          end
        end
      end
    end
  end
end

local HostUpdate = function(_nDt)
  s.nCacheTimer = s.nCacheTimer + _nDt
  s.nPoseTimer = s.nPoseTimer + _nDt
  if s.nPoseTimer >= c_nPoseInterval then
    s.nPoseTimer = 0
    local tWorld = World()
    if s.nCacheTimer + 0.005 >= c_nCacheInterval then
      s.nCacheTimer = 0
      RefreshHostCache(tWorld)
    end
    local a, tPicked = Array(), {}
    -- Pass 1: soft budget per tier (18 near, 4 mid, 2 far) so far mobs never starve.
    for nTier = 1, 3 do
      FillTier(tWorld, nTier, a, math.min(c_nRowsPerPacket, #a + c_tTierBudget[nTier]), tPicked)
    end
    -- Pass 2: use any leftover slots in priority order (near -> mid -> far).
    if #a < c_nRowsPerPacket then
      for nTier = 1, 3 do
        FillTier(tWorld, nTier, a, c_nRowsPerPacket, tPicked)
      end
    end
    local v = VisitorSync.TakeRows()
    local p = PhysicsSync ~= nil and PhysicsSync.TakeRows() or nil
    if #a > 0 or v ~= nil or p ~= nil then
      Bridge.SendPacket(c_nPosePacket, nil, {k = "mobs", a = a, v = v, p = p})
    end
  end
  s.nRosterTimer = s.nRosterTimer + _nDt
  s.nPartTimer = s.nPartTimer + _nDt
  if #s.tParts > 0 then
    if s.nPartTimer >= c_nRosterPartInterval and not Bridge.IsApplying() then
      s.nPartTimer = 0
      Bridge.SendPacket(c_nEventPacket, nil, table.remove(s.tParts, 1))
    end
  elseif s.nRosterTimer >= c_nRosterInterval and StaffSync.IsSeeded() and AnimalSync.IsSeeded() then
    s.nRosterTimer = 0
    s.tParts = MobSync.PackRoster(MobSync.BuildRoster())
  end
end

-- ---- guest: quiet simulation -----------------------------------------------------------------------------
local ApplySetting = function(_PS, _sName, _v)
  local tData = _PS.GetSettingDataFromID(_PS.tSettings[_sName])
  if tData ~= nil and tData.fnApply ~= nil then
    tData.fnApply(World(), nil, _v)
  end
end

local SetQuiet = function(_bOn)
  if s.bQuiet == _bOn then
    return
  end
  s.bQuiet = _bOn
  local nFailed = 0
  local bOk, sError = pcall(function()
    local PS = require("Helpers.ParkSettingsData")
    local tWorld = World()
    if _bOn then
      for _, t in ipairs(c_tQuiet) do
        if not pcall(ApplySetting, PS, t[1], t[2]) then
          nFailed = nFailed + 1
        end
      end
      tWorld.animals:SetDisableMating(true)
      tWorld.exhibits:SetDisableMating(true)
      return
    end
    local worldScript = api.world.GetScript(api.world.GetActive())
    local tEnv = worldScript and worldScript.tEnvironment
    if tEnv == nil then
      return -- park already shut down (environment Shutdown): its settings go with it
    end
    local scenario = tEnv:RequestInterface("Interfaces.IScenarioManager")
    local Value = function(_sName, _default)
      local bV, v = pcall(function() return scenario:GetScenarioSetting(PS.tSettings[_sName]) end)
      if bV and v ~= nil then
        return v
      end
      return _default
    end
    for _, t in ipairs(c_tQuiet) do
      if not pcall(ApplySetting, PS, t[1], Value(t[1], true)) then
        nFailed = nFailed + 1
      end
    end
    -- EnableAging owns the mating switches.
    ApplySetting(PS, "EnableAging", Value("EnableAging", true))
  end)
  Log("guest simulation of births, deaths and fights " .. (_bOn and "off" or "back on") .. " (failed=" .. nFailed ..
    (bOk and "" or " error=" .. tostring(sError)) .. ")")
end

-- ---- guest: binding --------------------------------------------------------------------------------------
local Nav = function(_fn)
  local bOk, v = pcall(_fn, World().navigationrequests)
  return bOk and v or nil
end

-- What is seen of it here: an animal's visual entity, a staff member's "Visuals" child (or nil).
local ShownOf = function(_tWorld, _m)
  if _m.nKind == c_nAnimal then
    return BodyOf(_tWorld, c_nAnimal, _m.nEnt)
  end
  local bOk, nVis = pcall(api.entity.FindEntityByName, "Visuals", _m.nEnt)
  if not bOk or type(nVis) ~= "number" or nVis == 0 then
    return nil
  end
  return BodyOf(_tWorld, c_nStaff, nVis)
end

-- Mod history for crash logs and bug reports (Bridge.Trace).
local Trace = function(...)
  if Bridge ~= nil and Bridge.Trace ~= nil then
    Bridge.Trace(string.format(...))
  end
end

local Unbind = function(_m)
  if _m.nEnt == nil then
    return
  end
  Trace("mob h=%s unbind ent=%s vis=%s", tostring(_m.h), tostring(_m.nEnt), tostring(_m.nVis))
  if s.tBound[_m.nEnt] == _m.h then
    s.tBound[_m.nEnt] = nil
  end
  _m.nEnt, _m.tSim, _m.sPace, _m.trLocal, _m.nVis, _m.tOrder = nil, nil, nil, nil, nil, nil
end

local ReleaseMob = function(_m)
  if _m.nEnt ~= nil then
    local tWorld = World()
    local nBody = ShownOf(tWorld, _m)
    if nBody ~= nil and _m.sPace ~= nil then
      Nav(function(nv) nv:ResetDesiredLocomotionState(nBody) end)
    end
    if nBody ~= nil and nBody == _m.nVis and _m.trLocal ~= nil then
      pcall(tWorld.transform.SetTransform, tWorld.transform, nBody, _m.trLocal)
    end
  end
  Unbind(_m)
end

local Stop = function(_bEntitiesGone)
  for _, m in pairs(s.tMobs) do
    if _bEntitiesGone then
      Unbind(m)
    else
      ReleaseMob(m)
    end
  end
  s.tMobs, s.tBound, s.tMissing, s.tExtra, s.tRx = {}, {}, {}, {}, nil
  if s.bMirror then
    s.bMirror = false
    AnimalSync.SetGuestMirror(false)
    Log("mirror off")
  end
  SetQuiet(false)
end

local IsGuest = function()
  return s.bTestGuest or (Bridge.GetRole() == "client" and Bridge.IsPeerConnected())
end

-- This park's unmatched animals and staff, indexed by key.
local LocalIndex = function(_tWorld)
  local tAll, tByKey = {}, {}
  local Add = function(_nKind, _nEnt, _sKey, _sSpecies)
    if s.tBound[_nEnt] ~= nil then
      return
    end
    local nBody = BodyOf(_tWorld, _nKind, _nEnt)
    local x, y, z
    if nBody ~= nil then
      x, y, z = PosOf(_tWorld, nBody)
    end
    local t = {nKind = _nKind, nEnt = _nEnt, sSpecies = _sSpecies, x = x or 0, y = y or 0, z = z or 0}
    table.insert(tAll, t)
    if _sKey ~= "" then
      local sIdx = _nKind .. "|" .. _sSpecies .. "|" .. _sKey
      tByKey[sIdx] = tByKey[sIdx] or t
    end
  end
  for _, nEnt in ipairs(ListAnimals(_tWorld)) do
    local sSp = AnimalSpecies(_tWorld, nEnt)
    if sSp ~= nil then
      Add(c_nAnimal, nEnt, AnimalGuid(_tWorld, nEnt), sSp)
    end
  end
  for _, nEnt in ipairs(ListStaff(_tWorld)) do
    local sType = StaffSync.GetType(nEnt)
    if sType ~= nil then
      Add(c_nStaff, nEnt, StaffName(_tWorld, nEnt), sType)
    end
  end
  return tAll, tByKey
end

local Bind = function(_tRow, _tLocal)
  local h = _tRow[1]
  local m = s.tMobs[h]
  if m == nil then
    m = {h = h}
    s.tMobs[h] = m
  end
  m.nKind, m.sSpecies, m.nEnt = _tRow[2], _tRow[4], _tLocal.nEnt
  m.nSteer = (h % 7) * 0.1
  Trace("mob h=%s bind %s ent=%s", tostring(h), tostring(_tRow[4]), tostring(_tLocal.nEnt))
  s.tBound[_tLocal.nEnt] = h
  _tLocal.bUsed = true
  s.tMissing[h] = nil
  s.tExtra[_tLocal.nEnt] = nil
  if m.nKind == c_nAnimal and _tRow[5] ~= "" then
    AnimalSync.BindSyncId(m.nEnt, _tRow[5])
  end
end

local CreateMissing = function(_tRow, _t)
  _t.nCreates = _t.nCreates + 1
  _t.nNext = s.nClock + c_nCreateRetry
  BuildSync.Count("mob created")
  Log(string.format("host has %s %s that is missing here: creating it", _tRow[2] == c_nAnimal and "animal" or "staff",
    _tRow[4]))
  if _tRow[2] == c_nAnimal then
    local bHab = _tRow[11] ~= 0 or _tRow[12] ~= 0 or _tRow[13] ~= 0
    AnimalSync.OnPacket({sKind = "packet", nType = c_nEventPacket, tData = {k = "animal", op = "add", s = _tRow[4],
      id = _tRow[5] ~= "" and _tRow[5] or nil, g = _tRow[9], age = _tRow[10], x = _tRow[6], y = _tRow[7], z = _tRow[8],
      hx = bHab and _tRow[11] or nil, hy = bHab and _tRow[12] or nil, hz = bHab and _tRow[13] or nil}})
  else
    StaffSync.OnPacket({sKind = "packet", nType = c_nEventPacket, tData = {k = "staff", op = "hire", t = _tRow[4],
      x = _tRow[6], y = _tRow[7], z = _tRow[8]}})
  end
end

local ApplyRoster = function(_tRows)
  local tWorld = World()
  if not s.bMirror then
    s.bMirror = true
    AnimalSync.SetGuestMirror(true)
    SetQuiet(true)
    Log("mirror on: host has " .. #_tRows .. " animals and staff")
  end
  local tOnHost = {}
  for _, tRow in ipairs(_tRows) do
    tOnHost[tRow[1]] = true
  end
  for h, m in pairs(s.tMobs) do
    if not tOnHost[h] then
      ReleaseMob(m)
      s.tMobs[h] = nil
    end
  end
  for h in pairs(s.tMissing) do
    if not tOnHost[h] then
      s.tMissing[h] = nil
    end
  end
  local tAll, tByKey = LocalIndex(tWorld)
  local tOpen = {}
  for _, tRow in ipairs(_tRows) do
    local m = s.tMobs[tRow[1]]
    if m == nil or m.nEnt == nil then
      local t = tRow[3] ~= "" and tByKey[tRow[2] .. "|" .. tRow[4] .. "|" .. tRow[3]] or nil
      if t ~= nil and not t.bUsed then
        Bind(tRow, t)
      else
        table.insert(tOpen, tRow)
      end
    end
  end
  for _, tRow in ipairs(tOpen) do
    local tBest, nBestD2 = nil, math.huge
    for _, t in ipairs(tAll) do
      if not t.bUsed and t.nKind == tRow[2] and t.sSpecies == tRow[4] then
        local d2 = (t.x - tRow[6] / 100) ^ 2 + (t.y - tRow[7] / 100) ^ 2 + (t.z - tRow[8] / 100) ^ 2
        if t.nKind == c_nAnimal and AnimalSync.Describe(t.nEnt) ~= tRow[9] then
          d2 = d2 + 1e8 -- another sex only when there is nothing else
        end
        if d2 < nBestD2 then
          tBest, nBestD2 = t, d2
        end
      end
    end
    if tBest ~= nil then
      Bind(tRow, tBest)
    else
      local t = s.tMissing[tRow[1]]
      if t == nil then
        t = {nSince = s.nClock, nCreates = 0, nNext = 0, sSpecies = tRow[4]}
        s.tMissing[tRow[1]] = t
      end
      if s.nClock - t.nSince >= c_nMissingAfter and t.nCreates < c_nMaxCreates and s.nClock >= t.nNext then
        CreateMissing(tRow, t)
      end
    end
  end
  -- Mine alone: not on the host. Never an animal still being delivered or just sent (the host needs time to add it).
  local tStill = {}
  for _, t in ipairs(tAll) do
    local bMayGo = t.nKind == c_nStaff and not StaffSync.IsRecentLocal(t.nEnt) or
      t.nKind == c_nAnimal and AnimalSync.IsTracked(t.nEnt) and not AnimalSync.IsRecentLocal(t.nEnt)
    if not t.bUsed and bMayGo then
      local e = s.tExtra[t.nEnt] or {nSince = s.nClock, nRosters = 0}
      e.nRosters = e.nRosters + 1
      tStill[t.nEnt] = e
      if e.nRosters >= 4 and s.nClock - e.nSince >= c_nExtraAfter then
        e.nSince, e.nRosters = s.nClock, 0
        BuildSync.Count("mob removed")
        Log("only the guest has " .. t.sSpecies .. " " .. tostring(t.nEnt) .. ": removing it")
        if t.nKind == c_nAnimal then
          AnimalSync.RemoveLocal(t.nEnt)
        else
          StaffSync.RemoveLocal(t.nEnt)
        end
      end
    end
  end
  s.tExtra = tStill
end

-- A row from the wire as a clean array, or nil (trust boundary).
local CleanRosterRow = function(_r)
  if type(_r) ~= "table" or not IsHandle(_r[1]) or (_r[2] ~= c_nAnimal and _r[2] ~= c_nStaff) or not IsText(_r[3], 64) or
    not IsText(_r[4], 64) or string.match(_r[4], "^[%w_]+$") == nil or not IsText(_r[5], 64) then
    return nil
  end
  for i = 6, 13 do
    if not IsFinite(_r[i]) then
      return nil
    end
  end
  return _r
end

local OnRoster = function(_d)
  if not (IsHandle(_d.n) and IsHandle(_d.p) and IsHandle(_d.c)) or _d.c > c_nMaxParts or _d.p > _d.c or
    type(_d.a) ~= "table" or #_d.a > c_nRosterRowsPerPart then
    Log("malformed roster dropped")
    return
  end
  if s.tRx == nil or s.tRx.n ~= _d.n or s.tRx.c ~= _d.c then
    s.tRx = {n = _d.n, c = _d.c, nGot = 0, tSeen = {}, tRows = {}}
  end
  local rx = s.tRx
  if rx.tSeen[_d.p] then
    return
  end
  rx.tSeen[_d.p] = true
  rx.nGot = rx.nGot + 1
  for _, r in ipairs(_d.a) do
    local tRow = CleanRosterRow(r)
    if tRow == nil then
      rx.bBad = true
    else
      table.insert(rx.tRows, tRow)
    end
  end
  if rx.nGot < rx.c then
    return
  end
  s.tRx = nil
  -- Never reconcile from a roster with holes: a dropped row would read as "the host no longer has it".
  if rx.bBad then
    Log("roster with bad rows ignored")
  elseif StaffSync.IsSeeded() and AnimalSync.IsSeeded() then
    ApplyRoster(rx.tRows)
  end
end

local OnPoses = function(_d)
  if type(_d.a) ~= "table" then
    return
  end
  for i = 1, math.min(#_d.a, c_nRowsPerPacket * 4) do
    local r = _d.a[i]
    local m = type(r) == "table" and IsHandle(r[1]) and s.tMobs[r[1]] or nil
    local nLen = m ~= nil and #r or 0
    local tTo, bInside
    if nLen == 6 then
      local bOk = IsFinite(r[2]) and IsFinite(r[3]) and IsFinite(r[4]) and IsFinite(r[5]) and IsFinite(r[6]) and
        math.abs(r[5]) <= 1e4
      if bOk then
        local nYaw = r[5] / 1000
        tTo = {r[2] / 100, r[3] / 100, r[4] / 100, math.sin(nYaw), 0, math.cos(nYaw), 0, 1, 0}
        bInside = r[6] == 1
      end
    elseif nLen == 11 then
      local bOk = true
      for j = 2, 11 do
        bOk = bOk and IsFinite(r[j])
      end
      if bOk then
        tTo = {r[2] / 100, r[3] / 100, r[4] / 100, r[5] / 1000, r[6] / 1000, r[7] / 1000, r[8] / 1000, r[9] / 1000,
          r[10] / 1000}
        bInside = r[11] == 1
      end
    end
    if tTo ~= nil then
      local tFrom = m.tCur or tTo
      local d = math.sqrt((tTo[1] - tFrom[1]) ^ 2 + (tTo[2] - tFrom[2]) ^ 2 + (tTo[3] - tFrom[3]) ^ 2)
      if d > c_nSnapM then
        tFrom = tTo
      end
      local nDt = m.nAt ~= nil and (s.nClock - m.nAt) or c_nWakeDur
      local bWasMoving = m.bMoving == true and nDt < (m.nDur or c_nWakeDur) + 0.6
      m.tFrom, m.tTo = tFrom, tTo
      -- Waking after being idle: do not stretch the first step over a full 1.0 s idle gap.
      if not bWasMoving and nDt > c_nWakeDur then
        m.nDur = c_nWakeDur
      else
        m.nDur = math.max(0.1, math.min(1.0, nDt))
      end
      m.nAt = s.nClock
      m.nSpeed = d > c_nSnapM and 0 or d / m.nDur
      m.bInside = bInside
    end
  end
end

-- ---- guest: per frame ------------------------------------------------------------------------------------
local Interpolate = function(_m)
  local k = math.min(1, (s.nClock - _m.nAt) / _m.nDur)
  local t = {}
  for i = 1, 9 do
    t[i] = _m.tFrom[i] + (_m.tTo[i] - _m.tFrom[i]) * k
  end
  -- Turning right round, the blend passes through zero length (the pose was skipped for a frame: a visible flicker).
  if t[4] ^ 2 + t[5] ^ 2 + t[6] ^ 2 < 0.05 or t[7] ^ 2 + t[8] ^ 2 + t[9] ^ 2 < 0.05 then
    for i = 4, 9 do
      t[i] = _m.tTo[i]
    end
  end
  _m.tCur = t
  _m.bMoving = _m.nSpeed > 0.15 and s.nClock - _m.nAt < _m.nDur + 0.6
  return t
end

local PoseQ = function(_t)
  local f, u = Vector3:new(_t[4], _t[5], _t[6]), Vector3:new(_t[7], _t[8], _t[9])
  if _t[4] ^ 2 + _t[5] ^ 2 + _t[6] ^ 2 < 0.01 or _t[7] ^ 2 + _t[8] ^ 2 + _t[9] ^ 2 < 0.01 then
    return nil
  end
  return Quaternion.FromFU(f, u)
end

local NavFilters = function(_tWorld)
  local nw = _tWorld.navigationworld
  return nw:GetNavigationModeFilter("Default"), nw:GetAreaCostsFilterID("Default")
end

-- Walk order to just ahead of where the host's copy is going, so the body does not stop at every wire step.
local TravelAhead = function(_tWorld, _m, _nBody)
  local tTo = _m.tTo
  local nLead = _m.bMoving and math.min(3.0, _m.nSpeed * 2) or 0
  local dx, dz = tTo[1] - _m.tFrom[1], tTo[3] - _m.tFrom[3]
  local nLen = math.sqrt(dx * dx + dz * dz)
  if nLen > 0.01 then
    dx, dz = dx / nLen * nLead, dz / nLen * nLead
  else
    dx, dz = 0, 0
  end
  local x, z = tTo[1] + dx, tTo[3] + dz
  -- Every new order starts the gait again, so one that still leads there is left running.
  local nv = _tWorld.navigationrequests
  if _m.tOrder ~= nil and (x - _m.tOrder[1]) ^ 2 + (z - _m.tOrder[2]) ^ 2 < c_nReorderM ^ 2 and
    nv:GetNavigationStatus(_nBody) == c_nStatusTravelling then
    return
  end
  _m.tOrder = {x, z}
  local nMode, nCost = NavFilters(_tWorld)
  nv:TravelTo(_nBody, Vector3:new(x, tTo[2], z), false, nMode, nCost)
end

-- ANI-07: the host's animal is out and the copy here still sits in its crate: open it, as the vanilla Unbox button does.
-- Never while a keeper has a transport job for it.
local StepCrated = function(_tWorld, _m)
  _m.nCratedAt = _m.nCratedAt or s.nClock
  if _m.bInside or s.nClock < (_m.nUnboxAt or _m.nCratedAt + c_nUnboxAfter) then
    return
  end
  _m.nUnboxAt = s.nClock + c_nUnboxRetry
  local animals = _tWorld.animals
  local tJob = animals:GetAnimalTransportData(_m.nEnt)
  if not (tJob ~= nil and tJob.bHasTransportJob) and animals:IsAnimalUnboxableByPlayer(_m.nEnt) and
    animals:ClaimBoxing(_m.nEnt) then
    animals:UnboxAnimal(_m.nEnt)
    Log("the host's " .. tostring(_m.sSpecies) .. " is out of its crate: opening the one here")
  end
end

local StepAnimal = function(_tWorld, _m, _nDt)
  local nBody = BodyOf(_tWorld, c_nAnimal, _m.nEnt)
  if nBody == nil then
    _m.tSim = nil
    return
  end
  local x, y, z = PosOf(_tWorld, nBody)
  if x == nil then
    return
  end
  local nv = _tWorld.navigationrequests
  local bCrated = IsCrated(_tWorld, _m.nEnt, nBody)
  if bCrated or _m.bInside then
    -- Crated here or on the host: never lay the pose over it, a moved crate flies about and cannot be opened.
    _m.tSim = nil
    if bCrated then
      StepCrated(_tWorld, _m)
    elseif _m.bOrdered then
      nv:CancelTravelTo(nBody)
    end
    _m.bOrdered = false
    return
  end
  _m.nCratedAt, _m.nUnboxAt = nil, nil
  -- Read before our write: the engine puts the simulated position back every frame.
  _m.tSim = {x, y, z}
  local t = _m.tCur
  local q = PoseQ(t)
  if q ~= nil then
    -- A world pose, but SetTransform is parent-relative and some visuals are parented (live: an aardvark).
    local transform = _tWorld.transform
    local trPose = TransformQ.FromOrPos(q, Vector3:new(t[1], t[2], t[3]))
    local nParent = transform:GetParent(nBody)
    if nParent ~= nil and nParent ~= nBody then
      trPose = transform:CalculateWorldTransform(nParent):ToLocal(trPose)
    end
    transform:SetTransform(nBody, trPose)
  end
  _m.nSteer = _m.nSteer - _nDt
  if _m.nSteer > 0 then
    return
  end
  _m.nSteer = c_nSteerInterval
  if not nv:HasNavigationRequests(nBody) then
    return
  end
  local d = math.sqrt((x - _m.tTo[1]) ^ 2 + (y - _m.tTo[2]) ^ 2 + (z - _m.tTo[3]) ^ 2)
  if _m.bMoving or d > 1.5 then
    local sPace = (_m.nSpeed > 2.5 or d > 6.0) and "Fast" or "Normal"
    if sPace ~= _m.sPace then
      _m.sPace = sPace
      nv:SetDesiredLocomotionState(nBody, sPace)
    end
    TravelAhead(_tWorld, _m, nBody)
    _m.bOrdered = true
  elseif _m.bOrdered then
    _m.bOrdered = false
    nv:CancelTravelTo(nBody) -- the host's copy stopped
  end
end

local StepStaff = function(_tWorld, _m)
  local nVis = ShownOf(_tWorld, _m)
  local q = PoseQ(_m.tCur)
  if nVis == nil or q == nil then
    _m.nVis = nil
    return
  end
  local transform = _tWorld.transform
  if _m.nVis ~= nVis then
    Trace("mob h=%s staff ent=%s body %s -> %s", tostring(_m.h), tostring(_m.nEnt), tostring(_m.nVis), tostring(nVis))
    _m.nVis, _m.trLocal = nVis, transform:GetTransform(nVis) -- put back on release
  end
  local t = _m.tCur
  -- Inside a building on the host: kept out of sight below it.
  local vPos = Vector3:new(t[1], t[2] - (_m.bInside and c_nHideDepthM or 0), t[3])
  transform:SetTransform(nVis, transform:CalculateWorldTransform(_m.nEnt):ToLocal(TransformQ.FromOrPos(q, vPos)))
  -- Only these two values: others (e.g. Action) need matching variables and crashed the game.
  -- By number (staffstate.enumnamer: 0 Normal, 1 InCrowd). SetEnumVariable finds the enum by name on every call, and
  -- that lookup races with the engine: every frame for every staff member, it crashed guests (CRS-05, +0x25B64EE).
  -- A body can be without its graph for a moment: it still follows, only the animation waits.
  local mg = _tWorld.motiongraph
  local bOk, sError = pcall(mg.SetVariable, mg, nVis, "StaffState", _m.bMoving and 1 or 0)
  if not bOk and not _m.bNoGraph then
    Log("no walk animation for " .. tostring(_m.sSpecies) .. " " .. tostring(_m.h) .. ": " .. tostring(sError))
  end
  _m.bNoGraph = not bOk
end

-- Once a second: drop copies that are gone.
local Refresh = function(_tWorld)
  local tHere = {}
  for _, nEnt in ipairs(ListAnimals(_tWorld)) do
    tHere[nEnt] = true
  end
  for _, nEnt in ipairs(ListStaff(_tWorld)) do
    tHere[nEnt] = true
  end
  for _, m in pairs(s.tMobs) do
    if m.nEnt ~= nil and not tHere[m.nEnt] then
      local bStaffLeft = m.nKind == c_nStaff and m.nVis ~= nil and
        pcall(_tWorld.staff.WasStaffMemberFired, _tWorld.staff, m.nEnt)
      if bStaffLeft then
        ReleaseMob(m) -- fired: let it walk out as itself
      else
        Unbind(m)
      end
    end
  end
end

local GuestUpdate = function(_nDt)
  local tWorld = World()
  s.nRefreshTimer = s.nRefreshTimer + _nDt
  if s.nRefreshTimer >= c_nRefreshInterval then
    s.nRefreshTimer = 0
    Refresh(tWorld)
  end
  local bHeld = BuildSync.GetTool() == "StaffMovement" -- the player may hold one on the cursor
  for h, m in pairs(s.tMobs) do
    if m.nEnt ~= nil and m.tTo ~= nil then
      local bOk, sError = pcall(function()
        Interpolate(m)
        if m.nKind == c_nAnimal then
          StepAnimal(tWorld, m, _nDt)
        elseif not bHeld then
          StepStaff(tWorld, m)
        end
      end)
      if not bOk then
        Log("step error " .. tostring(m.sSpecies) .. " " .. tostring(h) .. ": " .. tostring(sError))
        ReleaseMob(m)
      end
    end
  end
end

-- ---- module API ------------------------------------------------------------------------------------------
MobSync.Install = function()
  s.bInstalled = true
  -- A staff member stands elsewhere in each player's own simulation, so fires are addressed by the host's handle.
  StaffSync.SetHandles(MobSync.GetEntity, MobSync.GetHandle)
  s.nRosterTimer = c_nRosterInterval
  s.nCacheTimer = c_nCacheInterval
  s.tTiers, s.tCursors = {{}, {}, {}}, {0, 0, 0}
  s.tParts, s.tSent = {}, {}
end

MobSync.Uninstall = function()
  Stop(false)
  s.bInstalled, s.bTestGuest = false, false
end

-- A park was (re)loaded: the old entities are gone.
MobSync.ResetSnapshot = function()
  Stop(true)
  s.nRosterTimer = c_nRosterInterval
  s.nCacheTimer = c_nCacheInterval
  s.tTiers, s.tCursors = {{}, {}, {}}, {0, 0, 0}
  s.tParts, s.tSent = {}, {}
end

local IsMobSyncEnabled = function()
  if s.bTestGuest then
    return true
  end
  local tPrefs = Bridge.GetPrefs and Bridge.GetPrefs()
  return tPrefs == nil or tPrefs.mob_sync ~= false
end

MobSync.Update = function(_nDt)
  if not s.bInstalled then
    return
  end
  s.nClock = s.nClock + _nDt
  if IsGuest() then
    if not IsMobSyncEnabled() then
      if s.bMirror or s.bQuiet then
        Stop(false)
      end
      return
    end
    if s.bMirror then
      GuestUpdate(_nDt)
    end
    return
  end
  if s.bMirror or s.bQuiet then
    Stop(false)
  end
  if Bridge.GetRole() == "host" and Bridge.IsPeerConnected() and not Bridge.IsLoopback() then
    HostUpdate(_nDt)
  end
end

MobSync.OnPacket = function(_tMsg)
  local d = _tMsg.tData
  if type(d) ~= "table" then
    return false
  end
  if _tMsg.nType == c_nEventPacket and d.k == "roster" then
    if IsGuest() and IsMobSyncEnabled() then
      OnRoster(d)
    end
    return true
  end
  if _tMsg.nType == c_nPosePacket and d.k == "mobs" then
    if IsGuest() and s.bMirror and IsMobSyncEnabled() then
      OnPoses(d)
    end
    VisitorSync.OnRows(d.v)
    if PhysicsSync ~= nil and d.p ~= nil then
      PhysicsSync.OnRows(d.p)
    end
    return true
  end
  return false
end

-- Autotest only: play the guest without a host.
MobSync.SetTestGuest = function(_bOn)
  s.bTestGuest = _bOn == true
  if not s.bTestGuest then
    Stop(false)
  end
end

MobSync.GetEntity = function(_h)
  return s.tMobs[_h] and s.tMobs[_h].nEnt or nil
end

MobSync.GetKind = function(_h)
  return s.tMobs[_h] and s.tMobs[_h].nKind or nil
end

-- The entity that shows the host's pose (nil until it is shown).
MobSync.GetShown = function(_h)
  local m = s.tMobs[_h]
  return m ~= nil and m.nEnt ~= nil and ShownOf(World(), m) or nil
end

MobSync.IsPuppet = function(_h)
  return s.tMobs[_h] ~= nil and s.tMobs[_h].nEnt ~= nil and s.tMobs[_h].nVis ~= nil
end

-- Host handle of a local staff member / animal (nil when not matched).
MobSync.GetHandle = function(_nEnt)
  return s.tBound[_nEnt]
end

MobSync.IsActive = function()
  return s.bMirror == true
end

-- Returns mirrored world (x, y, z, yaw) for a bound local staff entity, or nil if unbound/non-staff.
MobSync.GetMirroredStaffPose = function(_nEnt)
  local h = s.tBound[_nEnt]
  local m = h ~= nil and s.tMobs[h] or nil
  if m == nil or m.nKind ~= c_nStaff or m.tCur == nil then
    return nil
  end
  local t = m.tCur
  return t[1], t[2] - (m.bInside and c_nHideDepthM or 0), t[3], t[4]
end

MobSync.GetSim = function(_h)
  return s.tMobs[_h] and s.tMobs[_h].tSim or nil
end

-- Guest: what the host has and this zoo does not: {{sSpecies, nSeconds, nCreates}, ...}.
MobSync.GetMissing = function()
  local t = {}
  for _, m in pairs(s.tMissing) do
    t[#t + 1] = {sSpecies = m.sSpecies or "?", nSeconds = s.nClock - m.nSince, nCreates = m.nCreates}
  end
  return t
end

-- Animals of this zoo per species: those the sync knows and all of them (ANI-06: which list do fish belong to?).
MobSync.CountSpecies = function()
  local tWorld, tSynced, tAll = World(), {}, {}
  local Count = function(_tList, _tOut)
    for _, nEnt in ipairs(_tList) do
      local sSp = AnimalSpecies(tWorld, nEnt) or "?"
      _tOut[sSp] = (_tOut[sSp] or 0) + 1
    end
  end
  Count(ListAnimals(tWorld), tSynced)
  local bOk, tList = pcall(function()
    local dh = tWorld.animalsDataHelpers
    return dh:GetAllAnimalEntities(dh.AnimalListType_All)
  end)
  Count(bOk and type(tList) == "table" and tList or {}, tAll)
  return tSynced, tAll
end

MobSync.GetStats = function()
  local t = {nBound = 0, nAnimals = 0, nStaff = 0, nPuppets = 0}
  for _, m in pairs(s.tMobs) do
    if m.nEnt ~= nil then
      t.nBound = t.nBound + 1
      if m.nKind == c_nAnimal then
        t.nAnimals = t.nAnimals + 1
      else
        t.nStaff = t.nStaff + 1
      end
      if m.nVis ~= nil then
        t.nPuppets = t.nPuppets + 1
      end
    end
  end
  return t
end
