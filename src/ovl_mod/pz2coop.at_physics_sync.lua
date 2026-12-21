-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): physics object sync (IMP-01).
-- Runs in the flat Sandbox zoo (c_sFlatZoo):
--   ps_spawn    places EN_Large_Ball_Spawner and verifies dynamic Flag_Enrichment discovery
--   ps_roster   feeds JSON-roundtripped 0x30 phys_roster to guest mode and verifies zero-ID spatial binding
--   ps_interp   feeds quantized 0x31 poses (translation + 90-deg rotation) and verifies smooth monotonic
--               interpolation to target without snap-back or nil errors
--   ps_lease    verifies deterministic concurrent lease arbitration (anti-oscillation + owner pose relay)
--   ps_hit      G4: vanilla's FirstPersonCollider (what the walking camera pushes toys with) is driven through
--               the host ball; it must roll >= 1 m and keep its entity + handle (one instance on the host)
--   ps_hit_one_instance  G4: a second spawner 12 m along +Z stands in for the guest's own copy of the zoo; the
--               guest gets the pre-hit roster, then the post-hit poses. Exactly one ball may exist in the guest
--               copy, and its physics body (pose read before the overlay) must sit at the synced pose, not at
--               the old spot (a ghost there is the duplicate players saw)
--   ps_guest_kicks_toy G4: a pusher named like the walker's FirstPersonCollider kicks the guest's re-seated ball: it
--               rolls >= 1 m, the guest claims it and hands it back with one body at the synced spot; the host then
--               takes a peer-kicked ball back where that peer left it (re-seat on lease expiry). The guest runs as
--               slot 2 (bridge players self=2): the host grants 0.3 s after the claim while stale host rows (owner 0,
--               old spot) are still arriving; the toy must not snap back or launch, and the guest must stream
--               phys_pose rows owned by slot 2 that the host accepts from sender 2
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
local select = global.select
local rawget = global.rawget
local Vector3 = require("Vector3")
local Quaternion = require("Quaternion")
local TransformQ = require("TransformQ")

local Plan = module(...)

