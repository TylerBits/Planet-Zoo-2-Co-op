-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): park visitor mirror (NPC-02).
-- One game plays the guest: VisitorSync.SetTestGuest(true) makes it accept the host's packets, which the plan builds from
-- this park's own visitors (JSON round trip included) with some rows changed.
--   vs_list     every visitor the game counts is found
--   vs_bind     the host's visitors around a point are found again by name; one the guest does not know by name is stood
--               in for by somebody of the same age and gender
--   vs_follow   visitors are shown on the host's moving position, whatever their own simulation does
--   vs_extra    a visitor the host does not have there is hidden, and shown again once it has
--   vs_count    the visitor cap follows the host's number of visitors
--   vs_cost     the mirror costs at most 12 us a frame per shown visitor
--   vs_release  leaving the session gives bodies, hidden visitors and the cap back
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
local setmetatable = global.setmetatable
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local Plan = module(...)

local c_nGhosts = 6
local c_nFollowS, c_nSettleS = 25.0, 6.0
local c_nShownM = 0.6 -- 0.2 s wire steps of a 1.2 m/s walk, with interpolation one step behind

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  s.vs = nil

  local World = function()
    return api.world.GetWorldAPIs()
  end

  local Pos = function(_nEnt)
    local v = World().transform:CalculateWorldTransform(_nEnt):GetPos()
    return v:GetX(), v:GetY(), v:GetZ()
  end

  local Dist = function(_x, _z, _x2, _z2)
    return math.sqrt((_x - _x2) ^ 2 + (_z - _z2) ^ 2)
  end

  -- api.json writes a plain Lua array as an object; the production rows carry the array metatable.
  local Arr = function(_t)
    return setmetatable(_t or {}, api.json.GetArrayMetatable())
  end

  local Wire = function(_tData)
    local bOk, sJson = api.json.Stringify(_tData)
    local bOk2, tBack = api.json.Parse(bOk and sJson or "{}")
    return bOk2 and tBack or nil
  end

  local Feed = function(_nType, _tData)
    local tMsg = {sKind = "packet", nType = _nType, tData = Wire(_tData)}
    return s.vs.M.OnPacket(tMsg) or require("PZ2Coop.MobSync").OnPacket(tMsg)
  end

  local Rows = function()
    local tOut = {}
    for _, p in ipairs(s.vs.M.BuildRoster(s.vs.x, s.vs.z)) do
      for _, r in ipairs(p.a) do
        table.insert(tOut, r)
      end
    end
    return tOut
  end

  -- One full roster: the park's own rows through fnRow (nil drops the row).
  local FeedRoster = function(_fnRow, _nTotal)
    local vs = s.vs
    vs.nRows = 0
    vs.nSerial = (vs.nSerial or 5000000) + 1
    for _, tPacket in ipairs(vs.M.BuildRoster(vs.x, vs.z)) do
      local a = Arr()
      for _, r in ipairs(tPacket.a) do
        local tRow = r
        if _fnRow ~= nil then
          tRow = _fnRow(r)
        end
        if tRow ~= nil then
          vs.nRows = vs.nRows + 1
          table.insert(a, tRow)
        end
      end
      tPacket.a, tPacket.n, tPacket.t = a, vs.nSerial, _nTotal or tPacket.t
      Feed(0x30, tPacket)
    end
  end

  local Cap = function()
    local tScript = api.world.GetScript(api.world.GetActive())
    local nCap, bUse = tScript.tEnvironment:RequestInterface("Interfaces.IParkRatingManager"):GetGuestCap()
    return nCap, bUse == true
  end

  -- How far a body is drawn from its own visitor.
  local Apart = function(_nVis)
    local p = World().transform:GetTransform(_nVis):GetPos()
    return math.sqrt(p:GetX() ^ 2 + p:GetY() ^ 2 + p:GetZ() ^ 2)
  end

  local StepSetup = function()
    local bOk, M = pcall(require, "PZ2Coop.VisitorSync")
    if not bOk or type(M) ~= "table" or M.SetTestGuest == nil then
      Record("vs_list", false, "no VisitorSync module: the host's visitors are not applied on the guest")
      SetStage("cleanup")
      return
    end
    local vs = {M = M, tSent = {}}
    s.vs = vs
    vs.fnSend = Bridge.SendPacket
    Bridge.SendPacket = function(_nType, _sFile, _tData)
      if (_nType == 0x30 and _tData ~= nil and _tData.k == "crowd") or (_nType == 0x31 and _tData ~= nil and _tData.v ~= nil) then
        table.insert(vs.tSent, tostring(_tData.k))
      end
      return vs.fnSend(_nType, _sFile, _tData)
    end
    local tList = M.ListVisitors()
    local nNum = World().guests:GetNumGuests()
    Record("vs_list", #tList > 100 and #tList == nNum, string.format("list=%d game=%d", #tList, nNum))
    -- The busiest spot: the visitor with most others within 60 m.
    local tPos, nBest = {}, -1
    for _, e in ipairs(tList) do
      local x, _, z = Pos(e)
      table.insert(tPos, {x = x, z = z})
    end
    for i = 1, #tPos, 10 do
      local n = 0
      for _, p in ipairs(tPos) do
        n = n + (Dist(p.x, p.z, tPos[i].x, tPos[i].z) < 60 and 1 or 0)
      end
      if n > nBest then
        nBest, vs.x, vs.z = n, tPos[i].x, tPos[i].z
      end
    end
    if vs.x == nil then
      SetStage("cleanup")
      return
    end
    vs.nCap0, vs.bUse0 = Cap()
    M.SetTestGuest(true)
    FeedRoster()
    vs.nRows0, vs.nSame = vs.nRows, 0
    for _, r in ipairs(Rows()) do
      vs.nSame = vs.nSame + (M.GetEntity(r[1]) == r[1] and 1 or 0)
    end
    -- Twelve newcomers the guest has never heard of, in the place of twelve it knows.
    local n = 0
    vs.tNew = {}
    FeedRoster(function(r)
      n = n + 1
      if n > 12 then
        return r
      end
      local t = Arr({900000 + n, r[2], r[3], "at_nobody_" .. n, r[5], r[6], r[7], r[8]})
      table.insert(vs.tNew, t)
      return t
    end)
    SetStage("vs_bind")
  end

  local StepBind = function()
    local vs = s.vs
    if s.nStageTime < 1.0 then
      return
    end
    local nStand, nWrong = 0, 0
    for _, t in ipairs(vs.tNew) do
      local e = vs.M.GetEntity(t[1])
      local d = e ~= nil and World().guests:GetGuestData(e) or nil
      if d ~= nil and d.nAge == t[2] and d.nGender == t[3] then
        nStand = nStand + 1
      elseif e ~= nil then
        nWrong = nWrong + 1
      end
    end
    local tStats = vs.M.GetStats()
    Record("vs_bind", vs.nRows0 >= 50 and vs.nSame >= vs.nRows0 - 2 and nStand == 12 and nWrong == 0,
      string.format("rows=%d byName=%d newcomers=12 stoodInFor=%d wrongKind=%d shown=%d", vs.nRows0, vs.nSame, nStand,
        nWrong, tStats.nShown))
    FeedRoster()
    SetStage("vs_follow")
  end

  -- Ghost hosts: each picked visitor's host copy paces 3 m to either side of its spot, 1 m above the ground (so the
  -- visitor's own simulation can never be mistaken for it).
  local StepFollow = function()
    local vs = s.vs
    local t = s.nStageTime
    if vs.tGhosts == nil then
      vs.tGhosts = {}
      for i, r in ipairs(Rows()) do
        if #vs.tGhosts < c_nGhosts and i % 5 == 1 and vs.M.GetEntity(r[1]) == r[1] then
          table.insert(vs.tGhosts, {h = r[1], x = r[5] / 100, y = r[6] / 100 + 1, z = r[7] / 100, nMax = 0, nOwn = 0, n = 0})
        end
      end
      vs.nFeedAt, vs.nCostMs, vs.nCostN = 0, 0, 0
      vs.fnUpdate = vs.M.Update
      -- What is drawn is the pose after VisitorSync.Update (the plan's own step runs before it in a frame).
      vs.M.Update = function(_nDt)
        local tm = api.time
        local t0 = tm.GetPerformanceTimer()
        vs.fnUpdate(_nDt)
        vs.nCostMs = vs.nCostMs + tm.PerformanceTimeToMilliseconds(tm.DiffPerformanceTimers(tm.GetPerformanceTimer(), t0))
        vs.nCostN = vs.nCostN + 1
        for _, g in ipairs(vs.tGhosts) do
          local nVis = vs.M.GetShown(g.h)
          g.px = nil
          if nVis ~= nil then
            g.px, g.py, g.pz = Pos(nVis)
            g.ex, g.ey, g.ez = Pos(vs.M.GetEntity(g.h))
          end
        end
      end
      return
    end
    if t >= vs.nFeedAt then
      vs.nFeedAt = t + 0.2
      local v = Arr()
      for _, g in ipairs(vs.tGhosts) do
        local nPh = (t * 1.2) % 12
        g.gx = g.x + (nPh < 6 and nPh - 3 or 9 - nPh)
        table.insert(v, Arr({g.h, math.floor(g.gx * 100), math.floor(g.y * 100), math.floor(g.z * 100),
          nPh < 6 and 1571 or -1571}))
      end
      Feed(0x31, {k = "mobs", a = Arr(), v = v})
    end
    for _, g in ipairs(vs.tGhosts) do
      if t > c_nSettleS and g.px ~= nil then
        g.n = g.n + 1
        g.nMax = math.max(g.nMax, Dist(g.px, g.pz, g.gx, g.z) + math.abs(g.py - g.y))
        g.nOwn = math.max(g.nOwn, Dist(g.ex, g.ez, g.gx, g.z))
      end
    end
    if t >= c_nFollowS then
      vs.M.Update = vs.fnUpdate
      local tOut, nGood, nLost = {}, 0, 0
      for _, g in ipairs(vs.tGhosts) do
        if vs.M.GetShown(g.h) == nil then
          nLost = nLost + 1 -- left this park meanwhile
        elseif g.n > 60 and g.nMax <= c_nShownM then
          nGood = nGood + 1
        end
        table.insert(tOut, string.format("%d:shown<=%.2fm own<=%.0fm n=%d", g.h, g.nMax, g.nOwn, g.n))
      end
      Record("vs_follow", nGood >= 4 and nGood + nLost == #vs.tGhosts, table.concat(tOut, " ") .. " left=" .. nLost)
      local tStats = vs.M.GetStats()
      -- Per shown visitor: each engine call costs more in a full park. 2.0 ms for 200 came from a small zoo (1.4 ms,
      -- 2026-11-30); a 1,129-visitor Career zoo needs ~10.5 us each (2026-12-07). 12 us still flags a ~15% slowdown.
      local nMs = vs.nCostMs / math.max(1, vs.nCostN)
      local nUs = nMs * 1000 / math.max(1, tStats.nShown)
      Record("vs_cost", tStats.nShown >= 50 and nUs <= 12.0,
        string.format("%.2f ms/frame for %d shown = %.1f us each (max 12) (%d frames)", nMs, tStats.nShown, nUs, vs.nCostN))
      SetStage("vs_extra")
    end
  end

  local StepExtra = function()
    local vs = s.vs
    if vs.tGone == nil then
      FeedRoster()
      vs.tGone, vs.nHidden0 = {}, vs.M.GetStats().nHidden
      for i, r in ipairs(Rows()) do
        if i <= 3 then
          vs.tGone[r[1]] = true
        end
      end
      -- 77: the number of visitors this host says it has.
      FeedRoster(function(r)
        return not vs.tGone[r[1]] and r or nil
      end, 77)
      return
    end
    if s.nStageTime < 2.0 then
      return
    end
    if vs.nHid == nil then
      vs.nHid = 0
      for e in pairs(vs.tGone) do
        vs.nHid = vs.nHid + (vs.M.IsHidden(e) and 1 or 0)
      end
      vs.nCap1, vs.bUse1 = Cap()
      FeedRoster()
      return
    end
    local nStill = 0
    for e in pairs(vs.tGone) do
      nStill = nStill + (vs.M.IsHidden(e) and 1 or 0)
    end
    Record("vs_extra", vs.nHid == 3 and nStill == 0, string.format("hidden before=%d dropped=3 hidden=%d back=%d",
      vs.nHidden0, vs.nHid, 3 - nStill))
    Record("vs_count", vs.nCap1 == 77 and vs.bUse1, string.format("cap %d,%s -> %d,%s", vs.nCap0, tostring(vs.bUse0),
      vs.nCap1, tostring(vs.bUse1)))
    SetStage("vs_end")
  end

  local StepEnd = function()
    local vs = s.vs
    if vs.tShown == nil then
      if s.nStageTime < 1.0 then
        return -- everybody is shown again by now
      end
      vs.tShown, vs.nApart = {}, 0
      for _, e in ipairs(vs.M.ListVisitors()) do
        local nVis = vs.M.GetShown(e)
        if nVis ~= nil then
          table.insert(vs.tShown, {e = e, nVis = nVis})
          vs.nApart = vs.nApart + (Apart(nVis) > 0.5 and 1 or 0)
        end
      end
      vs.M.SetTestGuest(false)
      Bridge.SendPacket = vs.fnSend
      return
    end
    if s.nStageTime < 2.0 then
      return
    end
    local nOff = 0
    for _, t in ipairs(vs.tShown) do
      local bOk, nVis = pcall(World().guests.GetGuestVisualEntityID, World().guests, t.e)
      if bOk and nVis == t.nVis then
        nOff = math.max(nOff, Apart(nVis))
      end
    end
    local nCap, bUse = Cap()
    local tStats = vs.M.GetStats()
    Record("vs_release", #vs.tShown >= 50 and vs.nApart >= 4 and nOff <= 0.01 and tStats.nBound == 0 and
      tStats.nHidden == 0 and nCap == vs.nCap0 and bUse == vs.bUse0 and #vs.tSent == 0,
      string.format("shown=%d apart %d->max %.2fm bound=%d hidden=%d cap=%d,%s sentToHost=[%s]", #vs.tShown, vs.nApart,
        nOff, tStats.nBound, tStats.nHidden, nCap, tostring(bUse), table.concat(vs.tSent, ",")))
    SetStage("cleanup")
  end

  return {
    vs_setup = StepSetup,
    vs_bind = StepBind,
    vs_follow = StepFollow,
    vs_extra = StepExtra,
    vs_end = StepEnd,
  }
end
