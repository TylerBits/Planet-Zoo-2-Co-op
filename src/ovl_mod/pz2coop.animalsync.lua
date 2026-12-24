-- Exhibit & habitat animal sync across peers using spatial addressing & deterministic SyncUUIDs (CLAUDE.md rule 3).
--   Exhibits:
--     add:    MsgType_ExhibitAnimalAddedMessage -> 0x30 {k="exhibit", op="add", s, m, x, y, z} ->
--             exhibits:AddAnimalToExhibit(nExhibitID, sSpecies, bIsMale)
--     remove: MsgType_ExhibitAnimalRemovedMessage -> 0x30 {k="exhibit", op="remove", s, x, y, z} ->
--             exhibits:GetAnimalsInExhibit + ExhibitAnimalEntityIDToUID + AttemptToSendToTradeCentre
--   Habitat animals:
--     macro:  tracks animalsDataHelpers:GetAllAnimalEntities(AnimalListType_Habitat) with deterministic SyncUUIDs
--             (species + creation index), syncing contraceptive toggles (animals:SetUsingContraceptive) and removals
--             (animals:RemoveAnimal) via 0x30 {k="animal", op="contraceptive"|"remove", ...}.
--     Positions, SyncUUID bindings and missing / extra animals on the guest: PZ2Coop.MobSync (roster + 0x31).
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local ipairs = global.ipairs
local pairs = global.pairs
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

local AnimalSync = module(...)

local c_nAnimalEventPacket = 0x30
local c_nStartupIgnore = 5.0
local c_nSearchRadiusM = 4.0
local c_nEchoRadiusCm = 400
local c_nEchoWindow = 10.0
local c_nHabitatPollInterval = 0.5
local c_nRecentLocal = 60.0
local c_nHabitatAnchorCm = 1000 -- habitat entity positions match across peers; 10 m absorbs float drift
local c_nLogLimit = 300