local c_nSpawnTimeout = 14.0
local c_nInterpTimeout = 6.0
local c_nGuestOffsetZ = 12.0 -- metres between the host ball and the stand-in guest copy
local c_nHitTimeout = 14.0
local c_nGuestSettle = 3.0         -- earliest ps_hit_one_instance verdict (a late duplicate body still shows)
local c_nGuestSettleTimeout = 8.0  -- then poll the same criteria every frame until they hold, at most this long
local c_nGuestSlot = 2      -- a second guest slot: proves the self slot comes from the bridge, not a default of 1
local c_nGrantDelay = 0.3   -- host round trip before the grant row arrives
local c_nLaunchM = 0.5      -- per-frame body jump that counts as a Havok launch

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

  -- Balls of _sPrefab in the strip |z - _nZ| < 6 (the host ball and the stand-in guest copy are 12 m apart).
  local ListBalls = function(_sPrefab, _nZ)
    local tOut = {}
    local sp = World().spatial
    local bOk, tHits = pcall(sp.CylinderQuery, sp, Vector3:new(0, -100, 0), Vector3:new(0, 500, 0), 2000, sp.Flag_Enrichment, 0, 512)
    for _, nEnt in ipairs(bOk and type(tHits) == "table" and tHits or {}) do
      local bName, sRaw = pcall(api.entity.GetEntityName, nEnt)
      local bP, x, y, z = pcall(PosFwd, nEnt)
      if bName and bP and s.ps.M.NormalizePrefabKey(sRaw) == _sPrefab and math.abs(z - _nZ) < 6 then
        tOut[#tOut + 1] = nEnt
      end
    end
    return tOut
  end
  local FindBall = function(_sPrefab, _nZ)
    return ListBalls(_sPrefab, _nZ)[1]
  end
  local CountBalls = function(_sPrefab, _nZ)
    return #ListBalls(_sPrefab, _nZ)
  end

  -- The guest half pretends to sit in bridge slot c_nGuestSlot; always put the real slot back.
  local SetBridgeSelf = function(_nSlot)
    local b = rawget(global, "__PZ2CoopBridgeState")
    local ps = s.ps
    if b == nil or ps == nil then
      return
    end
    if _nSlot ~= nil and not ps.bSelfSaved then
      ps.bSelfSaved, ps.nSelfWas = true, b.nSelfSlot
      b.nSelfSlot = _nSlot
    elseif _nSlot == nil and ps.bSelfSaved then
      ps.bSelfSaved = false
      b.nSelfSlot = ps.nSelfWas
    end
  end

  local Cleanup = function()
    SetBridgeSelf(nil)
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
      -- Follow the handle, not the entity ID: once the pose settles the guest re-seats its body (G4).
      local mBound = ps.M.GetStateForTest().tClientObjs[ps.nHandle]
      if mBound ~= nil and mBound.nEnt ~= nil then
        ps.nEnt = mBound.nEnt
      end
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
      SetStage("ps_hit")
    end,

    ps_hit = function()
      local ps = s.ps
      local tWorld = World()
      local h = ps.hit
      if h == nil then
        ps.M.SetTestGuest(false)
        ps.M.BuildRoster()
        local nHandle = nil
        for nH, o in pairs(ps.M.GetStateForTest().tHostObjs) do
          if o.nEnt == ps.nEnt then
            nHandle = nH
          end
        end
        if nHandle == nil then
          Fail("ps_hit", "host ball entity " .. tostring(ps.nEnt) .. " no longer tracked")
          return
        end
        -- The stand-in guest copy: a second spawner, placed like ps_spawn's, c_nGuestOffsetZ further along +Z.
        local nGy = require("PZ2Coop.AT_Helpers").RaycastGroundY(ps.nAx, ps.nAz + c_nGuestOffsetZ, ps.nAy + 20)
        require("PZ2Coop.BuildSync").OnPacket({
          nType = 0x20,
          tData = {
            k = "p",
            n = "EN_Large_Ball_Spawner",
            x = math.floor(ps.nAx * 100 + 0.5),
            y = math.floor(nGy * 100 + 0.5),
            z = math.floor((ps.nAz + c_nGuestOffsetZ) * 100 + 0.5),
            yaw = 0,
          },
        })
        ps.hit = {nHandle = nHandle}
        return
      end
      if h.nT0 == nil then
        -- ps_interp's overlay stays on the root transform until the solver writes it again: read the start pose
        -- only after 0.6 s of physics ticks.
        if s.nStageTime < 0.6 then
          return
        end
        h.x0, h.y0, h.z0 = PosFwd(ps.nEnt)
        h.nT0 = s.nStageTime
        local tr = TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(h.x0 - 2.5, h.y0 + 0.4, h.z0))
        h.nPusher = api.entity.InstantiatePrefab("FirstPersonCollider", "PZ2CoopTestPusher",
          api.entity.CreateRequestCompletionToken(), tr)
        return
      end

      -- Drive the kinematic capsule through the ball at walking pace (3 m/s for 2 s), then let the ball settle.
      local t = s.nStageTime - h.nT0
      if h.nPusher ~= nil then
        if t <= 2.2 then
          local x = h.x0 - 2.5 + math.min(t, 2.0) * 3.0
          pcall(tWorld.transform.SetTransform, tWorld.transform, h.nPusher,
            TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(x, h.y0 + 0.4, h.z0)))
        else
          pcall(api.entity.DestroyEntity, h.nPusher)
          h.nPusher = nil
        end
        return
      end
      local cx, cy, cz = PosFwd(ps.nEnt)
      if h.tLast == nil or s.nStageTime - h.tLast[4] >= 0.5 then
        local bSettled = h.tLast ~= nil and Dist3(cx, cy, cz, h.tLast[1], h.tLast[2], h.tLast[3]) < 0.02
        h.tLast = {cx, cy, cz, s.nStageTime}
        h.nGuestBall = h.nGuestBall or FindBall(ps.sPrefab, ps.nAz + c_nGuestOffsetZ)
        if bSettled and h.nGuestBall ~= nil then
          ps.M.BuildRoster()
          local tSt = ps.M.GetStateForTest()
          local nInZone, nSameHandle = 0, false
          for nH, o in pairs(tSt.tHostObjs) do
            local bW, x, y, z = pcall(PosFwd, o.nEnt)
            if bW and o.sPrefab == ps.sPrefab and math.abs(z - ps.nAz) < 6 then
              nInZone = nInZone + 1
              nSameHandle = nSameHandle or (nH == h.nHandle and o.nEnt == ps.nEnt)
            end
          end
          local nMoved = Dist3(cx, cy, cz, h.x0, h.y0, h.z0)
          local bOk = nMoved >= 1.0 and nInZone == 1 and nSameHandle
          Record("ps_hit", bOk, string.format("moved=%.2fm (want>=1) hostBalls=%d (want 1) sameHandle=%s guestCopy=%s",
            nMoved, nInZone, tostring(nSameHandle), tostring(h.nGuestBall)))
          if not bOk then
            Cleanup()
            SetStage("cleanup")
            return
          end
          h.tHostNow = {cx, cy, cz}
          SetStage("ps_hit_one_instance")
          return
        end
      end
      if t >= c_nHitTimeout then
        Fail("ps_hit", string.format("ball did not settle / guest copy missing after %.1fs (guestCopy=%s)", t,
          tostring(h.nGuestBall)))
      end
    end,

    ps_hit_one_instance = function()
      local ps = s.ps
      local h = ps.hit
      local MobSync = require("PZ2Coop.MobSync")
      if h.bGuest == nil then
        h.bGuest = true
        ps.M.SetTestGuest(true)
        ps.M.ResetSnapshot()
        -- The roster the guest got before the hit (host coordinates mapped into the stand-in guest copy).
        local tRow = Arr({h.nHandle, ps.sPrefab, math.floor(h.x0 * 100 + 0.5), math.floor(h.y0 * 100 + 0.5),
          math.floor((h.z0 + c_nGuestOffsetZ) * 100 + 0.5), 0, 0})
        ps.M.OnPacket({sKind = "packet", nType = 0x30, tData = Wire({k = "phys_roster", n = 900001, p = 1, c = 1, a = Arr({tRow})})})
        local m = ps.M.GetStateForTest().tClientObjs[h.nHandle]
        if m == nil or m.nEnt ~= h.nGuestBall then
          Record("ps_hit_one_instance", false, "guest copy not bound: bound=" .. tostring(m and m.nEnt) ..
            " guestCopy=" .. tostring(h.nGuestBall))
          SetStage("ps_guest_kicks_toy")
          return
        end
        h.nRowAt = -1
        h.nT1 = s.nStageTime
      end

      -- Host streams the post-hit pose at 10 Hz (0x31 field p), as MobSync does.
      if s.nStageTime - h.nRowAt >= 0.1 then
        h.nRowAt = s.nStageTime
        local hx, hy, hz, hfx, hfy, hfz = PosFwd(ps.nEnt)
        local tr = World().transform:CalculateWorldTransform(ps.nEnt)
        local u = tr:GetU()
        local tQ = ps.M.QuantizePose(hx, hy, hz + c_nGuestOffsetZ, hfx, hfy, hfz, u:GetX(), u:GetY(), u:GetZ())
        local tRow = Arr({h.nHandle, tQ[1], tQ[2], tQ[3], tQ[4], tQ[5], tQ[6], tQ[7], tQ[8], tQ[9], 0, 0})
        MobSync.OnPacket({sKind = "packet", nType = 0x31, tData = Wire({k = "mobs", a = Arr(), p = Arr({tRow})})})
        h.tTarget = {hx, hy, hz + c_nGuestOffsetZ}
      end
      if s.nStageTime - h.nT1 < c_nGuestSettle then
        return
      end

      local m = ps.M.GetStateForTest().tClientObjs[h.nHandle]
      local nBalls = CountBalls(ps.sPrefab, ps.nAz + c_nGuestOffsetZ)
      local tSim = m and m.tPrevSim or nil
      local nGhost = tSim and Dist3(tSim[1], tSim[2], tSim[3], h.tTarget[1], h.tTarget[2], h.tTarget[3]) or -1
      local bAlive = m ~= nil and m.nEnt ~= nil and select(2, pcall(World().transform.HasTransform, World().transform, m.nEnt)) == true
      local bOk = nBalls == 1 and bAlive and nGhost >= 0 and nGhost <= 0.35
      -- The guest copy can still be interpolating towards the host's post-hit pose at 3 s (seen: bodyToSynced=8.97m);
      -- the kick stage then starts from the wrong spot. Keep streaming and re-check until it holds or times out.
      if not bOk and s.nStageTime - h.nT1 < c_nGuestSettleTimeout then
        return
      end
      Record("ps_hit_one_instance", bOk,
        string.format("guestBalls=%d (want 1) bodyToSynced=%.2fm (want<=0.35) bound=%s alive=%s after=%.1fs (max %.0f) | owner=%s bridgeSelf=%s sinceRow=%.2f sinceClaim=%.2f sinceReseat=%.2f",
          nBalls, nGhost, tostring(m and m.nEnt), tostring(bAlive), s.nStageTime - h.nT1, c_nGuestSettleTimeout, tostring(m and m.nOwner),
          tostring(select(2, require("PZ2Coop.Bridge").GetPlayers())), m and ps.M.GetStateForTest().nClock - (m.nAt or 0) or -1,
          m and ps.M.GetStateForTest().nClock - (m.nLastClaimAt or -10) or -1, m and ps.M.GetStateForTest().nClock - (m.nReseatAt or -10) or -1))
      SetStage("ps_guest_kicks_toy")
    end,

    -- G4 follow-up: the guest walker's pusher (vanilla FirstPersonCollider) kicks the re-seated toy like vanilla.
    -- Guest half: the toy rolls >= 1 m, the guest claims it, takes the host's grant, and after handing it back it
    -- keeps exactly one body at the synced spot. Host half: the host takes the toy back where the guest left it.
    ps_guest_kicks_toy = function()
      local ps = s.ps
      local h = ps.hit
      local tWorld = World()
      local St = ps.M.GetStateForTest
      local k = h.kick
      local Row = function(_nHandle, _nEnt, _x, _y, _z, _nOwner, _nSeq)
        local tr = tWorld.transform:CalculateWorldTransform(_nEnt)
        local f, u = tr:GetF(), tr:GetU()
        local tQ = ps.M.QuantizePose(_x, _y, _z, f:GetX(), f:GetY(), f:GetZ(), u:GetX(), u:GetY(), u:GetZ())
        return Arr({_nHandle, tQ[1], tQ[2], tQ[3], tQ[4], tQ[5], tQ[6], tQ[7], tQ[8], tQ[9], _nOwner, _nSeq})
      end
      local SendRow = function(_tRow)
        require("PZ2Coop.MobSync").OnPacket({sKind = "packet", nType = 0x31, tData = Wire({k = "mobs", a = Arr(), p = Arr({_tRow})})})
      end
      local Finish = function(_bOk, _sWhy)
        if k ~= nil and k.nPusher ~= nil then
          pcall(api.entity.DestroyEntity, k.nPusher)
          k.nPusher = nil
        end
        SetBridgeSelf(nil)
        Record("ps_guest_kicks_toy", _bOk, _sWhy)
        SetStage("ps_release")
      end
      local Settled = function(_nEnt)
        local x, y, z = PosFwd(_nEnt)
        local bSettled = k.tLast ~= nil and Dist3(x, y, z, k.tLast[1], k.tLast[2], k.tLast[3]) < 0.02
        if k.tLast == nil or s.nStageTime - k.tLast[4] >= 0.5 then
          k.tLast = {x, y, z, s.nStageTime}
          return bSettled
        end
        return false
      end

      if k == nil then
        local m = St().tClientObjs[h.nHandle]
        if m == nil or m.nEnt == nil then
          Finish(false, "no synced guest toy (bound=" .. tostring(m and m.nEnt) .. ")")
          return
        end
        local x0, y0, z0 = PosFwd(m.nEnt)
        SetBridgeSelf(c_nGuestSlot)
        St().tTestOut = {}
        local tr = TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(x0 - 2.5, y0 + 0.4, z0))
        h.kick = {sPhase = "push", x0 = x0, y0 = y0, z0 = z0, nT0 = s.nStageTime, nSeq0 = St().nLocalClaimSeq,
          nStaleAt = -1, nMaxJump = 0, nPoses = 0, nClaims = 0, tPrev = {x0, y0, z0},
          nPusher = api.entity.InstantiatePrefab("FirstPersonCollider", "FirstPersonCollider",
            api.entity.CreateRequestCompletionToken(), tr)}
        return
      end
      local t = s.nStageTime - k.nT0

      if k.sPhase == "push" or k.sPhase == "roll" then
        local m = St().tClientObjs[h.nHandle]
        if m == nil or m.nEnt == nil then
          Finish(false, "guest toy unbound during the kick")
          return
        end
        -- Read what the guest sent (test guest mode keeps it in tTestOut): claims, and slot-owned pose rows.
        for _, tPkt in ipairs(St().tTestOut) do
          if tPkt.k == "phys_claim" and tPkt.h == h.nHandle then
            k.nClaims = k.nClaims + 1
            k.nClaimAt = k.nClaimAt or s.nStageTime
            k.nClaimSeq = tPkt.seq
          elseif tPkt.k == "phys_pose" and tPkt.h == h.nHandle and type(tPkt.r) == "table" and tPkt.r[11] == c_nGuestSlot then
            k.nPoses = k.nPoses + 1
            k.tLastPose = tPkt.r
          end
        end
        St().tTestOut = {}
        if k.nClaimAt == nil and m.nClaimSeq ~= nil and St().nLocalClaimSeq > k.nSeq0 then
          k.nClaimAt, k.nClaimSeq = s.nStageTime, m.nClaimSeq -- the claim the walker's kick made
        end
        -- A launch shows as the body jumping further in one frame than any kick moves it.
        local px, py, pz = PosFwd(m.nEnt)
        k.nMaxJump = math.max(k.nMaxJump, Dist3(px, py, pz, k.tPrev[1], k.tPrev[2], k.tPrev[3]))
        k.tPrev = {px, py, pz}
        -- The host keeps streaming its own (stale) pose at 10 Hz: owner 0 until its grant, then our slot.
        if m.tTo ~= nil and s.nStageTime - k.nStaleAt >= 0.1 then
          k.nStaleAt = s.nStageTime
          SendRow(Row(h.nHandle, m.nEnt, k.x0, k.y0, k.z0, k.bGranted and c_nGuestSlot or 0, k.bGranted and k.nSeq or 0))
        end
        -- The host grants the claim to the sender's slot one round trip later.
        if not k.bGranted and k.nClaimAt ~= nil and s.nStageTime - k.nClaimAt >= c_nGrantDelay then
          k.bGranted = true
          k.nSlot, k.nSeq = c_nGuestSlot, k.nClaimSeq
          SendRow(Row(h.nHandle, m.nEnt, k.x0, k.y0, k.z0, k.nSlot, k.nSeq))
        end
        if k.sPhase == "push" then
          if t <= 2.2 then
            pcall(tWorld.transform.SetTransform, tWorld.transform, k.nPusher, TransformQ.FromOrPos(
              Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(k.x0 - 2.5 + math.min(t, 2.0) * 3.0, k.y0 + 0.4, k.z0)))
          else
            pcall(api.entity.DestroyEntity, k.nPusher)
            k.nPusher = nil
            k.sPhase = "roll"
          end
          return
        end
        if Settled(m.nEnt) then
          if not k.bGranted then
            Finish(false, string.format("guest never claimed the kicked toy (claims %d -> %d)", k.nSeq0, St().nLocalClaimSeq))
            return
          end
          -- The guest's lease ends: the host now streams the pose the guest left it at, owner back to the host.
          local x, y, z = PosFwd(m.nEnt)
          k.tLeft = {x, y, z}
          k.nOwnerDuring = m.nOwner
          SendRow(Row(h.nHandle, m.nEnt, x, y, z, 0, k.nSeq))
          SetBridgeSelf(nil)
          k.sPhase = "back"
          k.nBackAt = s.nStageTime
        elseif t >= 14.0 then
          Finish(false, "kicked guest toy did not settle")
        end
        return
      end

      if k.sPhase == "back" then
        if s.nStageTime - k.nBackAt < 1.5 then
          return
        end
        local m = St().tClientObjs[h.nHandle]
        local tSim = m and m.tPrevSim or nil
        k.sGuest = string.format("guest slot %d: claims=%d posesStreamed=%d (want>0) maxFrameJump=%.2fm (want<%.1f) moved=%.2fm (want>=1) claimed=%s ownerDuring=%s ownerBack=%s guestBalls=%d (want 1) bodyToSynced=%.2fm (want<=0.35)",
          c_nGuestSlot, k.nClaims, k.nPoses, k.nMaxJump, c_nLaunchM,
          Dist3(k.tLeft[1], k.tLeft[2], k.tLeft[3], k.x0, k.y0, k.z0), tostring(k.bGranted), tostring(k.nOwnerDuring),
          tostring(m and m.nOwner), CountBalls(ps.sPrefab, ps.nAz + c_nGuestOffsetZ),
          (tSim and m.tTo) and Dist3(tSim[1], tSim[2], tSim[3], m.tTo[1], m.tTo[2], m.tTo[3]) or -1)
        k.bGuestOk = k.nPoses > 0 and k.nMaxJump < c_nLaunchM and
          Dist3(k.tLeft[1], k.tLeft[2], k.tLeft[3], k.x0, k.y0, k.z0) >= 1.0 and k.nOwnerDuring == c_nGuestSlot and
          m ~= nil and m.nOwner == 0 and CountBalls(ps.sPrefab, ps.nAz + c_nGuestOffsetZ) == 1 and tSim ~= nil and
          Dist3(tSim[1], tSim[2], tSim[3], m.tTo[1], m.tTo[2], m.tTo[3]) <= 0.35

        -- Host half: peer slot 2 claims the host ball, streams it 2.5 m along -Z, then stops (lease expires).
        ps.M.SetTestGuest(false)
        ps.M.BuildRoster()
        local nH = nil
        for nHandle, o in pairs(St().tHostObjs) do
          if o.nEnt == ps.nEnt then
            nH = nHandle
          end
        end
        if nH == nil then
          Finish(false, k.sGuest .. " | host ball " .. tostring(ps.nEnt) .. " not tracked")
          return
        end
        local x, y, z = PosFwd(ps.nEnt)
        k.nHostHandle, k.tRemote = nH, {x, y, z - 2.5}
        ps.M.OnPacket({sKind = "packet", nType = 0x12, nSender = c_nGuestSlot, tData = Wire({k = "phys_claim", h = nH, seq = 1})})
        k.sPhase = "host"
        k.nHostT0 = s.nStageTime
        k.nPoseAt = -1
        return
      end

      -- sPhase == "host"
      local nHt = s.nStageTime - k.nHostT0
      local o = St().tHostObjs[k.nHostHandle]
      if nHt < 0.4 and o ~= nil and s.nStageTime - k.nPoseAt >= 0.1 then
        k.nPoseAt = s.nStageTime
        local tRow = Row(k.nHostHandle, o.nEnt, k.tRemote[1], k.tRemote[2], k.tRemote[3], c_nGuestSlot, 0)
        ps.M.OnPacket({sKind = "packet", nType = 0x12, nSender = c_nGuestSlot, tData = Wire({k = "phys_pose", h = k.nHostHandle, r = tRow})})
        k.bHostOwner = k.bHostOwner or (o.nOwner == c_nGuestSlot and o.tRemoteRow ~= nil)
      end
      if nHt < 1.5 or (o ~= nil and (o.nOwner ~= 0 or o.tReseat ~= nil) and nHt < 6.0) then
        return
      end
      local bAlive = o ~= nil and select(2, pcall(tWorld.transform.HasTransform, tWorld.transform, o.nEnt)) == true
      local nBody = -1
      if bAlive then
        local hx, hy, hz = PosFwd(o.nEnt)
        nBody = Dist3(hx, hy, hz, k.tRemote[1], k.tRemote[2], k.tRemote[3])
        ps.nEnt = o.nEnt
      end
      local nHostBalls = CountBalls(ps.sPrefab, ps.nAz)
      local bHostOk = k.bHostOwner == true and bAlive and o.nOwner == 0 and nBody >= 0 and nBody <= 0.35 and nHostBalls == 1 and
        St().tEntToHandle[o.nEnt] == k.nHostHandle
      Finish(k.bGuestOk and bHostOk, string.format("%s | host: owner2+poseRx=%s ownerBack=%s bodyToLeft=%.2fm (want<=0.35) hostBalls=%d (want 1) handle=%s",
        k.sGuest, tostring(k.bHostOwner), tostring(o and o.nOwner), nBody, nHostBalls,
        tostring(o and St().tEntToHandle[o.nEnt] == k.nHostHandle)))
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
