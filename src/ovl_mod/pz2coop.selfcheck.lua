-- PZ2-Coop self-checks: things that must never be true, looked at once a second and logged when they are, so a bug
-- that raises no error still leaves a line in diag.log ("check: FAIL <id> ..."). Changes nothing in the zoo.
--   run_in_place   an avatar plays a walking clip while its body stands still (AVA-13)
--   glide          an avatar plays the standing clip while its body moves
--   two_cars       two cars belong to one outpost (VEH-10)
--   mob_missing    the host has an animal or staff member this zoo still lacks after a minute (ANI-06)
--   car_off        a friend's car is not where the mod puts it
-- Also Snapshot(): the state of this player's game, logged when a bug report is opened ("snap: ...").
-- Players appear as slot numbers, never by name.
local global = _G
local api = global.api
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local require = global.require
local string = global.string
local table = global.table
local tostring = global.tostring
local type = global.type

local Bridge = require("PZ2Coop.Bridge")

local SelfCheck = module(...)

local c_nEvery = 1.0
local c_nQuiet = 120.0 -- s before the same finding is logged again
local c_nMaxLines = 40 -- per zoo
local c_nMaxSlot = 15
local c_nMissingAfter = 60.0
local c_tMoving = {walk = true, jog = true, run = true}

local s = {}

local Fresh = function()
  s.nClock, s.nTimer, s.nLines = 0, 0, 0
  s.tCount, s.tLoggedAt, s.tLast = {}, {}, {}
end
Fresh()

SelfCheck.Reset = Fresh

-- Findings logged since the zoo loaded.
SelfCheck.CountLogged = function()
  return s.nLines
end

-- _bBad must hold _nTimes looks in a row; then one line, again after c_nQuiet at the earliest.
local Judge = function(_sId, _sKey, _bBad, _nTimes, _fnText)
  local k = _sId .. "|" .. tostring(_sKey)
  if not _bBad then
    s.tCount[k] = nil
    return
  end
  s.tCount[k] = (s.tCount[k] or 0) + 1
  if s.tCount[k] < _nTimes or s.nLines >= c_nMaxLines or s.nClock - (s.tLoggedAt[k] or -1e9) < c_nQuiet then
    return
  end
  s.tLoggedAt[k], s.nLines = s.nClock, s.nLines + 1
  Bridge.Log("check: FAIL " .. _sId .. " " .. _fnText())
end

local World = function()
  return api.world.GetWorldAPIs()
end

local PosOf = function(_nEnt)
  local tr = World().transform
  if _nEnt == nil or tr:HasTransform(_nEnt) ~= true then
    return nil
  end
  return tr:CalculateWorldTransform(_nEnt):GetPos()
end

local Who = function(_nSlot)
  return _nSlot < 0 and "own" or "friend " .. _nSlot
end

local BodyFor = function(_nSlot)
  local P = require("PZ2Coop.Presence")
  if _nSlot < 0 then
    return P.GetOwnBody()
  end
  return P.GetFriendBody(_nSlot)
end

local CheckBody = function(_nSlot, _nDt)
  local tBody = BodyFor(_nSlot)
  local tAnim = tBody ~= nil and tBody.tAnim or nil
  local vPos = tAnim ~= nil and tBody.tParent ~= nil and tBody.nVehicleParent == nil and PosOf(tBody.tParent.nId) or nil
  local tLast = s.tLast[_nSlot]
  s.tLast[_nSlot] = vPos ~= nil and {x = vPos:GetX(), z = vPos:GetZ(), nEnt = tBody.tParent.nId, sState = tAnim.sState} or nil
  -- Two looks at the same body in the same state, with no emote, seat or swim clip over it.
  local bPlain = vPos ~= nil and tLast ~= nil and tLast.nEnt == tBody.tParent.nId and tLast.sState == tAnim.sState and
    tAnim.sOverrideSuffix == nil and not tAnim.bOneShotActive and tAnim.sJumpPose == nil
  local nSpeed = bPlain and math.sqrt((vPos:GetX() - tLast.x) ^ 2 + (vPos:GetZ() - tLast.z) ^ 2) / _nDt or 0
  local Text = function()
    return string.format("%s state=%s clip=%s body speed=%.2f m/s believed=%.2f ent=%s", Who(_nSlot), tostring(tAnim.sState),
      tostring(tAnim.sClip), nSpeed, tAnim.nSmoothSpeed or -1, tostring(tBody.nAvatar))
  end
  Judge("run_in_place", _nSlot, bPlain and c_tMoving[tAnim.sState] == true and nSpeed < 0.05, 2, Text)
  -- Over 12 m/s is a teleport or a catch-up after lost packets, not a glide.
  Judge("glide", _nSlot, bPlain and tAnim.sState == "idle" and nSpeed > 1.2 and nSpeed < 12, 3, Text)