local s = {
  bInstalled = false,
  bSending = false,
  bHabitatSeeded = false,
  nClock = 0,
  nStartedAt = 0,
  nHabitatTimer = 0,
  nSeq = 0,
  nLogs = 0,
  fnAddedReceiver = nil,
  fnRemovedReceiver = nil,
  tRecentRemote = {}, -- {sKey, x, y, z (cm), nTime}
  tExhibitAnimals = {}, -- nAnimalID -> {nExhibitID, sSpecies, x, y, z (cm)}
  tHabitatKnown = {}, -- nEntityID -> {sSyncId, sSpecies, bContra, x, y, z (cm)}
  tBySyncId = {}, -- sSyncId -> nEntityID
  bGuestMirror = false, -- MobSync: births and deaths are the host's, never sent from here
  tNotMine = {}, -- nEntityID -> true (born / died in the guest's own simulation)
  tRemoving = {}, -- nEntityID -> true (removed by us, may stay listed for a poll: not a new animal)
  tRemoteAdds = {}, -- nEntityID -> friend's SyncUUID / true (spawned by us, not listed by the engine yet)
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("animal sync: " .. _s)
  end
end

local Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

local IsFinite = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

local IsSafeSpecies = function(_v)
  return type(_v) == "string" and #_v > 0 and #_v <= 64 and string.match(_v, "^[%w_]+$") ~= nil
end

local IsSafeSyncId = function(_v)
  return type(_v) == "string" and #_v > 0 and #_v <= 64 and string.match(_v, "^[%w_%-]+$") ~= nil
end

local EntityPosCm = function(_nEntityID)
  if _nEntityID == nil then
    return nil
  end
  local bOk, vPos = pcall(function()
    local tr = api.world.GetWorldAPIs().transform:CalculateWorldTransform(_nEntityID)
    return tr and (tr.GetPos and tr:GetPos() or tr:Pos())
  end)
  if not bOk or vPos == nil then
    return nil
  end
  local bC, x, y, z = pcall(function()
    if vPos.GetX ~= nil then
      return vPos:GetX(), vPos:GetY(), vPos:GetZ()
    end
    return vPos:X(), vPos:Y(), vPos:Z()
  end)
  if bC and IsFinite(x) and IsFinite(y) and IsFinite(z) then
    return Cm(x), Cm(y), Cm(z)
  end
  return nil
end

local NoteRemote = function(_sKey, _x, _y, _z)
  table.insert(s.tRecentRemote, {sKey = _sKey, x = _x, y = _y, z = _z, nTime = s.nClock})
end

local IsRemoteEcho = function(_sKey, _x, _y, _z)
  local nR2 = c_nEchoRadiusCm * c_nEchoRadiusCm
  for _, tEntry in ipairs(s.tRecentRemote) do
    if tEntry.sKey == _sKey then
      local dx, dy, dz = tEntry.x - _x, tEntry.y - _y, tEntry.z - _z
      if dx * dx + dy * dy + dz * dz <= nR2 then
        return true
      end
    end
  end
  return false
end

-- Like IsRemoteEcho but uses the entry up: one remote add hides exactly one local detection, so a second animal
-- of that species bought into that habitat within the echo window is still sent.
local TakeRemoteEcho = function(_sKey, _x, _y, _z)
  local nR2 = c_nEchoRadiusCm * c_nEchoRadiusCm
  for i, tEntry in ipairs(s.tRecentRemote) do
    if tEntry.sKey == _sKey then
      local dx, dy, dz = tEntry.x - _x, tEntry.y - _y, tEntry.z - _z
      if dx * dx + dy * dy + dz * dz <= nR2 then
        table.remove(s.tRecentRemote, i)
        return true
      end
    end
  end
  return false
end

local FindExhibitNear = function(_xCm, _yCm, _zCm)
  local tWorld = api.world.GetWorldAPIs()
  local vPos = Vector3:new(_xCm / 100, _yCm / 100, _zCm / 100)
  local nFlag = tWorld.spatial and tWorld.spatial.Flag_Exhibit
  local bOk, tHits = pcall(function()
    if nFlag ~= nil then
      return tWorld.spatial:SphereQuery(vPos, c_nSearchRadiusM, nFlag, 0, 64)
    end
    return nil
  end)
  if not bOk or type(tHits) ~= "table" then
    return nil
  end
  local pih = tWorld.PlayerInteractionHandler
  local nBest, nBestD2 = nil, math.huge
  for _, nHit in ipairs(tHits) do
    local nCand = nHit
    pcall(function()
      if pih and pih:HasParentEntityID(nCand) then
        nCand = pih:GetParentID(nCand)
      end
    end)
    local ex, ey, ez = EntityPosCm(nCand)
    if ex ~= nil then
      local dx, dy, dz = ex - _xCm, ey - _yCm, ez - _zCm
      local d2 = dx * dx + dy * dy + dz * dz
      if d2 < nBestD2 then
        nBestD2 = d2
        nBest = nCand
      end
    end
  end
  return nBest
end

-- ---- exhibit outgoing ------------------------------------------------------------------------------------
local OnExhibitAnimalAdded = function(_tMessages)
  if type(_tMessages) ~= "table" or s.nClock < s.nStartedAt + c_nStartupIgnore then
    return
  end
  local tWorld = api.world.GetWorldAPIs()
  for _, tMessage in ipairs(_tMessages) do
    if type(tMessage) == "table" and tMessage.nParentExhibitEntityID ~= nil and IsSafeSpecies(tMessage.sSpecies) then
      local x, y, z = EntityPosCm(tMessage.nParentExhibitEntityID)
      if x ~= nil then
        if tMessage.nAnimalID ~= nil then
          s.tExhibitAnimals[tMessage.nAnimalID] = {
            nExhibitID = tMessage.nParentExhibitEntityID,
            sSpecies = tMessage.sSpecies,
            x = x,
            y = y,
            z = z,
          }
        end
        local bEcho = TakeRemoteEcho("ex_add:" .. tMessage.sSpecies, x, y, z)
        if s.bSending and not s.bApplyingExhibit and not bEcho then
          local bIsMale = true
          pcall(function()
            if tWorld.exhibits and tWorld.exhibits.IsAnimalMale and tMessage.nAnimalID ~= nil then
              bIsMale = tWorld.exhibits:IsAnimalMale(tMessage.nAnimalID) == true
            end
          end)
          BuildSync.Count("sent exhibit animal")
          Log(string.format("local exhibit animal add %s (%s) at (%.1f,%.1f,%.1f)", tMessage.sSpecies,
            bIsMale and "M" or "F", x / 100, y / 100, z / 100))
          Bridge.SendOwnEdit(c_nAnimalEventPacket, nil, {
            k = "exhibit",
            op = "add",
            s = tMessage.sSpecies,
            m = bIsMale,
            x = x,
            y = y,
            z = z,
          })
        end
      end
    end
  end
end

local OnExhibitAnimalRemoved = function(_tMessages)
  if type(_tMessages) ~= "table" or s.nClock < s.nStartedAt + c_nStartupIgnore then
    return
  end
  for _, tMessage in ipairs(_tMessages) do
    if type(tMessage) == "table" then
      local nAnimalID = tMessage.nAnimalID
      local tInfo = nAnimalID ~= nil and s.tExhibitAnimals[nAnimalID] or nil
      if nAnimalID ~= nil then
        s.tExhibitAnimals[nAnimalID] = nil
      end
      local nExhibitID = tMessage.ParentExhibitEntityID or tMessage.nParentExhibitEntityID or (tInfo and tInfo.nExhibitID)
      local sSpecies = IsSafeSpecies(tMessage.sSpecies) and tMessage.sSpecies or (tInfo and tInfo.sSpecies)
      local x, y, z = EntityPosCm(nExhibitID)
      if x == nil and tInfo ~= nil then
        x, y, z = tInfo.x, tInfo.y, tInfo.z
      end
      local bEcho = x ~= nil and IsSafeSpecies(sSpecies) and TakeRemoteEcho("ex_rem:" .. sSpecies, x, y, z)
      if s.bSending and not s.bApplyingExhibit and x ~= nil and IsSafeSpecies(sSpecies) and not bEcho then
        BuildSync.Count("sent exhibit remove")
        Log(string.format("local exhibit animal remove %s at (%.1f,%.1f,%.1f)", sSpecies, x / 100, y / 100, z / 100))
        Bridge.SendOwnEdit(c_nAnimalEventPacket, nil, {
          k = "exhibit",
          op = "remove",
          s = sSpecies,
          x = x,
          y = y,
          z = z,
        })
      end
    end
  end
end

-- ---- exhibit incoming ------------------------------------------------------------------------------------
local Job_ApplyExhibitAdd = function(_tData)
  if not IsSafeSpecies(_tData.s) then
    Log("dropped exhibit animal with invalid species " .. tostring(_tData.s))
    return
  end
  local nExhibitID = FindExhibitNear(_tData.x, _tData.y, _tData.z)
  if nExhibitID == nil then
    Log(string.format("remote exhibit add %s: no exhibit found near (%.1f,%.1f,%.1f)", _tData.s,
      _tData.x / 100, _tData.y / 100, _tData.z / 100))
    BuildSync.Fail("exhibit animal")
    return
  end
  local bIsMale = _tData.m ~= false
  NoteRemote("ex_add:" .. _tData.s, _tData.x, _tData.y, _tData.z)
  BuildSync.Breadcrumb("apply exhibit animal " .. _tData.s .. " into exhibit " .. tostring(nExhibitID))
  Bridge.BeginApply()
  s.bApplyingExhibit = true
  local bOk, sError = pcall(function()
    api.world.GetWorldAPIs().exhibits:AddAnimalToExhibit(nExhibitID, _tData.s, bIsMale)
  end)
  s.bApplyingExhibit = false
  Bridge.EndApply()
  if not bOk then
    BuildSync.Count("exhibit animal failed")
    BuildSync.Fail("exhibit animal")
    Log("remote exhibit animal add failed: " .. tostring(sError))
    return
  end
  BuildSync.Count("applied exhibit animal")
  Log("remote exhibit animal add " .. _tData.s .. " into exhibit " .. tostring(nExhibitID))
end

local Job_ApplyExhibitRemove = function(_tData)
  if not IsSafeSpecies(_tData.s) then
    Log("dropped exhibit remove with invalid species " .. tostring(_tData.s))
    return
  end
  local nExhibitID = FindExhibitNear(_tData.x, _tData.y, _tData.z)
  if nExhibitID == nil then
    Log(string.format("remote exhibit remove %s: no exhibit found near (%.1f,%.1f,%.1f)", _tData.s,
      _tData.x / 100, _tData.y / 100, _tData.z / 100))
    return
  end
  local exhibits = api.world.GetWorldAPIs().exhibits
  if exhibits == nil or exhibits.GetAnimalsInExhibit == nil or exhibits.AttemptToSendToTradeCentre == nil then
    return
  end
  NoteRemote("ex_rem:" .. _tData.s, _tData.x, _tData.y, _tData.z)
  BuildSync.Breadcrumb("apply exhibit remove " .. _tData.s .. " from exhibit " .. tostring(nExhibitID))
  Bridge.BeginApply()
  s.bApplyingExhibit = true
  local bRemoved = false
  local bOk, sError = pcall(function()
    local tAnimals = exhibits:GetAnimalsInExhibit(nExhibitID)
    if type(tAnimals) ~= "table" then
      return
    end
    for _, tEntry in ipairs(tAnimals) do
      local nEnt = type(tEntry) == "table" and tEntry.nEntityID or tEntry
      if nEnt ~= nil then
        local sSp = exhibits.GetAnimalSpecies and exhibits:GetAnimalSpecies(nEnt) or _tData.s
        if sSp == _tData.s then
          local nUid = exhibits.ExhibitAnimalEntityIDToUID and exhibits:ExhibitAnimalEntityIDToUID(nEnt) or nEnt
          exhibits:AttemptToSendToTradeCentre(nUid)
          bRemoved = true
          break
        end
      end
    end
  end)
  s.bApplyingExhibit = false
  Bridge.EndApply()
  if not bOk then
    BuildSync.Count("exhibit remove failed")
    BuildSync.Fail("exhibit animal")
    Log("remote exhibit remove failed: " .. tostring(sError))
    return
  end
  if bRemoved then
    BuildSync.Count("applied exhibit remove")
    Log("remote exhibit remove " .. _tData.s .. " from exhibit " .. tostring(nExhibitID))
  end
end

-- ---- habitat animals (SyncUUID + macro events) ------------------------------------------
local ListHabitatAnimals = function()
  local tWorld = api.world.GetWorldAPIs()
  local dh = tWorld and tWorld.animalsDataHelpers
  if dh == nil or dh.GetAllAnimalEntities == nil then
    return nil, tWorld
  end
  local bOk, tAll = pcall(function()
    return dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)
  end)
  if not bOk or type(tAll) ~= "table" then
    return nil, tWorld
  end
  return tAll, tWorld
end

-- Where an animal is seen: its own entity keeps a stale position, its visual entity walks.
local AnimalPosCm = function(_animals, _nEntityID)
  local bOk, nVis = pcall(function() return _animals:GetAnimalVisual(_nEntityID) end)
  if bOk and type(nVis) == "number" then
    local x, y, z = EntityPosCm(nVis)
    if x ~= nil then
      return x, y, z
    end
  end
  return EntityPosCm(_nEntityID)
end

local FindHabitatAnimal = function(_sSyncId, _sSpecies, _xCm, _yCm, _zCm)
  if IsSafeSyncId(_sSyncId) then
    local nExact = s.tBySyncId[_sSyncId]
    if nExact ~= nil and s.tHabitatKnown[nExact] ~= nil then
      return nExact
    end
  end
  local tAll, tWorld = ListHabitatAnimals()
  if tAll == nil or tWorld.animals == nil then
    return nil
  end
  local nBest, nBestD2 = nil, math.huge
  for _, nEntityID in ipairs(tAll) do
    local bSpOk, sSp = pcall(tWorld.animals.GetSpecies, tWorld.animals, nEntityID)
    if bSpOk and sSp == _sSpecies then
      local ax, ay, az = AnimalPosCm(tWorld.animals, nEntityID)
      if ax ~= nil then
        local dx, dy, dz = ax - _xCm, ay - _yCm, az - _zCm
        local d2 = dx * dx + dy * dy + dz * dz
        if d2 < nBestD2 then
          nBestD2 = d2
          nBest = nEntityID
        end
      end
    end
  end
  return nBest
end

local ReadAnimalGenderAge = function(_animals, _nEntityID)
  local nGender, nAge = 0, 1
  pcall(function()
    if _animals.GetGender ~= nil then
      local g = _animals:GetGender(_nEntityID)
      if type(g) == "number" then
        nGender = g == 1 and 1 or 0
      elseif type(g) == "boolean" then
        nGender = g and 1 or 0
      end
    elseif _animals.IsFemale ~= nil then
      nGender = _animals:IsFemale(_nEntityID) == true and 1 or 0
    end
  end)
  pcall(function()
    -- Retail has no animals:IsJuvenile (every newborn was sent as an adult); animalinfopopup.lua compares this.
    nAge = _animals:GetAgeStatus(_nEntityID) == _animals.Juvenile and 0 or 1
  end)
  return nGender, nAge
end

-- Land habitats and aquariums. facilities:GetAllHabitatsEntityIDs and habitat:GetHabitats are both vanilla
-- enumerators (notificationtasks.lua:197, :361); the union keeps an aquarium that only one of them lists.
local ListHabitatEntities = function(_tWorld)
  local tOut, tSeen = {}, {}
  local Add = function(_t)
    if type(_t) == "table" then
      for _, nEnt in pairs(_t) do
        if type(nEnt) == "number" and not tSeen[nEnt] then
          tSeen[nEnt] = true
          table.insert(tOut, nEnt)
        end
      end
    end
  end
  pcall(function() Add(_tWorld.facilities:GetAllHabitatsEntityIDs()) end)
  pcall(function() Add(_tWorld.habitat:GetHabitats()) end)
  return tOut
end

-- The habitat entity's own position: identical on both peers for a habitat from the shared save or a synced
-- build, unlike an animal's position (crate at the gate, AI wandering).
local FindHabitatByAnchor = function(_hx, _hy, _hz)
  local nBest, nBestD2 = nil, c_nHabitatAnchorCm * c_nHabitatAnchorCm
  for _, nEnt in ipairs(ListHabitatEntities(api.world.GetWorldAPIs())) do
    local hx, hy, hz = EntityPosCm(nEnt)
    if hx ~= nil then
      local dx, dy, dz = hx - _hx, hy - _hy, hz - _hz
      local d2 = dx * dx + dy * dy + dz * dz
      if d2 <= nBestD2 then
        nBestD2 = d2
        nBest = nEnt
      end
    end
  end
  return nBest
end

local AssignedHabitat = function(_animals, _nEntityID)
  local bOk, nHab = pcall(_animals.GetAssignedHabitatEntityID, _animals, _nEntityID)
  if bOk and type(nHab) == "number" and nHab ~= 0 then
    return nHab
  end
  return nil
end

-- ANI-06 (aquarium fish never sent, nothing logged): names what keeps an animal from being tracked, once per animal
-- and only after c_nUntrackedAfter s, because a bought animal has no habitat until its crate arrives.
local c_nUntrackedAfter = 60.0
local c_nUntrackedLogs = 40
local NoteUntracked = function(_nEntityID, _sSpecies, _bPos, _nHabitat, _bHabitatPos)
  s.tUntracked = s.tUntracked or {}
  local nSince = s.tUntracked[_nEntityID]
  if nSince == nil then
    s.tUntracked[_nEntityID] = s.nClock
  elseif nSince ~= false and s.nClock - nSince >= c_nUntrackedAfter then
    s.tUntracked[_nEntityID] = false
    s.nUntrackedLogs = (s.nUntrackedLogs or 0) + 1
    if s.nUntrackedLogs <= c_nUntrackedLogs then
      Log(string.format("animal %s not synced after %d s: species %s (%s), position %s, habitat %s, habitat position %s",
        tostring(_nEntityID), c_nUntrackedAfter, tostring(_sSpecies), IsSafeSpecies(_sSpecies) and "ok" or "refused",
        tostring(_bPos), tostring(_nHabitat), tostring(_bHabitatPos)))
    end
  end
end

-- _bInside: no guess, only the habitat holding that point.
local FindHabitatAt = function(_xCm, _yCm, _zCm, _bInside)
  local tWorld = api.world.GetWorldAPIs()
  local vPos = Vector3:new(_xCm / 100, _yCm / 100, _zCm / 100)
  local bCont, nHabEnt = pcall(function()
    if tWorld.habitat ~= nil and tWorld.habitat.GetHabitatContainingPoint ~= nil then
      return tWorld.habitat:GetHabitatContainingPoint(vPos, true, 3.0)
    end
    return nil
  end)
  if bCont and nHabEnt ~= nil then
    return nHabEnt
  end
  if _bInside then
    return nil
  end
  local tHabs = ListHabitatEntities(tWorld)
  local nBest, nBestD2 = nil, math.huge
  for _, nEnt in ipairs(tHabs) do
    local hx, hy, hz = EntityPosCm(nEnt)
    if hx ~= nil then
      local dx, dz = hx - _xCm, hz - _zCm
      local d2 = dx * dx + dz * dz
      if d2 < nBestD2 then
        nBestD2 = d2
        nBest = nEnt
      end
    elseif nBest == nil then
      nBest = nEnt
    end
  end
  return nBest
end

local PollHabitatAnimals = function()
  local tAll, tWorld = ListHabitatAnimals()
  local animals = tWorld and tWorld.animals
  if tAll == nil or animals == nil then
    return
  end
  local tCurrent = {}
  for _, nEntityID in ipairs(tAll) do
    tCurrent[nEntityID] = true
  end

  if not s.bHabitatSeeded then
    s.bHabitatSeeded = true
    for _, nEntityID in ipairs(tAll) do
      local bSp, sSp = pcall(animals.GetSpecies, animals, nEntityID)
      local ax, ay, az = EntityPosCm(nEntityID)
      if bSp and IsSafeSpecies(sSp) and ax ~= nil then
        local bCOk, bContra = pcall(function()
          return animals.IsUsingContraceptive and animals:IsUsingContraceptive(nEntityID) == true or false
        end)
        s.nSeq = s.nSeq + 1
        local sSyncId = string.format("%s_%d", sSp, s.nSeq)
        s.tHabitatKnown[nEntityID] = {sSyncId = sSyncId, sSpecies = sSp, bContra = bCOk and bContra == true,
          x = ax, y = ay, z = az}
        s.tBySyncId[sSyncId] = nEntityID
      end
    end
    return
  end

  for nEntityID in pairs(s.tRemoving) do
    if tCurrent[nEntityID] then
      tCurrent[nEntityID] = nil
    else
      s.tRemoving[nEntityID] = nil
    end
  end

  -- Removed habitat animals
  for nEntityID, tInfo in pairs(s.tHabitatKnown) do
    if not tCurrent[nEntityID] then
      s.tHabitatKnown[nEntityID] = nil
      if s.tBySyncId[tInfo.sSyncId] == nEntityID then
        s.tBySyncId[tInfo.sSyncId] = nil
      end
      local bNotMine = s.bGuestMirror and s.tNotMine[nEntityID]
      s.tNotMine[nEntityID] = nil
      if s.bSending and not bNotMine and not Bridge.IsApplying() and
        not TakeRemoteEcho("hab_rem:" .. tInfo.sSpecies, tInfo.x, tInfo.y, tInfo.z) then
        BuildSync.Count("sent animal remove")
        Bridge.SendPacket(c_nAnimalEventPacket, nil, {
          k = "animal",
          op = "remove",
          id = tInfo.sSyncId,
          s = tInfo.sSpecies,
          x = tInfo.x,
          y = tInfo.y,
          z = tInfo.z,
        })
      end
    end
  end

  -- Updated / newly tracked habitat animals
  for nEntityID in pairs(tCurrent) do
    local tInfo = s.tHabitatKnown[nEntityID]
    local ax, ay, az = EntityPosCm(nEntityID)
    if tInfo == nil then
      local bSp, sSp = pcall(animals.GetSpecies, animals, nEntityID)
      -- A bought animal is listed while still in transit (crate on its way, position not in any habitat). Wait
      -- until it has a habitat and address that habitat by its own position (ANI-01: guest shark never reached
      -- the host's aquarium). Untracked until then, so the next poll retries.
      local nHab = AssignedHabitat(animals, nEntityID)
      local hx, hy, hz = EntityPosCm(nHab)
      if bSp and IsSafeSpecies(sSp) and ax ~= nil and hx ~= nil then
        local bCOk, bContra = pcall(function()
          return animals.IsUsingContraceptive and animals:IsUsingContraceptive(nEntityID) == true or false
        end)
        s.nSeq = s.nSeq + 1
        local xRemote = s.tRemoteAdds[nEntityID] -- the friend's SyncUUID for it, or true
        s.tRemoteAdds[nEntityID] = nil
        local sSyncId = type(xRemote) == "string" and xRemote or string.format("%s_%d", sSp, s.nSeq)
        s.tHabitatKnown[nEntityID] = {sSyncId = sSyncId, sSpecies = sSp, bContra = bCOk and bContra == true,
          x = ax, y = ay, z = az}
        s.tBySyncId[sSyncId] = nEntityID
        local bEcho = TakeRemoteEcho("hab_add:" .. sSp, hx, hy, hz) or xRemote ~= nil
        local bNotMine = s.bGuestMirror and s.tNotMine[nEntityID]
        if not bEcho and not bNotMine then
          s.tHabitatKnown[nEntityID].nLocalAt = s.nClock
        end
        if s.bSending and not bNotMine and not Bridge.IsApplying() and not bEcho then
          local nGender, nAge = ReadAnimalGenderAge(animals, nEntityID)
          BuildSync.Count("sent animal add")
          Log(string.format("local habitat animal add %s (id %s) at (%.1f,%.1f,%.1f) habitat %s at (%.1f,%.1f,%.1f)",
            sSp, sSyncId, ax / 100, ay / 100, az / 100, tostring(nHab), hx / 100, hy / 100, hz / 100))
          Bridge.SendPacket(c_nAnimalEventPacket, nil, {
            k = "animal",
            op = "add",
            id = sSyncId,
            s = sSp,
            g = nGender,
            age = nAge,
            x = ax,
            y = ay,
            z = az,
            hx = hx,
            hy = hy,
            hz = hz,
          })
        end
      else
        NoteUntracked(nEntityID, bSp and sSp or nil, ax ~= nil, nHab, hx ~= nil)
      end
    else
      if ax ~= nil then
        tInfo.x, tInfo.y, tInfo.z = ax, ay, az
      end
      local bCOk, bContra = pcall(function()
        return animals.IsUsingContraceptive and animals:IsUsingContraceptive(nEntityID) == true or false
      end)
      if bCOk and (bContra == true) ~= tInfo.bContra then
        tInfo.bContra = bContra == true
        if s.bSending and not Bridge.IsApplying() and
          not TakeRemoteEcho("hab_contra:" .. tInfo.sSpecies, tInfo.x, tInfo.y, tInfo.z) then
          BuildSync.Count("sent animal contraceptive")
          Bridge.SendPacket(c_nAnimalEventPacket, nil, {
            k = "animal",
            op = "contraceptive",
            id = tInfo.sSyncId,
            s = tInfo.sSpecies,
            v = tInfo.bContra,
            x = tInfo.x,
            y = tInfo.y,
            z = tInfo.z,
          })
        end
      end
    end
  end
end

local Job_ApplyHabitatAnimal = function(_tData)
  if not IsSafeSpecies(_tData.s) then
    return
  end
  if _tData.op == "add" then
    if BuildSync.IsRetry() and IsSafeSyncId(_tData.id) and s.tBySyncId[_tData.id] ~= nil then
      BuildSync.Count("already there")
      return
    end
    local tWorld = api.world.GetWorldAPIs()
    local facilities = tWorld and tWorld.facilities
    if facilities == nil or facilities.CreateAnimalInHabitatAtTransform == nil then
      Log("remote animal add: facilities:CreateAnimalInHabitatAtTransform unavailable")
      return
    end
    local bAnchor = IsFinite(_tData.hx) and IsFinite(_tData.hy) and IsFinite(_tData.hz)
    local nHabEntityID = bAnchor and FindHabitatByAnchor(_tData.hx, _tData.hy, _tData.hz) or nil
    if nHabEntityID == nil and bAnchor then
      Log(string.format("remote animal add %s: no habitat within %d m of the sender's habitat at (%.1f,%.1f,%.1f) " ..
        "(%d habitats here); trying the animal position", _tData.s, c_nHabitatAnchorCm / 100, _tData.hx / 100,
        _tData.hy / 100, _tData.hz / 100, #ListHabitatEntities(tWorld)))
    end
    nHabEntityID = nHabEntityID or FindHabitatAt(_tData.x, _tData.y, _tData.z, bAnchor)
    if nHabEntityID == nil then
      Log(string.format("remote animal add %s: no habitat found near (%.1f,%.1f,%.1f)",
        _tData.s, _tData.x / 100, _tData.y / 100, _tData.z / 100))
      BuildSync.Fail("animal")
      return
    end
    local nGender = _tData.g == 1 and 1 or 0
    local nAge = _tData.age == 0 and 0 or 1
    local vPos = Vector3:new(_tData.x / 100, _tData.y / 100, _tData.z / 100)
    local hx, hy, hz = EntityPosCm(nHabEntityID)
    NoteRemote("hab_add:" .. _tData.s, hx or _tData.x, hy or _tData.y, hz or _tData.z)
    BuildSync.Breadcrumb("apply habitat animal add " .. _tData.s)
    Bridge.BeginApply()
    -- At the sender's spot when it lies in this habitat, else at the habitat's gate (vanilla debug spawn,
    -- habitatgateinfopopup.lua:414): a crate still at the gate or in transit is not inside the habitat.
    local bInside = false
    pcall(function()
      bInside = tWorld.habitat:GetHabitatContainingPoint(vPos, true, 3.0) == nHabEntityID
    end)
    local sHow = bInside and "at transform" or "at gate"
    local bOk, tRes = pcall(function()
      if bInside then
        return facilities:CreateAnimalInHabitatAtTransform(nHabEntityID, nGender, nAge, _tData.s,
          TransformQ.FromOrPos(Quaternion.Identity, vPos))
      end
      return facilities:CreateAnimalInHabitat(nHabEntityID, nGender, nAge, _tData.s)
    end)
    Bridge.EndApply()
    if bOk and type(tRes) == "table" then
      local tKeys = {}
      for k, v in pairs(tRes) do
        table.insert(tKeys, tostring(k) .. "=" .. tostring(v))
      end
      Log("remote animal add result (" .. sHow .. "): " .. table.concat(tKeys, ","))
    end
    if bOk then
      local nEnt = type(tRes) == "table" and (tRes.animalEntityID or tRes.nEntityID or tRes.entityID) or nil
      local sSyncId = IsSafeSyncId(_tData.id) and _tData.id or nil
      if nEnt ~= nil then
        -- Tracked by the poll once the engine lists it. Tracking it here made the next poll take the not yet listed
        -- animal for a removed one and send that removal back to its owner (live: mob_sync).
        s.tRemoteAdds[nEnt] = sSyncId or true
      end
      BuildSync.Count("applied animal add")
      Log(string.format("remote habitat animal add %s into habitat %s", _tData.s, tostring(nHabEntityID)))
    else
      BuildSync.Count("animal add failed")
      BuildSync.Fail("animal")
      Log("remote habitat animal add failed: " .. tostring(tRes))
    end
    return
  end
  local nTarget = FindHabitatAnimal(_tData.id, _tData.s, _tData.x, _tData.y, _tData.z)
  if nTarget == nil then
    Log("remote animal " .. tostring(_tData.op) .. ": no matching " .. _tData.s .. " found")
    return
  end
  local animals = api.world.GetWorldAPIs().animals
  if animals == nil then
    return
  end
  if _tData.op == "contraceptive" then
    NoteRemote("hab_contra:" .. _tData.s, _tData.x, _tData.y, _tData.z)
    Bridge.BeginApply()
    local bOk = pcall(animals.SetUsingContraceptive, animals, nTarget, _tData.v == true)
    Bridge.EndApply()
    if bOk then
      if s.tHabitatKnown[nTarget] ~= nil then
        s.tHabitatKnown[nTarget].bContra = _tData.v == true
        TakeRemoteEcho("hab_contra:" .. _tData.s, _tData.x, _tData.y, _tData.z) -- known now: nothing left to hide
      end
      BuildSync.Count("applied animal contraceptive")
    end
  elseif _tData.op == "remove" then
    NoteRemote("hab_rem:" .. _tData.s, _tData.x, _tData.y, _tData.z)
    Bridge.BeginApply()
    local bOk = pcall(animals.RemoveAnimal, animals, nTarget)
    Bridge.EndApply()
    if bOk then
      local tInfo = s.tHabitatKnown[nTarget]
      if tInfo ~= nil and s.tBySyncId[tInfo.sSyncId] == nTarget then
        s.tBySyncId[tInfo.sSyncId] = nil
      end
      if tInfo ~= nil then
        TakeRemoteEcho("hab_rem:" .. _tData.s, _tData.x, _tData.y, _tData.z) -- forgotten here: nothing left to hide
      end
      s.tHabitatKnown[nTarget] = nil
      s.tRemoving[nTarget] = true
      BuildSync.Count("applied animal remove")
    end
  end
end

-- Removes one exact animal here only (MobSync: the host does not have it); nothing is sent.
local Job_RemoveLocal = function(_nEntityID)
  local tInfo = s.tHabitatKnown[_nEntityID]
  if tInfo == nil then
    return
  end
  if s.tBySyncId[tInfo.sSyncId] == _nEntityID then
    s.tBySyncId[tInfo.sSyncId] = nil
  end
  s.tHabitatKnown[_nEntityID] = nil
  s.tRemoving[_nEntityID] = true
  local animals = api.world.GetWorldAPIs().animals
  Bridge.BeginApply()
  local bOk, sError = pcall(animals.RemoveAnimal, animals, _nEntityID)
  Bridge.EndApply()
  if not bOk then
    Log("local animal removal failed: " .. tostring(sError))
  end
end

-- An animal waits for its habitat's or exhibit's own jobs.
local c_nEventAreaCm = 300
local Queue = function(_d, _fnJob)
  local bAnchor = IsFinite(_d.hx) and IsFinite(_d.hz)
  BuildSync.QueueEvent(function() _fnJob(_d) end,
    BuildSync.AreaAround(bAnchor and _d.hx or _d.x, bAnchor and _d.hz or _d.z, c_nEventAreaCm))
end

local OnBornOrDied = function(_tMessages)
  for _, tMessage in ipairs(type(_tMessages) == "table" and _tMessages or {}) do
    if type(tMessage) == "table" and tMessage.nAnimalID ~= nil and s.bGuestMirror then
      s.tNotMine[tMessage.nAnimalID] = true
    end
  end
end

local c_tLifeMessages = {"MsgType_AnimalBornMessage", "MsgType_AnimalDiedMessage"}

-- ---- module API ------------------------------------------------------------------------------------------
AnimalSync.Install = function()
  if s.bInstalled then
    return
  end
  s.nStartedAt = s.nClock
  s.bHabitatSeeded = false
  s.nHabitatTimer = 0
  s.tRecentRemote = {}
  s.tExhibitAnimals = {}
  s.tHabitatKnown = {}
  s.tBySyncId = {}
  local nAddMsg = api.messaging.MsgType_ExhibitAnimalAddedMessage
  if nAddMsg ~= nil then
    s.fnAddedReceiver = function(_tMessages)
      local bOk, sError = pcall(OnExhibitAnimalAdded, _tMessages)
      if not bOk then
        Log("added receiver error: " .. tostring(sError))
      end
    end
    api.messaging.RegisterReceiver(nAddMsg, s.fnAddedReceiver)
  end
  local nRemMsg = api.messaging.MsgType_ExhibitAnimalRemovedMessage
  if nRemMsg ~= nil then
    s.fnRemovedReceiver = function(_tMessages)
      local bOk, sError = pcall(OnExhibitAnimalRemoved, _tMessages)
      if not bOk then
        Log("removed receiver error: " .. tostring(sError))
      end
    end
    api.messaging.RegisterReceiver(nRemMsg, s.fnRemovedReceiver)
  end
  for _, sName in ipairs(c_tLifeMessages) do
    if api.messaging[sName] ~= nil then
      api.messaging.RegisterReceiver(api.messaging[sName], OnBornOrDied)
    end
  end
  s.bInstalled = true
  Log("installed")
end

AnimalSync.Uninstall = function()
  if s.bInstalled then
    for _, sName in ipairs(c_tLifeMessages) do
      if api.messaging[sName] ~= nil then
        api.messaging.UnregisterReceiver(api.messaging[sName], OnBornOrDied)
      end
    end
  end
  if s.fnAddedReceiver ~= nil then
    api.messaging.UnregisterReceiver(api.messaging.MsgType_ExhibitAnimalAddedMessage, s.fnAddedReceiver)
    s.fnAddedReceiver = nil
  end
  if s.fnRemovedReceiver ~= nil then
    api.messaging.UnregisterReceiver(api.messaging.MsgType_ExhibitAnimalRemovedMessage, s.fnRemovedReceiver)
    s.fnRemovedReceiver = nil
  end
  s.bInstalled = false
end

AnimalSync.ResetSnapshot = function()
  s.tRecentRemote = {}
  s.tExhibitAnimals = {}
  s.tHabitatKnown = {}
  s.tBySyncId = {}
  s.tNotMine = {}
  s.tRemoving = {}
  s.tRemoteAdds = {}
  s.bHabitatSeeded = false
  s.nStartedAt = s.nClock
end

AnimalSync.Update = function(_nDt, _bSending)
  if not s.bInstalled then
    return
  end
  s.nClock = s.nClock + _nDt
  s.bSending = _bSending
  for i = #s.tRecentRemote, 1, -1 do
    if s.nClock - s.tRecentRemote[i].nTime > c_nEchoWindow then
      table.remove(s.tRecentRemote, i)
    end
  end
  if s.nClock < s.nStartedAt + c_nStartupIgnore then
    return
  end
  s.nHabitatTimer = s.nHabitatTimer + _nDt
  if s.nHabitatTimer >= c_nHabitatPollInterval and not Bridge.IsApplying() then -- else it would forget own changes unsent
    s.nHabitatTimer = 0
    pcall(PollHabitatAnimals)
  end
end

AnimalSync.IsSeeded = function()
  return s.bHabitatSeeded
end

AnimalSync.SetGuestMirror = function(_bOn)
  s.bGuestMirror = _bOn == true
  s.tNotMine = {}
end

AnimalSync.IsTracked = function(_nEntityID)
  return s.tHabitatKnown[_nEntityID] ~= nil
end

AnimalSync.GetSyncId = function(_nEntityID)
  return s.tHabitatKnown[_nEntityID] and s.tHabitatKnown[_nEntityID].sSyncId or nil
end

-- The host's SyncUUID for this player's copy, so contraceptive / remove events reach the right animal.
AnimalSync.BindSyncId = function(_nEntityID, _sSyncId)
  local tInfo = s.tHabitatKnown[_nEntityID]
  if tInfo == nil or not IsSafeSyncId(_sSyncId) or tInfo.sSyncId == _sSyncId then
    return
  end
  if s.tBySyncId[tInfo.sSyncId] == _nEntityID then
    s.tBySyncId[tInfo.sSyncId] = nil
  end
  local nOther = s.tBySyncId[_sSyncId]
  if nOther ~= nil and s.tHabitatKnown[nOther] ~= nil then
    s.nSeq = s.nSeq + 1
    s.tHabitatKnown[nOther].sSyncId = string.format("%s_x%d", s.tHabitatKnown[nOther].sSpecies, s.nSeq)
    s.tBySyncId[s.tHabitatKnown[nOther].sSyncId] = nOther
  end
  tInfo.sSyncId = _sSyncId
  s.tBySyncId[_sSyncId] = _nEntityID
end

-- Added by this player a moment ago: the host may not have it yet.
AnimalSync.IsRecentLocal = function(_nEntityID)
  local tInfo = s.tHabitatKnown[_nEntityID]
  return tInfo ~= nil and tInfo.nLocalAt ~= nil and s.nClock - tInfo.nLocalAt < c_nRecentLocal
end

-- gender, age (0 juvenile, 1 adult), habitat anchor x, y, z (cm, nil without a habitat).
AnimalSync.Describe = function(_nEntityID)
  local animals = api.world.GetWorldAPIs().animals
  local nGender, nAge = ReadAnimalGenderAge(animals, _nEntityID)
  local hx, hy, hz = EntityPosCm(AssignedHabitat(animals, _nEntityID))
  return nGender, nAge, hx, hy, hz
end

AnimalSync.RemoveLocal = function(_nEntityID)
  BuildSync.QueueJob(function() Job_RemoveLocal(_nEntityID) end)
end

AnimalSync.HasSyncId = function(_sSyncId)
  return s.tBySyncId[_sSyncId] ~= nil
end

AnimalSync.OnPacket = function(_tMsg)
  if _tMsg.nType ~= c_nAnimalEventPacket or type(_tMsg.tData) ~= "table" then
    return false
  end
  local d = _tMsg.tData
  if d.k == "exhibit" then
    if not (IsFinite(d.x) and IsFinite(d.y) and IsFinite(d.z)) then
      Log("exhibit animal packet without position dropped")
      return true
    end
    if d.op == "add" then
      Queue(d, Job_ApplyExhibitAdd)
    elseif d.op == "remove" then
      Queue(d, Job_ApplyExhibitRemove)
    else
      Log("unknown exhibit animal op " .. tostring(d.op))
    end
    return true
  elseif d.k == "animal" then
    if not (IsFinite(d.x) and IsFinite(d.y) and IsFinite(d.z)) then
      return true
    end
    if d.op == "add" or d.op == "contraceptive" or d.op == "remove" then
      Queue(d, Job_ApplyHabitatAnimal)
    end
    return true
  end
  return false
end
