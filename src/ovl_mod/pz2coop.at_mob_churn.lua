-- Autotest plan module (loaded lazily by pz2coop.autotest.lua). Plan "mob_churn" (CRS-05): all four crashed games were
-- guests on foot in a zoo with 108 mirrored animals and staff. One game plays the guest (MobSync.SetTestGuest): every
-- animal and staff member of this zoo gets a wandering host pose, walking, standing and going in and out of buildings,
-- while the own player is put on foot next to one after another. The run fails if the game crashes (harness) or the
-- mirror lost its mobs.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local setmetatable = global.setmetatable
local require = global.require

local Plan = module(...)

local c_nTime = 60.0
local c_nFeedEvery = 0.1
local c_nRowsPerFeed = 24
local c_nHopEvery = 2.5

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.mc = nil

  local Arr = function(_t)
    return setmetatable(_t or {}, api.json.GetArrayMetatable())
  end

  local Feed = function(_nType, _tData)
    local _, sJson = api.json.Stringify(_tData)
    local _, tBack = api.json.Parse(sJson)
    s.mc.M.OnPacket({sKind = "packet", nType = _nType, tData = tBack})
  end

  local Begin = function()
    if not (require("PZ2Coop.StaffSync").IsSeeded() and require("PZ2Coop.AnimalSync").IsSeeded()) then
      if s.nStageTime >= 25.0 then
        Record("mc_bound", false, "staff/animal sync never seeded")
        SetStage("cleanup")
      end
      return
    end
    local M = require("PZ2Coop.MobSync")
    s.mc = {M = M, nAt = s.nStageTime, nFeedAt = 0, nHopAt = 1.0, nRow = 0, nHop = 0, nHops = 0, tMob = {}}
    M.SetTestGuest(true)
    local tRoster = M.BuildRoster()
    for _, tPacket in ipairs(M.PackRoster(tRoster)) do
      Feed(0x30, tPacket)
    end
    for _, tRow in ipairs(M.BuildRows()) do
      s.mc.tMob[#s.mc.tMob + 1] = {h = tRow[1], x = tRow[2], y = tRow[3], z = tRow[4], a = math.random() * 6.28,
        bInside = false, bWalk = true}
    end
    s.mc.nBound0 = M.GetStats().nBound
    Record("mc_bound", s.mc.nBound0 > 0 and #s.mc.tMob > 0, string.format("roster=%d bound=%d rows=%d", #tRoster,
      s.mc.nBound0, #s.mc.tMob))
  end

  local StepRun = function()
    local mc = s.mc
    if mc == nil then
      return Begin()
    end
    local nT = s.nStageTime - mc.nAt
    if nT >= mc.nFeedAt and #mc.tMob > 0 then
      mc.nFeedAt = nT + c_nFeedEvery
      local tOut = Arr()
      for _ = 1, math.min(c_nRowsPerFeed, #mc.tMob) do
        mc.nRow = mc.nRow % #mc.tMob + 1
        local m = mc.tMob[mc.nRow]
        local r = math.random()
        if r < 0.06 then
          m.bWalk = not m.bWalk
        elseif r < 0.08 then
          m.bInside = not m.bInside
        end
        if m.bWalk then
          m.a = m.a + (math.random() - 0.5)
        end
        local nR = m.bWalk and 200 * math.sin(nT * 0.6 + m.a) or 0
        tOut[#tOut + 1] = Arr({m.h, math.floor(m.x + nR * math.cos(m.a)), math.floor(m.y),
          math.floor(m.z + nR * math.sin(m.a)), math.floor(1000 * math.cos(m.a)), 0, math.floor(1000 * math.sin(m.a)),
          0, 1000, 0, m.bInside and 1 or 0})
      end
      Feed(0x31, {k = "mobs", a = tOut})
    end
    if nT >= mc.nHopAt and #mc.tMob > 0 then
      mc.nHopAt = nT + c_nHopEvery
      mc.nHop = (mc.nHop + 7) % #mc.tMob
      mc.nHops = mc.nHops + 1
      local m = mc.tMob[mc.nHop + 1]
      local Vector3 = require("Vector3")
      -- A normal start on foot every time, 4 m from the mob; every fifth hop goes through the build view.
      local sMode = mc.nHops % 5 == 0 and "Select" or "WalkingCamera"
      pcall(function()
        require("Editors.Shared.BaseUIMode").SetNewMode(sMode, sMode ~= "Select" and
          {vStartingPos = Vector3:new(m.x / 100 + 4, m.y / 100 + 1.7, m.z / 100), vStartingYPR = Vector3:new(-1.57, 0, 0)} or
          nil)
      end)
    end
    if nT >= c_nTime then
      local tStats = mc.M.GetStats()
      Record("mc_mirror_kept", tStats.nBound >= mc.nBound0 * 0.9, string.format("bound %s -> %s hops=%d",
        tostring(mc.nBound0), tostring(tStats.nBound), mc.nHops))
      mc.M.SetTestGuest(false)
      pcall(function() require("Editors.Shared.BaseUIMode").SetNewMode("Select") end)
      Log("mob_churn: done")
      SetStage("cleanup")
    end
  end

  return {mc_run = StepRun}
end