end

local CheckCars = function()
  local tWorld, V = World(), require("PZ2Coop.Vehicles")
  local tBySpawn = {}
  -- The list as it stands: GetVehicles() would search the zoo for cars every second.
  for sVid, t in pairs(V.GetState().tVehicles) do
    if t.nVehicle ~= nil and tWorld.transform:HasTransform(t.nVehicle) == true then
      local bOk, nSp = pcall(function() return tWorld.vehicles:GetSpawnPoint(t.nVehicle) end)
      if bOk and nSp ~= nil and tWorld.transform:HasTransform(nSp) == true then
        tBySpawn[nSp] = tBySpawn[nSp] or {}
        table.insert(tBySpawn[nSp], tostring(t.nVehicle))
      end
      local p = t.tRemotePose ~= nil and t.tSmoothPose or nil
      local v = p ~= nil and PosOf(t.nVehicle) or nil
      local nOff = v ~= nil and math.sqrt((v:GetX() - p.x) ^ 2 + (v:GetY() - p.y) ^ 2 + (v:GetZ() - p.z) ^ 2) or 0
      Judge("car_off", sVid, nOff > 3.0, 3, function()
        return string.format("car %s ent=%s is %.1f m from its friend's pose", tostring(sVid), tostring(t.nVehicle), nOff)
      end)
    end
  end
  for nSp, tCars in pairs(tBySpawn) do
    -- An outpost being moved has the old and the new car for a moment.
    Judge("two_cars", nSp, #tCars > 1, 15, function()
      return string.format("outpost ent=%s has %d cars: %s", tostring(nSp), #tCars, table.concat(tCars, " "))
    end)
  end
end

local CheckMobs = function()
  local tBySpecies = {}
  for _, m in ipairs(require("PZ2Coop.MobSync").GetMissing()) do
    if m.nSeconds >= c_nMissingAfter then
      local t = tBySpecies[m.sSpecies] or {n = 0, nCreates = 0, nSeconds = 0}
      tBySpecies[m.sSpecies] = t
      t.n, t.nCreates, t.nSeconds = t.n + 1, math.max(t.nCreates, m.nCreates), math.max(t.nSeconds, m.nSeconds)
    end
  end
  for sSp, t in pairs(tBySpecies) do
    Judge("mob_missing", sSp, true, 1, function()
      return string.format("%d x %s on the host, not here for %.0f s (tried to create %d times)", t.n, sSp, t.nSeconds, t.nCreates)
    end)
  end
end

SelfCheck.Update = function(_nDt)
  s.nClock = s.nClock + _nDt
  s.nTimer = s.nTimer + _nDt
  if s.nTimer < c_nEvery then
    return
  end
  local nDt = s.nTimer
  s.nTimer = 0
  for nSlot = -1, c_nMaxSlot do
    pcall(CheckBody, nSlot, nDt)
  end
  pcall(CheckCars)
  pcall(CheckMobs)
end

local Species = function(_t)
  local tOut = {}
  for sSp, n in pairs(_t) do
    tOut[#tOut + 1] = sSp .. "=" .. n
  end
  table.sort(tOut)
  return #tOut > 0 and table.concat(tOut, " ") or "none"
end

-- Each part on its own: one that fails must not take the others along. Returns how many were logged and failed.
SelfCheck.Snapshot = function(_sWhy)
  local nParts, nFailed = 0, 0
  local Snap = function(_sPart, _fn)
    local bOk, sText = pcall(_fn)
    if not bOk or sText ~= nil then
      nParts, nFailed = nParts + 1, nFailed + (bOk and 0 or 1)
      Bridge.Log("snap: " .. _sPart .. " " .. (bOk and string.sub(sText, 1, 600) or "unavailable (" .. tostring(sText) .. ")"))
    end
  end
  local tSession = Bridge.GetSession()
  Snap("start", function()
    return string.format("why=%s role=%s connected=%s ping=%s frame=%.0f ms", tostring(_sWhy), tostring(Bridge.GetRole()),
      tostring(Bridge.IsPeerConnected()), tostring(tSession.nPing), api.time.GetDeltaTimeUnscaled() * 1000)
  end)
  Snap("view", function()
    local v = World().CameraModeManager:GetPosYPRZoom()
    return string.format("mode=%s camera=(%.1f,%.1f,%.1f)", tostring(require("PZ2Coop.BuildSync").GetTool()), v:GetX(), v:GetY(),
      v:GetZ())
  end)
  for nSlot = -1, c_nMaxSlot do
    if BodyFor ~= nil then
      Snap(Who(nSlot), function()
        local tBody = BodyFor(nSlot)
        if tBody == nil then
          return nil
        end
        local a, v = tBody.tAnim, tBody.tParent ~= nil and PosOf(tBody.tParent.nId) or nil
        return string.format("body=%s at %s state=%s clip=%s over=%s speed=%.2f car=%s", tostring(tBody.nAvatar),
          v ~= nil and string.format("(%.2f,%.2f,%.2f)", v:GetX(), v:GetY(), v:GetZ()) or "?", tostring(a and a.sState),
          tostring(a and a.sClip), tostring(a and a.sOverrideSuffix), a and a.nSmoothSpeed or -1, tostring(tBody.nVehicleParent))
      end)
    end
  end
  Snap("cars", function()
    local V, tOut = require("PZ2Coop.Vehicles"), {}
    for sVid, t in pairs(V.GetVehicles()) do
      local v, tSeats = PosOf(t.nVehicle), {}
      for nSeat, tS in pairs(t.tSeats or {}) do
        tSeats[#tSeats + 1] = nSeat .. ":" .. tostring(tS.peer)
      end
      table.sort(tSeats)
      tOut[#tOut + 1] = string.format("%s ent=%s %s seats=[%s]", sVid, tostring(t.nVehicle),
        v ~= nil and string.format("(%.1f,%.1f,%.1f)", v:GetX(), v:GetY(), v:GetZ()) or "gone", table.concat(tSeats, " "))
    end
    table.sort(tOut)
    return #tOut > 0 and "own seat=" .. tostring(V.GetLocalSeat()) .. " | " .. table.concat(tOut, " | ") or nil
  end)
  -- The same two lines from both players' logs show which species does not cross over.
  local tSynced, tAll = {}, {}
  pcall(function() tSynced, tAll = require("PZ2Coop.MobSync").CountSpecies() end)
  Snap("animals synced", function() return Species(tSynced) end)
  Snap("animals all", function() return Species(tAll) end)
  Snap("mobs", function()
    local M = require("PZ2Coop.MobSync")
    local t = M.GetStats()
    return string.format("bound=%d (animals %d, staff %d) missing=%d", t.nBound, t.nAnimals, t.nStaff, #M.GetMissing())
  end)
  Snap("near", function()
    local tWorld, tOut, tSeen = World(), {}, {}
    local v = World().CameraModeManager:GetPosYPRZoom()
    local sp = tWorld.spatial
    for _, sFlag in ipairs({"Flag_Path", "Flag_HabitatBoundary", "Flag_SceneryPart", "Flag_Scenery", "Flag_Building"}) do
      if type(sp[sFlag]) == "number" then
        for _, nEnt in ipairs(sp:SphereQuery(v, 4.0, sp[sFlag], 0, 32) or {}) do
          local bN, sName = pcall(api.entity.GetEntityName, nEnt)
          if not tSeen[nEnt] and #tOut < 12 then
            tSeen[nEnt] = true
            tOut[#tOut + 1] = (bN and tostring(sName) or "?") .. "#" .. tostring(nEnt)
          end
        end
      end
    end
    return #tOut > 0 and table.concat(tOut, ", ") or nil
  end)
  -- What led up to it: the mod history goes to diag.log now, before the player spends minutes typing.
  Bridge.SendCommand("trace_dump")
  return nParts, nFailed
end
