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
local next = global.next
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
  s.as, s.ah, s.ac, s.ae, s.aw = nil, nil, nil, nil, nil -- per-run state (Register runs once per Autotest.Start)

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

  -- Living staff other than _nSkip (and not in _tSkipSet) within c_nNearM (xz) of the point.
  local StaffNear = function(_x, _z, _nSkip, _tSkipSet)
    for _, n in ipairs(AllStaff()) do
      if n ~= _nSkip and (_tSkipSet == nil or not _tSkipSet[n]) and IsAlive(n) then
        local x, _, z = Pos(n)
        if x ~= nil and (x - _x) ^ 2 + (z - _z) ^ 2 <= c_nNearM * c_nNearM then
          return n
        end
      end
    end
    return nil
  end

  local FindOnPathSpot = function(_tWorld)
    local Vector3 = require("Vector3")
    local IsOnPath = function(_x, _y, _z)
      local bOk, bOn = pcall(api.crowdsimulation.IsPointOnPath, Vector3:new(_x, _y, _z))
      return bOk and bOn == true
    end
    for _, nId in ipairs(AllStaff()) do
      local sx, sy, sz = Pos(nId)
      if sx ~= nil and IsOnPath(sx, sy, sz) then
        return sx, sy, sz
      end
    end
    local ScanAround = function(_cx, _cy, _cz, _nMaxR, _nStep)
      for r = 0, _nMaxR, _nStep do
        local nAngles = r == 0 and 1 or 8
        for a = 0, nAngles - 1 do
          local ang = a * (math.pi / 4)
          local tx, tz = _cx + math.cos(ang) * r, _cz + math.sin(ang) * r
          local ty = H.RaycastGroundY(tx, tz, _cy or 0)
          if IsOnPath(tx, ty, tz) then
            return tx, ty, tz
          end
          if _cy ~= nil and math.abs(ty - _cy) > 0.25 and IsOnPath(tx, _cy, tz) then
            return tx, _cy, tz
          end
        end
      end
      return nil
    end
    local tAnchors = {}
    if _tWorld.park ~= nil then
      if _tWorld.park.GetParkEntrances ~= nil then
        local bOk, tEnts = pcall(_tWorld.park.GetParkEntrances, _tWorld.park)
        if bOk and type(tEnts) == "table" then
          for _, nId in ipairs(tEnts) do
            local ex, ey, ez = Pos(nId)
            if ex ~= nil then table.insert(tAnchors, {ex, ey, ez}) end
          end
        end
      end
      if _tWorld.park.GetSpawnPoints ~= nil then
        local bOk, tPts = pcall(_tWorld.park.GetSpawnPoints, _tWorld.park)
        if bOk and type(tPts) == "table" then
          for _, nId in ipairs(tPts) do
            local ex, ey, ez = Pos(nId)
            if ex ~= nil then table.insert(tAnchors, {ex, ey, ez}) end
          end
        end
      end
      if _tWorld.park.GetParkEntranceFocus ~= nil then
        local bOk, vFocus = pcall(_tWorld.park.GetParkEntranceFocus, _tWorld.park)
        if bOk and vFocus ~= nil then
          local fx, fy, fz = vFocus:GetX(), vFocus:GetY(), vFocus:GetZ()
          if type(fx) == "number" then table.insert(tAnchors, {fx, fy, fz}) end
        end
      end
    end
    for _, a in ipairs(tAnchors) do
      local px, py, pz = ScanAround(a[1], a[2], a[3], 60, 2)
      if px ~= nil then return px, py, pz end
    end
    local bCamOk, vCam = pcall(function() return _tWorld.CameraModeManager:GetPosYPRZoom() end)
    if bCamOk and vCam ~= nil then
      local px, py, pz = ScanAround(vCam:GetX(), vCam:GetY(), vCam:GetZ(), 80, 4)
      if px ~= nil then return px, py, pz end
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
      local Vector3, TransformQ = require("Vector3"), require("TransformQ")
      -- Pick a local spawn spot whose +50 m loopback mirror lands on a valid path (Job_ApplyHire requires IsPointOnPath).
      local sx, sy, sz = FindOnPathSpot(tWorld)
      local x, y, z = nil, nil, nil
      if sx ~= nil then
        x, y, z = sx - c_nMirrorDxM, sy, sz
      else
        x, z = vCam:GetX() - 60, vCam:GetZ() + 20
        y = H.RaycastGroundY(x, z, 0)
      end
      local tPreStaff = {}
      local tAll0 = AllStaff()
      for _, nId in ipairs(tAll0) do
        tPreStaff[nId] = true
      end
      as = {x = x, z = z, y = y, sPhase = "spawn", nAt = s.nStageTime, nStaff0 = #tAll0, tPreStaff = tPreStaff}
      s.as = as
      -- StaffPlacementMode.TransitionIn (editors.staff.staffplacementmode.lua:72), outside any remote apply. Born at
      -- the spot so StaffSync immediately sees a valid non-origin position once unsuspended.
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
      as.nMirror = as.nMirror or StaffNear(as.x + c_nMirrorDxM, as.z, as.nEnt, as.tPreStaff)
      if as.nMirror ~= nil or nT >= c_nTimeout then
        local nStaff = #AllStaff()
        Record("as_staff_hire_send", as.nMirror ~= nil and IsAlive(as.nEnt) and nStaff == as.nStaff0 + 2,
          string.format("staff=%d->%d mirror=%s original=%s t=%.1fs", as.nStaff0, nStaff, tostring(as.nMirror),
            tostring(IsAlive(as.nEnt)), nT))
        if as.nMirror == nil then
          SetStage("as_staff_harden")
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
        -- NPC-04: the vanilla Rehire button (staffinfopopup.lua:98) revives the same entity; the friend needs a new copy.
        as.tBeforeRehire = {}
        for _, n in ipairs(AllStaff()) do as.tBeforeRehire[n] = true end
        pcall(function() tWorld.staff:RehireStaffMember(as.nEnt) end)
        as.sPhase, as.nAt = "rehired", s.nStageTime
      end
    elseif as.sPhase == "rehired" then
      local nCopy = nil
      local ox, _, oz = Pos(as.nEnt)
      if ox ~= nil and IsAlive(as.nEnt) then
        nCopy = StaffNear(ox + c_nMirrorDxM, oz, as.nEnt, as.tBeforeRehire)
      end
      if nCopy ~= nil or nT >= c_nTimeout then
        Record("as_staff_rehire_send", nCopy ~= nil and IsAlive(as.nEnt),
          string.format("copy=%s originalAlive=%s t=%.1fs", tostring(nCopy), tostring(IsAlive(as.nEnt)), nT))
        SetStage("as_staff_harden")
      end
    end
  end

  -- BUG-02 reproduce-first: remote staff hire hardening (valid on-path rapid hires vs off-path & origin rejection).
  local StepStaffHarden = function()
    local tWorld = api.world.GetWorldAPIs()
    local StaffSync = require("PZ2Coop.StaffSync")
    local Vector3 = require("Vector3")
    local ah = s.ah
    if ah == nil then
      local IsOnPath = function(_x, _y, _z)
        local bOk, bOn = pcall(api.crowdsimulation.IsPointOnPath, Vector3:new(_x, _y, _z))
        return bOk and bOn == true
      end
      -- Find a valid on-path position (prefer an existing staff member's spot, else entrance / camera scan).
      local px, py, pz = FindOnPathSpot(tWorld)
      -- Find a guaranteed off-path position (no path within 6 m radius either).
      local ox, oy, oz = 450, 0, 450
      if IsOnPath(ox, oy, oz) then
        ox, oy, oz = -450, 0, -450
      end
      ah = {
        px = px, py = py, pz = pz,
        ox = ox, oy = oy, oz = oz,
        nStaff0 = #AllStaff(),
        nAt = s.nStageTime,
        bOriginOnPath = IsOnPath(0, 0, 0),
      }
      s.ah = ah
      if px == nil then
        Record("as_staff_hire_hardening", false, "could not find any valid path position in park")
        SetStage("as_habitat")
        return
      end
      -- 1) Origin (0,0,0) - must be rejected if off-path
      StaffSync.OnPacket({nType = 0x30, tData = {
        k = "staff", op = "hire", t = "Keeper", id = "AT_Harden_Zero",
        x = 0, y = 0, z = 0,
      }})
      -- 2) Off-path position - must be rejected cleanly without spawning or crashing
      StaffSync.OnPacket({nType = 0x30, tData = {
        k = "staff", op = "hire", t = "Keeper", id = "AT_Harden_OffPath",
        x = math.floor(ox * 100 + 0.5), y = math.floor(oy * 100 + 0.5), z = math.floor(oz * 100 + 0.5),
      }})
      -- 3 & 4) Two rapid consecutive valid hires on the path
      local cmx, cmy, cmz = math.floor(px * 100 + 0.5), math.floor(py * 100 + 0.5), math.floor(pz * 100 + 0.5)
      StaffSync.OnPacket({nType = 0x30, tData = {
        k = "staff", op = "hire", t = "Keeper", id = "AT_Harden_K1",
        x = cmx, y = cmy, z = cmz,
      }})
      StaffSync.OnPacket({nType = 0x30, tData = {
        k = "staff", op = "hire", t = "Mechanic", id = "AT_Harden_M1",
        x = cmx, y = cmy, z = cmz,
      }})
      Log(string.format("as_harden: injected 4 hires (path=%.1f,%.1f,%.1f off=%.1f,%.1f,%.1f)", px, py, pz, ox, oy, oz))
      return
    end
    local nT = s.nStageTime - ah.nAt
    local bK1 = StaffSync.HasSyncId("AT_Harden_K1")
    local bM1 = StaffSync.HasSyncId("AT_Harden_M1")
    local bZero = StaffSync.HasSyncId("AT_Harden_Zero")
    local bOff = StaffSync.HasSyncId("AT_Harden_OffPath")
    local BuildSync = require("PZ2Coop.BuildSync")
    if (bK1 and bM1 and BuildSync.IsIdle() and nT >= 1.5) or nT >= c_nTimeout then
      local nStaff = #AllStaff()
      local bZeroOk = ah.bOriginOnPath or not bZero
      local bOffOk = not bOff
      local bCountOk = (nStaff == ah.nStaff0 + 2) or (ah.bOriginOnPath and nStaff == ah.nStaff0 + 3)
      Record("as_staff_hire_hardening", bK1 and bM1 and bZeroOk and bOffOk and bCountOk,
        string.format("k1=%s m1=%s zero=%s(onPath=%s) offPath=%s staff=%d->%d t=%.1fs",
          tostring(bK1), tostring(bM1), tostring(bZero), tostring(ah.bOriginOnPath),
          tostring(bOff), ah.nStaff0, nStaff, nT))
      SetStage("as_uniform")
    end
  end

  -- Uniform colours through the retail staff API: one group and one staff member, applied as a friend's packet.
  local StepUniform = function()
    local StaffSync = require("PZ2Coop.StaffSync")
    local staff = api.world.GetWorldAPIs().staff
    local au = s.au
    local Red = function(_tData)
      local v = _tData[1].vColour
      return math.abs(v:GetX() - 1) < 0.01 and v:GetY() < 0.01
    end
    if au == nil then
      au = {nAt = s.nStageTime}
      s.au = au
      local nType = staff.FlexiColourStaffType_Keeper
      local sTag = next(staff:GetFlexiColourForStaffType(nType))
      StaffSync.OnPacket({nType = 0x30, tData = {k = "staff", op = "colour", st = "Keeper", tag = sTag, r = 1, g = 0, b = 0}})
      au.bType = Red(staff:GetFlexiColourForStaffType(nType)[sTag])
      staff:ResetFlexiColourForStaffType(nType, sTag)
      for _, nEntityID in ipairs(staff:GetAllStaffEntities()) do
        local tColours = StaffSync.GetType(nEntityID) ~= nil and staff:GetMaterialCustomisationData(nEntityID) or nil
        au.sTag = type(tColours) == "table" and next(tColours) or nil
        if au.sTag ~= nil then
          au.nEntity = nEntityID
          StaffSync.OnPacket({nType = 0x30, tData = {k = "staff", op = "colour", h = nEntityID,
            t = StaffSync.GetType(nEntityID), tag = au.sTag, r = 1, g = 0, b = 0}})
          break
        end
      end
      return
    end
    local bMember = au.nEntity ~= nil and Red(staff:GetMaterialCustomisationData(au.nEntity)[au.sTag])
    if bMember or s.nStageTime - au.nAt >= c_nTimeout then
      Record("as_uniform_colour", au.bType and bMember,
        string.format("type=%s member=%s entity=%s", tostring(au.bType), tostring(bMember), tostring(au.nEntity)))
      SetStage("as_habitat")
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
      -- animal_aquarium_career: only an aquarium (habitat:IsAquarium on the assigned habitat, animalinfopopup.lua:706).
      local bAquarium = s.tPlan.aquarium == true
      for _, n in ipairs(dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)) do
        local x, _, z = Pos(n)
        local nHab = an:GetAssignedHabitatEntityID(n)
        if nHab ~= nil and x ~= nil and (x ~= 0 or z ~= 0) and (not bAquarium or tWorld.habitat:IsAquarium(nHab) == true) then
          nPick, sSpecies = nHab, an:GetSpecies(n)
          break
        end
      end
      if nPick == nil then
        Record("ac_habitat_add_send", false, bAquarium and "no aquarium animal in this park (needs Career_Zoo_02_02)"
          or "no habitat animal in this park (needs the Career zoo)")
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
    if ac.nShoalAt ~= nil then
      -- ANI-06: shoal fish round. Loopback stayed off while the first round's removals were polled.
      if s.nStageTime < ac.nShoalAt then
        return
      end
      ac.nShoalAt = nil
      local db = api.database
      local ps = db.GetPreparedStatementInstance("ShoalFish", "GetShoalSpecies")
      db.BindComplete(ps)
      db.Step(ps)
      local tRows = db.GetAllResults(ps, false)
      ac.sSpecies = tRows[1][1]
      ac.sCheck = "ac_shoal_add_send"
      ac.t0 = HabitatAnimals(ac.nHab, ac.sSpecies)
      ac.n0, ac.nAt, ac.nReachedAt = Count(ac.t0), s.nStageTime, nil
      Bridge.SetLoopback(true)
      tWorld.facilities:CreateAnimalInHabitat(ac.nHab, 0, 0, ac.sSpecies)
      Log(string.format("ac: spawned local shoal %s in habitat %s (had %d)", ac.sSpecies, tostring(ac.nHab), ac.n0))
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
      Record(ac.sCheck or "ac_habitat_add_send", ac.nReachedAt ~= nil and nNow == ac.n0 + 2,
        string.format("species=%s habitat=%s aquarium=%s animals=%d->%d reachedAt=%s t=%.1fs", ac.sSpecies,
          tostring(ac.nHab), tostring(tWorld.habitat:IsAquarium(ac.nHab)), ac.n0, nNow, tostring(ac.nReachedAt), nT))
      -- Leave the career zoo as it was: no mirror, and the removals sent nowhere.
      Bridge.SetLoopback(false)
      for n in pairs(tNow) do
        if not ac.t0[n] then
          pcall(tWorld.animals.RemoveAnimal, tWorld.animals, n)
        end
      end
      if s.tPlan.aquarium == true and ac.sCheck == nil then
        ac.nShoalAt = s.nStageTime + 3.0
        return
      end
      SetStage(s.tPlan.aquarium == true and "cleanup" or "ac_enrich")
    end
  end

  -- Placement parts named _sName within 2.5 m (xz) of the point.
  local PartsNear = function(_sName, _x, _y, _z)
    local Vector3 = require("Vector3")
    local tWorld = api.world.GetWorldAPIs()
    local sp, pup = tWorld.spatial, tWorld.scenery_puppets
    local n = 0
    for _, e in ipairs(sp:SphereQuery(Vector3:new(_x, _y, _z), 2.5, sp.Flag_Scenery, 0, 64) or {}) do
      local bOk, nPid = pcall(pup.EntityIDToPlacementID, pup, e)
      if bOk and nPid ~= nil and tWorld.placement:GetPartResourceName(nPid) == _sName then
        n = n + 1
      end
    end
    return n
  end

  -- ANI-04: food enrichment (en_melon, a placement part from the habitat browser's food category) committed by
  -- the player inside a habitat must be sent, land once at the friend's copy (50 m east) and not come back.
  local c_sFood = "en_melon"
  local StepEnrich = function()
    local tWorld = api.world.GetWorldAPIs()
    local ae = s.ae
    if ae == nil then
      local ac = s.ac or {}
      local x, _, z = Pos(next(ac.t0 or {}) or 0)
      if x == nil then
        Record("ac_food_enrichment_send", false, "no habitat animal to place food next to")
        SetStage("cleanup")
        return
      end
      x, z = x + 3, z + 3
      ae = {x = x, z = z, y = H.RaycastGroundY(x, z, 0), nAt = s.nStageTime}
      ae.yM = H.RaycastGroundY(x + c_nMirrorDxM, z, 0)
      s.ae = ae
      ae.n0, ae.nM0 = PartsNear(c_sFood, x, ae.y, z), PartsNear(c_sFood, x + c_nMirrorDxM, ae.yM, z)
      Bridge.SetLoopback(true)
      -- The player's commit through the active editor (the route SubmodePlacement commits through), with the
      -- Career tutorial restriction lifted as for a player who has the item unlocked.
      local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
      local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
      local BaseEditMode = require("Editors.Shared.BaseEditMode")
      local mode = tWorld.ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
      local ed = tWorld.editors
      local bTut = ed:GetIsTutorialActive() == true
      ae.bQueued = mode:RequestUndoOperation(function(clh)
        ed:SetIsTutorialActive(false)
        local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, c_sFood)
        mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(x, ae.y, z)), {})
      end, true, function()
        if bTut then
          ed:SetIsTutorialActive(true)
        end
      end)
      Log(string.format("ac: local %s at %.1f,%.1f,%.1f queued=%s", c_sFood, x, ae.y, z, tostring(ae.bQueued)))
      return
    end
    local nT = s.nStageTime - ae.nAt
    if ae.sPhase == "remove" then
      if nT >= 3.0 then
        SetStage("ac_walk")
      end
      return
    end
    local nLocal = PartsNear(c_sFood, ae.x, ae.y, ae.z) - ae.n0
    local nMirror = PartsNear(c_sFood, ae.x + c_nMirrorDxM, ae.yM, ae.z) - ae.nM0
    if ae.nReachedAt == nil and nMirror >= 1 then
      ae.nReachedAt = nT
    end
    if (ae.nReachedAt ~= nil and nT - ae.nReachedAt >= 3.0) or nT >= 20.0 then
      Record("ac_food_enrichment_send", ae.nReachedAt ~= nil and nLocal == 1 and nMirror == 1,
        string.format("local=%d mirror=%d reachedAt=%s t=%.1fs", nLocal, nMirror, tostring(ae.nReachedAt), nT))
      -- Leave the career zoo as it was: both melons removed through the remote delete route, sent nowhere (the
      -- mirrored copy keeps the sender's height).
      Bridge.SetLoopback(false)
      local BuildSync = require("PZ2Coop.BuildSync")
      for _, x in ipairs({ae.x, ae.x + c_nMirrorDxM}) do
        BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = c_sFood, h = 0, r = 250, x = math.floor(x * 100 + 0.5),
          y = math.floor(ae.y * 100 + 0.5), z = math.floor(ae.z * 100 + 0.5)}})
      end
      ae.sPhase, ae.nAt = "remove", s.nStageTime
    end
  end

  -- ANI-04/05 in 2-PC: the host on foot (Explore) has EmptyEditMode as its editor, which never runs a request, so
  -- every friend's single part (food enrichment, feeders, toys, props) waited 30 s and was dropped.
  local StepWalk = function()
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    local aw = s.aw
    if aw == nil then
      local ae = s.ae or {}
      if ae.x == nil then
        Record("ac_part_while_walking", false, "no spot from ac_enrich")
        SetStage("cleanup")
        return
      end
      aw = {x = ae.x - 3, z = ae.z, nAt = s.nStageTime, sPhase = "enter"}
      aw.y = H.RaycastGroundY(aw.x, aw.z, 0)
      aw.n0 = PartsNear(c_sFood, aw.x, aw.y, aw.z)
      s.aw = aw
      BaseUIMode.SetNewMode("WalkingCameraInit")
      return
    end
    local nT = s.nStageTime - aw.nAt
    local BuildSync = require("PZ2Coop.BuildSync")
    if aw.sPhase == "enter" then
      if nT >= 2.0 then
        local BaseEditMode = require("Editors.Shared.BaseEditMode")
        local mode = api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
        aw.sMode = type(mode) == "table" and tostring(mode._NAME) or tostring(mode)
        BuildSync.OnPacket({nType = 0x20, tData = {k = "p", n = c_sFood, x = math.floor(aw.x * 100 + 0.5),
          y = math.floor(aw.y * 100 + 0.5), z = math.floor(aw.z * 100 + 0.5), yaw = 0, pitch = 0, roll = 0}})
        aw.sPhase, aw.nAt = "wait", s.nStageTime
      end
      return
    end
    if aw.sPhase == "wait" then
      local nNew = PartsNear(c_sFood, aw.x, aw.y, aw.z) - aw.n0
      if nNew >= 1 or nT >= 15.0 then
        Record("ac_part_while_walking", nNew == 1, string.format("editor=%s new=%d t=%.1fs ui=%s", aw.sMode, nNew, nT,
          tostring(BuildSync.GetTool())))
        BaseUIMode.SetNewMode("Select")
        BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = c_sFood, h = 0, r = 250, x = math.floor(aw.x * 100 + 0.5),
          y = math.floor(aw.y * 100 + 0.5), z = math.floor(aw.z * 100 + 0.5)}})
        aw.sPhase, aw.nAt = "remove", s.nStageTime
      end
      return
    end
    if nT >= 3.0 then
      SetStage("cleanup")
    end
  end

  return {
    as_staff = StepStaff,
    as_staff_harden = StepStaffHarden,
    as_uniform = StepUniform,
    as_habitat = StepHabitat,
    ac_add = StepAnimalAdd,
    ac_enrich = StepEnrich,
    ac_walk = StepWalk,
  }
end
