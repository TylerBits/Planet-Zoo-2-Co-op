-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): physics object sync (IMP-01).
-- Runs in the flat Sandbox zoo (c_sFlatZoo):
--   ps_spawn    places EN_Large_Ball_Spawner and verifies dynamic Flag_Enrichment discovery
--   ps_roster   feeds JSON-roundtripped 0x30 phys_roster to guest mode and verifies zero-ID spatial binding
--   ps_interp   feeds quantized 0x31 poses (translation + 90-deg rotation) and verifies smooth monotonic
--               interpolation to target without snap-back or nil errors
--   ps_lease    verifies deterministic concurrent lease arbitration (anti-oscillation + owner pose relay)
--   ps_release  resets guest mode cleanly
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
local setmetatable = global.setmetatable
local require = global.require

local Plan = module(...)

local c_nSpawnTimeout = 14.0
local c_nInterpTimeout = 6.0

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  s.ps = nil

  local World = function()
    return api.world.GetWorldAPIs()
  end

  local Arr = function(_t)
    return setmetatable(_t or {}, api.json.GetArrayMetatable())
  end

  local Wire = function(_tData)
    local bOk, sJson = api.json.Stringify(_tData)
    local bOk2, tBack = api.json.Parse(bOk and sJson or "{}")
    return bOk2 and tBack or nil
  end

  local PosFwd = function(_nEnt)
    local tr = World().transform:CalculateWorldTransform(_nEnt)
    local p, f = tr:GetPos(), tr:GetF()
    return p:GetX(), p:GetY(), p:GetZ(), f:GetX(), f:GetY(), f:GetZ()
  end

  local Dist3 = function(x1, y1, z1, x2, y2, z2)
    return math.sqrt((x1 - x2) ^ 2 + (y1 - y2) ^ 2 + (z1 - z2) ^ 2)
  end

  local Cleanup = function()
    local ps = s.ps
    if ps ~= nil and ps.M ~= nil then
      ps.M.SetTestGuest(false)
      ps.M.ResetSnapshot()
    end
  end

  local Fail = function(_sName, _sWhy)
    Record(_sName, false, _sWhy)
    Cleanup()
    SetStage("cleanup")
  end

  return {
    ps_spawn = function()
      local ps = s.ps
      if ps == nil then
        local M = require("PZ2Coop.PhysicsSync")
        M.Install()
        M.SetTestGuest(false)
        M.ResetSnapshot()

        local tWorld = World()
        local vCam = tWorld.CameraModeManager and tWorld.CameraModeManager:GetPosYPRZoom() or nil
        local nAx, nAz = 20.0, 20.0
        local nAy = require("PZ2Coop.AT_Helpers").RaycastGroundY(nAx, nAz, vCam and vCam:GetY() or 50)
        -- Place a dynamic physics enrichment spawner via BuildSync's placement path.
        require("PZ2Coop.BuildSync").OnPacket({
          nType = 0x20,
          tData = {
            k = "p",
            n = "EN_Large_Ball_Spawner",
            x = math.floor(nAx * 100 + 0.5),
            y = math.floor(nAy * 100 + 0.5),
            z = math.floor(nAz * 100 + 0.5),
            yaw = 0,
          },
        })
        s.ps = {M = M, nHandle = nil, nEnt = nil, tRosterParts = nil, nAx = nAx, nAy = nAy, nAz = nAz}
        return
      end

      -- Poll BuildRoster until the spawner instantiates its dynamic physics ball entity.
      local tParts = ps.M.BuildRoster()
      local nFound = 0
      for _, part in ipairs(tParts) do
        nFound = nFound + #(part.a or {})
      end
      if nFound >= 1 then
        ps.tRosterParts = tParts
        local tFirst = tParts[1].a[1]
        ps.nHandle = tFirst[1]
        ps.sPrefab = tFirst[2]
        local tSt = ps.M.GetStateForTest()
        local o = tSt.tHostObjs[ps.nHandle]
        ps.nEnt = o and o.nEnt or nil
        Record("ps_spawn", ps.nEnt ~= nil,
          string.format("found=%d handle=%s prefab=%s ent=%s", nFound, tostring(ps.nHandle), tostring(ps.sPrefab), tostring(ps.nEnt)))
        if ps.nEnt == nil then
          Cleanup()
          SetStage("cleanup")
          return
        end
        SetStage("ps_roster")
        return
      end

      if s.nStageTime >= c_nSpawnTimeout then
        Fail("ps_spawn", string.format("no dynamic physics entity spawned after %.1fs", s.nStageTime))
      end
    end,

    ps_roster = function()
      local ps = s.ps
      ps.M.SetTestGuest(true)
      local bAccepted = true
      for _, part in ipairs(ps.tRosterParts) do
        local tWire = Wire(part)
        if not ps.M.OnPacket({sKind = "packet", nType = 0x30, tData = tWire}) then
          bAccepted = false
        end
      end
      local tSt = ps.M.GetStateForTest()
      local m = tSt.tClientObjs[ps.nHandle]
      local bBound = m ~= nil and m.nEnt == ps.nEnt
      Record("ps_roster", bAccepted and bBound,
        string.format("accepted=%s bound=%s ent=%s", tostring(bAccepted), tostring(bBound), tostring(m and m.nEnt)))
      if not (bAccepted and bBound) then
        Cleanup()
        SetStage("cleanup")
        return
      end

      local x0, y0, z0 = PosFwd(ps.nEnt)
      ps.tOrigin = {x0, y0, z0}
      ps.tTarget = {x0 + 2.0, y0 + 0.1, z0}
      ps.nStep = 0
      ps.nStepTimer = 0
      ps.tSamples = {}
      ps.nPrevDist = nil
      ps.nRegressions = 0
      SetStage("ps_interp")
    end,

    ps_interp = function()
      local ps = s.ps
      local MobSync = require("PZ2Coop.MobSync")
      -- Feed 4 sequential 0x31 quantized pose steps (translating +2.0 m along X & rotating to +X forward).
      if ps.nStep == 0 or (ps.nStep < 4 and s.nStageTime >= ps.nStep * 0.15) then
        ps.nStep = ps.nStep + 1
        local f = ps.nStep / 4.0
        local tx = ps.tOrigin[1] + (ps.tTarget[1] - ps.tOrigin[1]) * f
        local ty = ps.tOrigin[2] + (ps.tTarget[2] - ps.tOrigin[2]) * f
        local tz = ps.tOrigin[3] + (ps.tTarget[3] - ps.tOrigin[3]) * f
        local ang = f * (math.pi * 0.5)
        local fx, fz = math.sin(ang), math.cos(ang)
        local tQ = ps.M.QuantizePose(tx, ty, tz, fx, 0, fz, 0, 1, 0)
        local tRow = Arr({ps.nHandle, tQ[1], tQ[2], tQ[3], tQ[4], tQ[5], tQ[6], tQ[7], tQ[8], tQ[9], 0, 0})
        local tPkt = Wire({k = "mobs", a = Arr(), p = Arr({tRow})})
        MobSync.OnPacket({sKind = "packet", nType = 0x31, tData = tPkt})
      end

      -- Step PhysicsSync.Update right before measuring so we observe the rendered pose after overlay.
      ps.M.Update(0.016)
      local cx, cy, cz, cfx, _, cfz = PosFwd(ps.nEnt)
      local nDistToTarget = Dist3(cx, cy, cz, ps.tTarget[1], ps.tTarget[2], ps.tTarget[3])
      if ps.nStep >= 4 then
        if ps.nPrevDist ~= nil and nDistToTarget > ps.nPrevDist + 0.05 then
          ps.nRegressions = ps.nRegressions + 1
        end
        ps.nPrevDist = nDistToTarget
      end
      ps.tSamples[#ps.tSamples + 1] = nDistToTarget

      local nFwdDot = cfx * 1.0 + cfz * 0.0
      if ps.nStep >= 4 and s.nStageTime >= 1.2 then
        local bClose = nDistToTarget <= 0.08
        local bRotOk = nFwdDot >= 0.98
        local bMono = ps.nRegressions == 0
        Record("ps_interp", bClose and bRotOk and bMono,
          string.format("dist=%.3fm (want<=0.08) fwdDot=%.3f (want>=0.98) regressions=%d samples=%d",
            nDistToTarget, nFwdDot, ps.nRegressions, #ps.tSamples))
        if not (bClose and bRotOk and bMono) then
          Cleanup()
          SetStage("cleanup")
          return
        end
        SetStage("ps_lease")
        return
      end

      if s.nStageTime >= c_nInterpTimeout then
        Fail("ps_interp", string.format("timeout dist=%.3fm", nDistToTarget))
      end
    end,

    ps_lease = function()
      local ps = s.ps
      -- Switch back to Host role to test live lease arbitration & client pose relay.
      ps.M.SetTestGuest(false)
      ps.M.ResetSnapshot()
      local tParts = ps.M.BuildRoster()
      local nHandle = tParts[1] and tParts[1].a and tParts[1].a[1] and tParts[1].a[1][1] or nil
      if nHandle == nil then
        Fail("ps_lease", "lost physics handle on host rebuild")
        return
      end

      -- Peer 1 claims lease
      ps.M.OnPacket({sKind = "packet", nType = 0x12, nSender = 1, tData = Wire({k = "phys_claim", h = nHandle, seq = 1})})
      local o = ps.M.GetStateForTest().tHostObjs[nHandle]
      local bOwner1 = o ~= nil and o.nOwner == 1 and o.nLeaseSeq >= 1

      -- Competing Peer 2 claims immediately (within 0.25s min hold) -> must be rejected without oscillation
      ps.M.OnPacket({sKind = "packet", nType = 0x12, nSender = 2, tData = Wire({k = "phys_claim", h = nHandle, seq = 99})})
      local bNoOsc = o ~= nil and o.nOwner == 1

      -- Non-owner Peer 2 sends rogue pose -> ignored; Owner Peer 1 sends pose -> accepted & relayed in TakeRows
      local tBad = Arr({nHandle, 99900, 100, 99900, 0, 0, 1000, 0, 1000, 0})
      ps.M.OnPacket({sKind = "packet", nType = 0x12, nSender = 2, tData = Wire({k = "phys_pose", h = nHandle, r = tBad})})
      local tGood = Arr({nHandle, 2250, 50, 2000, 0, 0, 1000, 0, 1000, 0})
      ps.M.OnPacket({sKind = "packet", nType = 0x12, nSender = 1, tData = Wire({k = "phys_pose", h = nHandle, r = tGood})})
      local tRows = ps.M.TakeRows()
      local bRelayed = false
      if type(tRows) == "table" then
        for _, r in ipairs(tRows) do
          if r[1] == nHandle and r[2] == 2250 and r[11] == 1 then
            bRelayed = true
          end
        end
      end

      Record("ps_lease", bOwner1 and bNoOsc and bRelayed,
        string.format("owner1=%s noOsc=%s relayed=%s", tostring(bOwner1), tostring(bNoOsc), tostring(bRelayed)))
      SetStage("ps_release")
    end,

    ps_release = function()
      Cleanup()
      local tSt = s.ps.M.GetStateForTest()
      local bClean = tSt.bTestGuest == false and next(tSt.tClientObjs) == nil and next(tSt.tHostObjs) == nil
      Record("ps_release", bClean, "clean=" .. tostring(bClean))
      SetStage("cleanup")
    end,
  }
end

return Plan
