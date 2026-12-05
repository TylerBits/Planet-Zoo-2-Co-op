-- Park open/closed and guest spawn point open/closed sync (src/ovl_mod/pz2coop.opensync.lua).
--   read:  park:IsParkOpenForGuests(), park:GetSpawnPoints(), park:IsSpawnPointOpen(id)
--   write: park:SetParkOpenForGuests(b), park:SetSpawnPointOpen(id, b)
--          (components.ui.parkentranceinfopopup.lua:97,244, editors.park.zoooverviewtab.lua:124,128,
--           components.ui.modularscenery.modularsceneryinfo_parkentrance.lua:24,32,
--           editors.scenario.parkboundaryadjustmentmode.lua:283)
-- No message tells of a toggle (the UIs call the setters directly), so a 1 s poll compares with the last known state and
-- sends only what changed: packet 0x30 {k = "parkopen", o = bool} or {k = "spawnopen", x, y, z (cm), o = bool}. A spawn
-- point is found by its position, never by entity ID (AGENTS.md rule 3). Host and builders send; the host drops a
-- viewer's packet (Bridge IsAllowedFromSender), and a strict guest's own toggle is undone. Applies update the known
-- state, so they are never sent back. A join needs nothing here: the zoo save keeps both states (live probe 2026-12-06).
local global = _G
local api = global.api
local math = global.math
local string = global.string
local pairs = global.pairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")

local OpenSync = module(...)

local c_nPacket = 0x30
local c_nPollInterval = 1.0
local c_nMatchCm = 100 -- ponytail: nearest spawn point within 1 m horizontally; spawners stand metres apart
local c_nMaxCm = 10000000 -- 100 km: any real zoo coordinate
local c_nAreaHalfCm = 2000 -- the spawner's own placement job, if still queued, runs first
local c_nLogLimit = 200

