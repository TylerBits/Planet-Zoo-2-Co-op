-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): staff & animal mirror (ANI-03, NPC-01).
-- One game plays the guest: MobSync.SetTestGuest(true) makes it accept the host's packets, which the plan builds from
-- this park's own roster (JSON round trip included) with the poses moved, so following them is really the guest route.
--   ms_bind            every staff member and habitat animal of the host roster is found again on the guest
--   ms_animal_follow   animals are shown on the host's moving position and their own body walks along (gait)
--   ms_crated_bird     the same run on a bird.
--   ms_crated_animal   an animal still in its transport crate here while the host's is out: the crate stays where it is,
--                      is opened, and the animal then shows on the host's position (ANI-07)
--   ms_staff_follow    staff are shown on the host's position and stay there, whatever their own AI does, and on the
--                      ground (not in the dangling picked-up pose: never suspended)
--   ms_staff_building  a staff member inside a building on the host is out of sight on the guest
--   ms_missing_extra   a staff member / animal only the host has is created, one only the guest has is removed, and
--                      none of it is sent to the host
--   ms_release         leaving the session gives staff (shown on themselves again) and the park settings back
local global = _G
local api = global.api
local string = global.string
local math = global.math
local table = global.table
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local setmetatable = global.setmetatable
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local Plan = module(...)

