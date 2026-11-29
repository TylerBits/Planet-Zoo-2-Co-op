-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): batch 3 animals & staff (ANI-01/02, NPC-01).
-- Solo host with loopback, so every sent 0x30 comes back as the friend's packet 50 m east:
--   as_staff_hire_send  a keeper hired the way StaffPlacementMode does it (preview prefab, then placed and
--                       unsuspended; no remote apply) must go out as a 0x30 hire and land as a second keeper 50 m east.
--   as_staff_fire_send  firing that keeper locally must go out as a 0x30 fire that fires the mirrored copy.
--   as_habitat_apis     the habitat enumerators and assigned-habitat lookup the animal add path now relies on run in
--                       retail; a remote add into a park without that habitat is refused cleanly (no spawn, no crash).
local global = _G
local api = global.api
local string = global.string
local math = global.math
local table = global.table
local ipairs = global.ipairs
local pairs = global.pairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_nMirrorDxM = 50 -- Bridge c_nLoopOffsetCm
local c_nNearM = 3.0
local c_nTimeout = 12.0

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.as, s.ac = nil, nil -- per-run state (Register runs once per Autotest.Start)

  local AllStaff = function()
    local bOk, t = pcall(function() return api.world.GetWorldAPIs().staff:GetAllStaffEntities() end)
    return (bOk and type(t) == "table") and t or {}
  end

  local Pos = function(_nEnt)
    local bOk, x, y, z = pcall(function()
      local v = api.world.GetWorldAPIs().transform:CalculateWorldTransform(_nEnt):GetPos()
      return v:GetX(), v:GetY(), v:GetZ()
    end)
    if bOk and type(x) == "number" then
      return x, y, z
    end
    return nil
  end

  local IsAlive = function(_nEnt)
    for _, n in ipairs(AllStaff()) do
      if n == _nEnt then
        local bFired = false
        pcall(function() bFired = api.world.GetWorldAPIs().staff:WasStaffMemberFired(_nEnt) == true end)
        return not bFired
      end
    end
    return false
  end

  -- Living staff other than _nSkip within c_nNearM (xz) of the point.
  local StaffNear = function(_x, _z, _nSkip)
    for _, n in ipairs(AllStaff()) do
      if n ~= _nSkip and IsAlive(n) then
        local x, _, z = Pos(n)
        if x ~= nil and (x - _x) ^ 2 + (z - _z) ^ 2 <= c_nNearM * c_nNearM then
          return n
        end
      end
    end
    return nil
  end

  local StepStaff = function()
    local as = s.as
    local tWorld = api.world.GetWorldAPIs()
    if as == nil then
      -- StaffSync ignores staff messages for 5 s after a park load, then seeds what exists as pre-existing staff.
      if not require("PZ2Coop.StaffSync").IsSeeded() then
        if s.nStageTime >= 20.0 then
          Record("as_staff_hire_send", false, "staff sync never seeded")
          SetStage("as_habitat")
        end
        return
      end
      local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
      local x, z = vCam:GetX() - 60, vCam:GetZ() + 20
      as = {x = x, z = z, y = H.RaycastGroundY(x, z, 0), sPhase = "spawn", nAt = s.nStageTime, nStaff0 = #AllStaff()}
      s.as = as
      -- StaffPlacementMode.TransitionIn (editors.staff.staffplacementmode.lua:72), outside any remote apply. Born at
      -- the spot: outside the placement tool StaffSync sends a ghost still at 0,0,0 after 2 s, and the prefab can
      -- take longer than that to complete (live run 3).
      local Vector3, TransformQ = require("Vector3"), require("TransformQ")
      as.token = api.entity.CreateRequestCompletionToken()
      as.nEnt = api.entity.InstantiatePrefab("Keeper", nil, as.token, TransformQ.Identity:WithPos(Vector3:new(x, as.y, z)),
        nil, nil, {CompletionToken = as.token, IsPreview = true, Suspended = true})
      Log("as: local keeper prefab " .. tostring(as.nEnt) .. " at " .. string.format("%.1f,%.1f,%.1f", x, as.y, z))
      return
    end
    local nT = s.nStageTime - as.nAt
    if as.sPhase == "spawn" then
      if api.entity.HaveRequestsCompleted(as.token) then
        -- StaffPlacementMode._CommitStaffMember (:310): position, unsuspend, find work.
        local Vector3 = require("Vector3")
        tWorld.transform:SetPosition(as.nEnt, Vector3:new(as.x, as.y, as.z))
        tWorld.staff:SetStaffMemberSuspended(as.nEnt, false)
        pcall(function() tWorld.staff:IncreasePriorityOfNearestApplicableJobInRange(as.nEnt) end)
        as.sPhase, as.nAt = "hired", s.nStageTime
      elseif nT >= c_nTimeout then
        Record("as_staff_hire_send", false, "keeper prefab never completed")
        SetStage("as_habitat")
      end
    elseif as.sPhase == "hired" then
      as.nMirror = as.nMirror or StaffNear(as.x + c_nMirrorDxM, as.z, as.nEnt)
      if as.nMirror ~= nil or nT >= c_nTimeout then
        local nStaff = #AllStaff()
        Record("as_staff_hire_send", as.nMirror ~= nil and IsAlive(as.nEnt) and nStaff == as.nStaff0 + 2,
          string.format("staff=%d->%d mirror=%s original=%s t=%.1fs", as.nStaff0, nStaff, tostring(as.nMirror),
            tostring(IsAlive(as.nEnt)), nT))
        if as.nMirror == nil then
          SetStage("as_habitat")
          return
        end
        -- A player firing their own keeper (staffutils.lua FireStaffMember), outside any remote apply.
        tWorld.staff:FireStaffMember(as.nEnt)
        as.sPhase, as.nAt = "fired", s.nStageTime
      end
    elseif as.sPhase == "fired" then
      local bMirrorGone = not IsAlive(as.nMirror)
      if bMirrorGone or nT >= c_nTimeout then
        Record("as_staff_fire_send", bMirrorGone and not IsAlive(as.nEnt),
          string.format("mirror=%s mirrorAlive=%s originalAlive=%s t=%.1fs", tostring(as.nMirror),
            tostring(not bMirrorGone), tostring(IsAlive(as.nEnt)), nT))
        SetStage("as_habitat")
      end
    end
  end

  -- Retail API sanity for the animal add path, plus a refused remote add (this park has no habitat 500 m away).
  local StepHabitat = function()
    local as = s.as or {}
    s.as = as
    local tWorld = api.world.GetWorldAPIs()
    if as.nHabAt == nil then
      local tProbe = {}
      local bFac, tFac = pcall(function() return tWorld.facilities:GetAllHabitatsEntityIDs() end)
      local bHab, tHab = pcall(function() return tWorld.habitat:GetHabitats() end)
      local bAll, tAll = pcall(function()
        local dh = tWorld.animalsDataHelpers
        return dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)
      end)
      table.insert(tProbe, "facHabs=" .. (bFac and type(tFac) == "table" and #tFac or tostring(tFac)))
      table.insert(tProbe, "habitats=" .. (bHab and type(tHab) == "table" and #tHab or tostring(tHab)))
      table.insert(tProbe, "habitatAnimals=" .. (bAll and type(tAll) == "table" and #tAll or tostring(tAll)))
      local bAssigned = true
      if bAll and type(tAll) == "table" and #tAll > 0 then
        bAssigned = pcall(tWorld.animals.GetAssignedHabitatEntityID, tWorld.animals, tAll[1])
      end
      table.insert(tProbe, "assignedHabitatCall=" .. tostring(bAssigned))
      as.sProbe = table.concat(tProbe, " ")
      as.bApis = bFac and bHab and bAll and type(tFac) == "table" and type(tHab) == "table" and bAssigned
      as.nAnimals0 = (bAll and type(tAll) == "table") and #tAll or -1
      as.nHabAt = s.nStageTime
      local x, z = as.x or 0, (as.z or 0) + 500
      require("PZ2Coop.AnimalSync").OnPacket({nType = 0x30, tData = {k = "animal", op = "add", id = "AT_Shark_1",
        s = "Shark", g = 0, age = 1, x = math.floor(x * 100), y = 0, z = math.floor(z * 100),
        hx = math.floor(x * 100), hy = 0, hz = math.floor(z * 100)}})
      return
    end
    if s.nStageTime - as.nHabAt >= 2.0 then
      local bAll, tAll = pcall(function()
        local dh = tWorld.animalsDataHelpers
        return dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)
      end)
      local nAnimals = (bAll and type(tAll) == "table") and #tAll or -1
      local bNoHabitats = string.find(as.sProbe, "facHabs=0 habitats=0", 1, true) ~= nil
      -- With habitats present the add may legitimately land in one; only the habitat-less refusal is asserted.
      local bRefused = not bNoHabitats or nAnimals == as.nAnimals0
      Record("as_habitat_apis", as.bApis == true and bRefused,
        as.sProbe .. string.format(" animals=%d->%d", as.nAnimals0, nAnimals))
      SetStage("cleanup")
    end
  end

  -- Habitat animals of one species assigned to one habitat (AnimalListType_Habitat + GetAssignedHabitatEntityID).
  local HabitatAnimals = function(_nHab, _sSpecies)
    local tWorld = api.world.GetWorldAPIs()
    local dh, an = tWorld.animalsDataHelpers, tWorld.animals
    local tOut = {}
    for _, n in ipairs(dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)) do
      if an:GetAssignedHabitatEntityID(n) == _nHab and an:GetSpecies(n) == _sSpecies then
        tOut[n] = true
      end
    end
    return tOut
  end

  local Count = function(_t)
    local n = 0
    for _ in pairs(_t) do
      n = n + 1
    end
    return n
  end

  -- animal_career (Career_Zoo_01_01 has habitats + animals): an animal that arrives in a habitat outside any
  -- remote apply (a delivery, as after a purchase) must be sent, land once more in the same habitat through the
  -- friend's route (loopback, habitat addressed by its anchor) and not be echoed back. ANI-01.
  local StepAnimalAdd = function()
    local tWorld = api.world.GetWorldAPIs()
    local ac = s.ac
    if ac == nil then
      -- AnimalSync's first poll (5 s after a park load) seeds every animal already there as pre-existing.
      if not require("PZ2Coop.AnimalSync").IsSeeded() then
        if s.nStageTime >= 20.0 then
          Record("ac_habitat_add_send", false, "animal sync never seeded")
          SetStage("cleanup")
        end
        return
      end
      local dh, an = tWorld.animalsDataHelpers, tWorld.animals
      local nPick, sSpecies = nil, nil
      for _, n in ipairs(dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)) do
        local x, _, z = Pos(n)
        local nHab = an:GetAssignedHabitatEntityID(n)
        if nHab ~= nil and x ~= nil and (x ~= 0 or z ~= 0) then
          nPick, sSpecies = nHab, an:GetSpecies(n)
          break
        end
      end
      if nPick == nil then
        Record("ac_habitat_add_send", false, "no habitat animal in this park (needs the Career zoo)")
        SetStage("cleanup")
        return
      end
      ac = {nHab = nPick, sSpecies = sSpecies, t0 = HabitatAnimals(nPick, sSpecies), nAt = s.nStageTime}
      s.ac = ac
      ac.n0 = Count(ac.t0)
      -- Vanilla debug "spawn at gate" call (habitatgateinfopopup.lua:414), outside any remote apply.
      tWorld.facilities:CreateAnimalInHabitat(nPick, 0, 0, sSpecies)
      Log(string.format("ac: spawned local %s in habitat %s (had %d)", sSpecies, tostring(nPick), ac.n0))
      return
    end
    local nT = s.nStageTime - ac.nAt
    local tNow = HabitatAnimals(ac.nHab, ac.sSpecies)
    local nNow = Count(tNow)
    if ac.nReachedAt == nil and nNow >= ac.n0 + 2 then
      ac.nReachedAt = nT
    end
    -- 4 s after the mirrored copy landed: still exactly two new animals (no echo of the copy).
    if (ac.nReachedAt ~= nil and nT - ac.nReachedAt >= 4.0) or nT >= 30.0 then
      Record("ac_habitat_add_send", ac.nReachedAt ~= nil and nNow == ac.n0 + 2,
        string.format("species=%s habitat=%s animals=%d->%d reachedAt=%s t=%.1fs", ac.sSpecies, tostring(ac.nHab),
          ac.n0, nNow, tostring(ac.nReachedAt), nT))
      -- Leave the career zoo as it was: no mirror, and the removals sent nowhere.
      Bridge.SetLoopback(false)
      for n in pairs(tNow) do
        if not ac.t0[n] then
          pcall(tWorld.animals.RemoveAnimal, tWorld.animals, n)
        end
      end
      SetStage("cleanup")
    end
  end

  return {
    as_staff = StepStaff,
    as_habitat = StepHabitat,
    ac_add = StepAnimalAdd,
  }
end