local s = {
  bInstalled = false,
  nPollTimer = 0,
  nLogs = 0,
  bParkOpen = nil, -- last known park state; nil until the first poll of this zoo
  tSpawn = nil, -- id -> {o = open, x, y, z (cm)}; nil until the first poll of this zoo
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("open sync: " .. _s)
  end
end

local Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

local Park = function()
  local tWorld = api.world.GetWorldAPIs()
  return tWorld ~= nil and tWorld.park or nil, tWorld
end

local ReadSpawns = function(_park, _tWorld)
  local tOut = {}
  for _, id in pairs(_park:GetSpawnPoints() or {}) do
    local bOk, v = pcall(function() return _tWorld.transform:CalculateWorldTransform(id):GetPos() end)
    if bOk and v ~= nil then
      tOut[id] = {o = _park:IsSpawnPointOpen(id) == true, x = Cm(v:GetX()), y = Cm(v:GetY()), z = Cm(v:GetZ())}
    end
  end
  return tOut
end

local Poll = function(_bSending)
  local park, tWorld = Park()
  if park == nil then
    return
  end
  local bGuest = Bridge.IsStrictGuest()
  local bOpen = park:IsParkOpenForGuests() == true
  if s.bParkOpen ~= nil and bOpen ~= s.bParkOpen then
    if bGuest then
      park:SetParkOpenForGuests(s.bParkOpen)
      bOpen = s.bParkOpen
      BuildSync.Count("undone open toggle")
      Log("guest toggle of the park undone")
    elseif _bSending then
      BuildSync.Count("sent park open")
      Log("local park open=" .. tostring(bOpen))
      Bridge.SendPacket(c_nPacket, nil, {k = "parkopen", o = bOpen})
    end
  end
  s.bParkOpen = bOpen
  local tNow = ReadSpawns(park, tWorld)
  for id, t in pairs(tNow) do
    local tOld = s.tSpawn ~= nil and s.tSpawn[id] or nil
    if tOld ~= nil and tOld.o ~= t.o then
      if bGuest then
        park:SetSpawnPointOpen(id, tOld.o)
        t.o = tOld.o
        BuildSync.Count("undone open toggle")
        Log("guest toggle of a spawn point undone")
      elseif _bSending then
        BuildSync.Count("sent spawn open")
        Log(string.format("local spawn point at %d,%d,%d open=%s", t.x, t.y, t.z, tostring(t.o)))
        Bridge.SendPacket(c_nPacket, nil, {k = "spawnopen", x = t.x, y = t.y, z = t.z, o = t.o})
      end
    end
  end
  s.tSpawn = tNow
end

local IsCm = function(_n)
  return type(_n) == "number" and _n == math.floor(_n) and math.abs(_n) <= c_nMaxCm
end

local Apply = function(_fnSet)
  Bridge.BeginApply()
  local bOk, sErr = pcall(_fnSet)
  Bridge.EndApply()
  return bOk, sErr
end

local Job_Apply = function(_d)
  local park, tWorld = Park()
  if park == nil then
    BuildSync.Fail("park API unavailable")
    return
  end
  if _d.k == "parkopen" then
    s.bParkOpen = _d.o
    local bOk, sErr = Apply(function() park:SetParkOpenForGuests(_d.o) end)
    if not bOk then
      BuildSync.Fail("park open: " .. tostring(sErr), true)
      return
    end
    BuildSync.Count("applied park open")
    Log("remote park open=" .. tostring(_d.o))
    return
  end
  local tNow = ReadSpawns(park, tWorld)
  local nBest, nBestD = nil, c_nMatchCm + 1
  for id, t in pairs(tNow) do
    local nD = math.max(math.abs(t.x - _d.x), math.abs(t.z - _d.z))
    if nD < nBestD then
      nBest, nBestD = id, nD
    end
  end
  if nBest == nil then
    BuildSync.Count("spawn open unmatched")
    BuildSync.Fail(string.format("no spawn point near %d,%d", _d.x, _d.z)) -- retried: its placement may still come
    return
  end
  local bOk, sErr = Apply(function() park:SetSpawnPointOpen(nBest, _d.o) end)
  if not bOk then
    BuildSync.Fail("spawn open: " .. tostring(sErr), true)
    return
  end
  tNow[nBest].o = park:IsSpawnPointOpen(nBest) == true
  if s.tSpawn ~= nil then
    s.tSpawn[nBest] = tNow[nBest]
  end
  BuildSync.Count("applied spawn open")
  Log(string.format("remote spawn point at %d,%d open=%s (matched %d cm)", _d.x, _d.z, tostring(_d.o), nBestD))
end

-- ---- module API ------------------------------------------------------------------------------------------
OpenSync.Install = function()
  s.bInstalled = true
  s.nPollTimer = 0
  s.bParkOpen, s.tSpawn = nil, nil
end

OpenSync.Uninstall = function()
  s.bInstalled = false
end

-- A newly loaded zoo: its states are learned again, nothing is sent for them.
OpenSync.ResetSnapshot = function()
  s.bParkOpen, s.tSpawn = nil, nil
  s.nPollTimer = 0
end

OpenSync.Update = function(_nDt, _bSending)
  if not s.bInstalled then
    return
  end
  s.nPollTimer = s.nPollTimer + _nDt
  if s.nPollTimer < c_nPollInterval or Bridge.IsApplying() then
    return
  end
  s.nPollTimer = 0
  local bOk, sErr = pcall(Poll, _bSending)
  if not bOk then
    Log("poll error: " .. tostring(sErr))
  end
end

OpenSync.OnPacket = function(_tMsg)
  local d = _tMsg.tData
  if _tMsg.nType ~= c_nPacket or type(d) ~= "table" or (d.k ~= "parkopen" and d.k ~= "spawnopen") then
    return false
  end
  if type(d.o) ~= "boolean" or (d.k == "spawnopen" and not (IsCm(d.x) and IsCm(d.y) and IsCm(d.z))) then
    Log("dropped invalid " .. tostring(d.k) .. " packet")
    return true
  end
  BuildSync.QueueEvent(function() Job_Apply(d) end,
    d.k == "spawnopen" and BuildSync.AreaAround(d.x, d.z, c_nAreaHalfCm) or nil)
  return true
end