local c_nAnimals = 4
local c_nFollowS = 25.0
local c_nSettleS = 8.0
local c_nShownM = 0.6 -- 0.2 s wire steps of a 0.7 m/s walk, with interpolation one step behind

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.ms = nil

  local Pos = function(_nEnt)
    local v = api.world.GetWorldAPIs().transform:CalculateWorldTransform(_nEnt):GetPos()
    return v:GetX(), v:GetY(), v:GetZ()
  end

  local Dist = function(_x, _z, _x2, _z2)
    return math.sqrt((_x - _x2) ^ 2 + (_z - _z2) ^ 2)
  end

  local Wire = function(_tData)
    local bOk, sJson = api.json.Stringify(_tData)
    local bOk2, tBack = api.json.Parse(bOk and sJson or "{}")
    return bOk2 and tBack or nil
  end

  local Mob = function()
    local bOk, M = pcall(require, "PZ2Coop.MobSync")
    return bOk and type(M) == "table" and M.SetTestGuest ~= nil and M or nil
  end

  local Feed = function(_M, _nType, _tData)
    return _M.OnPacket({sKind = "packet", nType = _nType, tData = Wire(_tData)})
  end

  local FeedRoster = function(_M, _tRows)
    for _, tPacket in ipairs(_M.PackRoster(_tRows)) do
      Feed(_M, 0x30, tPacket)
    end
  end

  -- api.json writes a plain Lua array as an object; the production rows carry the array metatable.
  local Arr = function(_t)
    return setmetatable(_t or {}, api.json.GetArrayMetatable())
  end

  local FeedPoses = function(_M, _tRows)
    for _, tRow in ipairs(_tRows) do
      Arr(tRow)
    end
    Feed(_M, 0x31, {k = "mobs", a = Arr(_tRows)})
  end

  local Fail = function(_sWhy)
    Record("ms_bind", false, _sWhy)
    SetStage("cleanup")
  end

  local StepSetup = function()
    local M = Mob()
    if M == nil then
      Fail("no MobSync module: host positions of staff and animals are not applied on the guest")
      return
    end
    if not (require("PZ2Coop.StaffSync").IsSeeded() and require("PZ2Coop.AnimalSync").IsSeeded()) then
      if s.nStageTime >= 25.0 then
        Fail("staff/animal sync never seeded")
      end
      return
    end
    local ms = {M = M, tSent = {}}
    s.ms = ms
    -- Everything the guest would send to the host while it mirrors (must stay empty: nothing here is a player action).
    ms.fnSend = Bridge.SendPacket
    Bridge.SendPacket = function(_nType, _sFile, _tData)
      if _nType == 0x30 or _nType == 0x31 then
        table.insert(ms.tSent, tostring(_tData and _tData.k) .. ":" .. tostring(_tData and _tData.op))
      end
      return ms.fnSend(_nType, _sFile, _tData)
    end
    M.SetTestGuest(true)
    local tRows = M.BuildRoster()
    FeedRoster(M, tRows)
    local tStats = M.GetStats()
    Record("ms_bind", #tRows > 0 and tStats.nBound == #tRows and tStats.nAnimals > 0 and tStats.nStaff > 0,
      string.format("roster=%d bound=%d animals=%d staff=%d", #tRows, tStats.nBound, tStats.nAnimals, tStats.nStaff))
    SetStage(#tRows > 0 and "ms_animals" or "ms_end")
  end

  -- Small land walkers: hares (the old test zoo), warthogs and aardvarks (CAREER_0_Career_Zoo_01_01).
  local Walker = function(_sSpecies)
    for _, sKind in ipairs({"Hare", "Warthog", "Aardvark"}) do
      if string.find(_sSpecies, sKind, 1, true) then
        return true
      end
    end
    return false
  end

  -- Ghost hosts: each picked animal's host copy paces 3 m to either side of its spot.
  local StepAnimals = function()
    local ms = s.ms
    local M = ms.M
    local tWorld = api.world.GetWorldAPIs()
    if ms.tGhosts == nil then
      ms.tGhosts = {}
      for _, tRow in ipairs(M.BuildRows()) do
        local nEnt = M.GetEntity(tRow[1])
        local nVis = nEnt ~= nil and M.GetKind(tRow[1]) == 1 and tWorld.animals:GetAnimalVisual(nEnt) or nil
        local sSp = nVis ~= nil and tWorld.animals:GetSpecies(nEnt) or ""
        -- Land walkers only: swimmers, climbers (lemurs) and perched birds cannot pace a straight ground line.
        if nVis ~= nil and Walker(sSp) and #ms.tGhosts < c_nAnimals then
          local x, y, z = Pos(nVis)
          table.insert(ms.tGhosts, {tRow = tRow, nVis = nVis, nEnt = nEnt, x = x, y = y, z = z, nPath = 0, nShow = 0,
            nShowN = 0, nGap = 0})
        end
      end
      ms.nFeedAt = 0
      -- The plan's own step runs before the mirror in a frame, when the engine has just put the simulated pose back;
      -- what is drawn is the pose after MobSync.Update.
      ms.fnUpdate = M.Update
      M.Update = function(_nDt)
        ms.fnUpdate(_nDt)
        for _, g in ipairs(ms.tGhosts) do
          local nVis = M.GetShown(g.tRow[1]) -- the engine may re-create a visual entity
          g.nSwaps = (g.nSwaps or 0) + (nVis ~= g.nVis and 1 or 0)
          g.nVis = nVis or g.nVis
          local x, _, z = Pos(g.nVis)
          g.px, g.pz = x, z
        end
      end
      Log("ms: " .. #ms.tGhosts .. " ghost animals")
      return
    end
    local t = s.nStageTime
    if t >= ms.nFeedAt then
      ms.nFeedAt = t + 0.2
      local tOut = {}
      for _, g in ipairs(ms.tGhosts) do
        local nPh = (t * 0.7) % 12
        local nOff = nPh < 6 and nPh - 3 or 9 - nPh
        g.gx = g.x + nOff
        table.insert(tOut, {g.tRow[1], math.floor(g.gx * 100), math.floor(g.y * 100), math.floor(g.z * 100),
          nPh < 6 and 1000 or -1000, 0, 0, 0, 1000, 0, 0})
      end
      FeedPoses(M, tOut)
    end
    for _, g in ipairs(ms.tGhosts) do
      local tSim = M.GetSim(g.tRow[1]) -- the animal's own body before the host pose is laid over it
      local x, z = g.px, g.pz -- what is shown
      if tSim ~= nil and t > c_nSettleS and g.gx ~= nil and x ~= nil then
        if g.sx ~= nil then
          g.nPath = g.nPath + Dist(g.sx, g.sz, tSim[1], tSim[3])
        end
        g.sx, g.sz = tSim[1], tSim[3]
        if Dist(x, z, g.gx, g.z) > g.nShow then
          g.nShow, g.nShowAt = Dist(x, z, g.gx, g.z), t
        end
        g.nShowN = g.nShowN + 1
        g.nGap = g.nGap + Dist(tSim[1], tSim[3], g.gx, g.z)
      end
    end
    if t >= c_nFollowS then
      local tOut, nGood, bShown = {}, 0, #ms.tGhosts >= 3
      for _, g in ipairs(ms.tGhosts) do
        local nGap = g.nGap / math.max(1, g.nShowN)
        local bOk = g.nShowN > 0 and g.nShow <= c_nShownM
        bShown = bShown and bOk
        if bOk and g.nPath >= 3.0 and nGap <= 8.0 then
          nGood = nGood + 1
        end
        table.insert(tOut, string.format("%d:shown<=%.2fm(t=%.1f swaps=%d) walked=%.1fm bodyGap=%.1fm", g.nEnt, g.nShow,
          g.nShowAt or 0, g.nSwaps or 0, g.nPath, nGap))
      end
      -- One body may be held up (eating, social animation); the shown position must hold for all.
      M.Update = ms.fnUpdate
      Record("ms_animal_follow", bShown and nGood >= #ms.tGhosts - 1, table.concat(tOut, " "))
      SetStage("ms_crate")
    end
  end

  -- A loose bird of this zoo, crated fresh for the second crate run (ANI-07 was reported on a bird); else what was seen.
  local Bird = function(_M, _tWorld)
    local tSeen = {}
    for _, tRow in ipairs(_M.BuildRows()) do
      local nEnt = _M.GetEntity(tRow[1])
      local nVis = nEnt ~= nil and _M.GetKind(tRow[1]) == 1 and _tWorld.animals:GetAnimalVisual(nEnt) or nil
      local sSp = nVis ~= nil and tostring(_tWorld.animals:GetSpecies(nEnt)) or ""
      for _, sKind in ipairs({"Shoebill", "Owl", "Flamingo", "Peafowl", "Penguin", "Crane", "Stork", "Pelican", "Ostrich",
        "Cassowary", "Eagle", "Vulture", "Macaw", "Parrot", "Hornbill", "Goose", "Swan", "Ibis", "Condor"}) do
        if string.find(sSp, sKind, 1, true) and _tWorld.animals:IsAnimalBoxed(nEnt) ~= true then
          local x, y, z = Pos(nVis)
          return {tRow = tRow, nEnt = nEnt, x = x, y = y, z = z, sSp = sSp}
        end
      end
      if sSp ~= "" then
        tSeen[#tSeen + 1] = sSp .. (_tWorld.animals:IsAnimalBoxed(nEnt) == true and "(crated)" or "")
      end
    end
    return nil, table.concat(tSeen, ",")
  end

  -- The first ghost animal, then a bird, is boxed here only, while its host copy paces on. The crate is a physics body (it drops and
  -- slides by itself), so what counts is that the mirror's own Update never moves it.
  local StepCrate = function()
    local ms = s.ms
    local M = ms.M
    local w = api.world.GetWorldAPIs()
    local t = s.nStageTime
    local sCheck = ms.bBird and "ms_crated_bird" or "ms_crated_animal"
    local Next = function()
      ms.tCrate = nil
      if ms.bBird then
        SetStage("ms_staff")
      else
        ms.bBird = true
        SetStage("ms_crate")
      end
    end
    local g, sSeen = ms.tGhosts[1], nil
    if ms.bBird then
      if ms.tBird == nil then
        ms.tBird, sSeen = Bird(M, w)
      end
      g = ms.tBird
    end
    if g == nil then
      Record(sCheck, false, sSeen and ("no loose bird in this zoo: " .. sSeen) or "no ghost animal")
      Next()
      return
    end
    local Crated = function()
      local nVis = w.animals:GetAnimalVisual(g.nEnt)
      return nVis ~= nil and w.animals:IsAnimalBoxed(g.nEnt) == true, nVis
    end
    local c = ms.tCrate
    if c == nil then
      local bWas = w.animals:IsAnimalBoxed(g.nEnt) == true -- already in its crate: leave it as the save has it
      c = {nFeedAt = 0, nMoved = 0, nSeen = 0, bWas = bWas, bClaim = bWas or w.animals:ClaimBoxing(g.nEnt)}
      ms.tCrate = c
      if c.bClaim and not bWas then
        w.animals:BoxAnimal(g.nEnt)
      end
      c.fnUpdate = M.Update
      M.Update = function(_nDt)
        local bIn, nVis = Crated()
        local x, y, z
        if bIn then
          x, y, z = Pos(nVis)
        end
        c.fnUpdate(_nDt)
        if bIn then
          local x2, y2, z2 = Pos(nVis)
          c.nSeen, c.nOutAt = c.nSeen + 1, nil
          c.nMoved = math.max(c.nMoved, Dist(x, z, x2, z2), math.abs(y2 - y))
          c.nAway = math.max(c.nAway or 0, Dist(x2, z2, c.gx or x2, g.z))
        elseif nVis ~= nil and c.nSeen > 0 then
          x, _, z = Pos(nVis)
          c.nOff = Dist(x, z, c.gx, g.z)
          c.nOutAt = c.nOutAt or s.nStageTime
        end
      end
      return
    end
    if t >= c.nFeedAt then
      c.nFeedAt = t + 0.2
      local nPh = (t * 0.7) % 12
      c.gx = g.x + (nPh < 6 and nPh - 3 or 9 - nPh)
      FeedPoses(M, {{g.tRow[1], math.floor(c.gx * 100), math.floor(g.y * 100), math.floor(g.z * 100), nPh < 6 and 1000 or -1000,
        0, 0, 0, 1000, 0, 0}})
    end
    if (c.nOutAt ~= nil and t - c.nOutAt >= 3.0) or t >= 60.0 then
      M.Update = c.fnUpdate
      local tJob = w.animals:GetAnimalTransportData(g.nEnt)
      local sWhy = string.format(" wasCrated=%s job=%s unboxable=%s", tostring(c.bWas),
        tostring(tJob ~= nil and tJob.bHasTransportJob), tostring(w.animals:IsAnimalUnboxableByPlayer(g.nEnt)))
      Record(sCheck, c.nSeen > 30 and c.nMoved <= 0.01 and c.nOutAt ~= nil and c.nOff <= c_nShownM,
        string.format("%s boxed=%s crateFrames=%d movedByUs=%.3fm hostAway<=%.1fm outSince=%.1fs thenOffHost=%.2fm",
          g.sSp or "walker", tostring(c.bClaim), c.nSeen, c.nMoved, c.nAway or 0, c.nOutAt or -1, c.nOff or -1) .. sWhy)
      Next()
    end
  end

  -- Staff: each puppet's host copy stands where another staff member stands now (a real walkable spot).
  local StepStaff = function()
    local ms = s.ms
    local M = ms.M
    local t = s.nStageTime
    if ms.tPup == nil then
      local tList = {}
      for _, tRow in ipairs(M.BuildRows()) do
        local nEnt = M.GetEntity(tRow[1])
        local bOut = (#tRow == 6 and tRow[6] == 0) or (#tRow == 11 and tRow[11] == 0)
        local nVis = nEnt ~= nil and M.GetKind(tRow[1]) == 2 and bOut and M.GetShown(tRow[1]) or nil
        if nVis ~= nil then
          local x, y, z = Pos(nEnt)
          table.insert(tList, {h = tRow[1], nEnt = nEnt, nVis = nVis, x = x, y = y, z = z})
        end
      end
      ms.tPup = {}
      for i = 1, math.min(6, #tList) do
        local a, tBest = tList[i], nil
        for j, b in ipairs(tList) do
          local d = Dist(a.x, a.z, b.x, b.z)
          if j ~= i and d > 3.0 and (tBest == nil or d < tBest.d) then
            tBest = {d = d, x = b.x, y = b.y, z = b.z}
          end
        end
        if tBest ~= nil then
          table.insert(ms.tPup, {h = a.h, nEnt = a.nEnt, nVis = a.nVis, tTo = tBest, nMax = 0})
        end
      end
      ms.nAt, ms.nFeedAt = t, 0
      Log("ms: " .. #ms.tPup .. " ghost staff of " .. #tList .. " shown")
    end
    if t >= ms.nFeedAt then
      ms.nFeedAt = t + 0.3
      local tOut = {}
      for _, p in ipairs(ms.tPup) do
        table.insert(tOut, {p.h, math.floor(p.tTo.x * 100), math.floor(p.tTo.y * 100), math.floor(p.tTo.z * 100), 1000, 0,
          0, 0, 1000, 0, 0})
      end
      FeedPoses(M, tOut)
    end
    if t - ms.nAt >= 8.0 then
      for _, p in ipairs(ms.tPup) do -- from 8 s on: never away from the spot again
        local x, _, z = Pos(p.nVis)
        p.nMax = math.max(p.nMax, Dist(x, z, p.tTo.x, p.tTo.z))
      end
    end
    if t - ms.nAt >= 30.0 then
      local tOut, nGood = {}, 0
      for _, p in ipairs(ms.tPup) do
        local x, y, z = Pos(p.nVis)
        local d = Dist(x, z, p.tTo.x, p.tTo.z)
        if d <= 1.0 and p.nMax <= 1.0 and math.abs(y - p.tTo.y) <= 1.5 then
          nGood = nGood + 1
        end
        table.insert(tOut, string.format("%d:%.1fm->%.2fm max=%.2fm", p.nEnt, p.tTo.d, d, p.nMax))
      end
      Record("ms_staff_follow", #ms.tPup >= 3 and nGood == #ms.tPup, table.concat(tOut, " "))
      SetStage("ms_building")
    end
  end

  local StepBuilding = function()
    local ms = s.ms
    local p = ms.tPup[1]
    if p == nil then
      Record("ms_staff_building", false, "no puppet")
      SetStage("ms_life")
      return
    end
    local bIn = s.nStageTime < 3.0
    FeedPoses(ms.M, {{p.h, math.floor(p.tTo.x * 100), math.floor(p.tTo.y * 100), math.floor(p.tTo.z * 100), 1000, 0, 0, 0,
      1000, 0, bIn and 1 or 0}})
    local _, y = Pos(p.nVis)
    if s.nStageTime >= 2.5 and bIn then
      ms.nInY = y
    elseif s.nStageTime >= 8.0 then
      Record("ms_staff_building", ms.nInY ~= nil and ms.nInY < p.tTo.y - 20 and math.abs(y - p.tTo.y) <= 1.5,
        string.format("inside y=%.1f back y=%.1f path y=%.1f", ms.nInY or 0, y, p.tTo.y))
      SetStage("ms_life")
    end
  end

  local StaffCount = function()
    local n = 0
    local st = api.world.GetWorldAPIs().staff
    for _, e in ipairs(st:GetAllStaffEntities()) do
      if st:WasStaffMemberFired(e) ~= true then
        n = n + 1
      end
    end
    return n
  end

  local AnimalCount = function()
    local dh = api.world.GetWorldAPIs().animalsDataHelpers
    return #dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)
  end

  local Copy = function(_t)
    local t = Arr()
    for i, v in ipairs(_t) do
      t[i] = v
    end
    return t
  end

  -- The fake host has one more keeper and one more animal; later it has neither, so they go again.
  local StepLife = function()
    local ms = s.ms
    local M = ms.M
    if ms.nLifeAt == nil then
      ms.nLifeAt = 0
      ms.nS0, ms.nA0 = StaffCount(), AnimalCount()
      ms.tRef = M.BuildRoster()
      for _, tRow in ipairs(ms.tRef) do
        ms.tAnimalRow = ms.tAnimalRow or (tRow[2] == 1 and Walker(tRow[4]) and tRow) or nil
        ms.tStaffRow = ms.tStaffRow or (tRow[2] == 2 and tRow[4] == "Keeper" and tRow) or nil
      end
      if ms.tAnimalRow == nil or ms.tStaffRow == nil then
        Record("ms_missing_extra", false, "no land walker / keeper row to copy")
        SetStage("ms_end")
        return
      end
    end
    local bExtra = s.nStageTime < 45.0
    if s.nStageTime >= ms.nLifeAt then
      ms.nLifeAt = s.nStageTime + 2.0
      local tRows = Copy(ms.tRef)
      if bExtra then
        local a, k = Copy(ms.tAnimalRow), Copy(ms.tStaffRow)
        a[1], a[3], a[5] = 9000001, "00000000-0000-0000-0000-00000000beef", "at_mob_hare"
        k[1], k[3], k[5] = 9000002, "Auto Test", ""
        table.insert(tRows, a)
        table.insert(tRows, k)
      end
      FeedRoster(M, tRows)
    end
    if bExtra then
      ms.nS1, ms.nA1 = StaffCount(), AnimalCount()
      ms.bBoth = M.GetEntity(9000001) ~= nil and M.GetEntity(9000002) ~= nil
    end
    local nS2, nA2 = StaffCount(), AnimalCount()
    local bDone = not bExtra and nS2 == ms.nS0 and nA2 == ms.nA0
    if bDone or s.nStageTime >= 150.0 then
      Record("ms_missing_extra", bDone and ms.bBoth and ms.nS1 == ms.nS0 + 1 and ms.nA1 == ms.nA0 + 1 and #ms.tSent == 0,
        string.format("staff %d->%d->%d animals %d->%d->%d bound=%s sentToHost=[%s] t=%.0fs", ms.nS0, ms.nS1, nS2, ms.nA0,
          ms.nA1, nA2, tostring(ms.bBoth), table.concat(ms.tSent, ","), s.nStageTime))
      SetStage("ms_end")
    end
  end

  local StepEnd = function()
    local ms = s.ms
    local st = api.world.GetWorldAPIs().staff
    if ms.bEnded == nil then
      ms.bEnded = true
      ms.bQuietBefore = st:GetDisableStaffChoosingToQuit() == true
      ms.nPuppets = ms.M.GetStats().nPuppets
      ms.M.SetTestGuest(false)
      Bridge.SendPacket = ms.fnSend
      return
    end
    if s.nStageTime >= 1.0 then
      local bQuiet = st:GetDisableStaffChoosingToQuit() == true
      local tStats = ms.M.GetStats()
      local nOff = 0 -- shown apart from its own body after the release
      for _, p in ipairs(ms.tPup or {}) do
        local x, _, z = Pos(p.nVis)
        local x2, _, z2 = Pos(p.nEnt)
        nOff = math.max(nOff, Dist(x, z, x2, z2))
      end
      Record("ms_release", ms.bQuietBefore and not bQuiet and ms.nPuppets > 0 and tStats.nPuppets == 0 and
        tStats.nBound == 0 and nOff <= 0.1, string.format("quiet %s->%s puppets %d->%d bound=%d off=%.2fm",
        tostring(ms.bQuietBefore), tostring(bQuiet), ms.nPuppets, tStats.nPuppets, tStats.nBound, nOff))
      SetStage("cleanup")
    end
  end

  return {
    ms_setup = StepSetup,
    ms_animals = StepAnimals,
    ms_crate = StepCrate,
    ms_staff = StepStaff,
    ms_building = StepBuilding,
    ms_life = StepLife,
    ms_end = StepEnd,
  }
end
