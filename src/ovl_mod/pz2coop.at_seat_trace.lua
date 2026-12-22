-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): seat sit/stand trace (AVA-07 / AVA-09).
-- Measures only, asserts nothing about the motion. Career zoo, because real guests sit on its benches.
--   1. Finds the zoo's seats next to guests (spatial query around each guest, Actions.ClassifyResourceName).
--   2. Own body: sits on up to 3 seats (bench / table / chair), seated 3 s, stands up. Filmed third person from a
--      fixed 3/4 front angle. With loopback the friend body (receiving side) is traced on the same seat.
--   3. NPCs: guests that come within 2 m of a seat slot on the busiest seats are traced; the camera stands first
--      person on a tripod spot in front of the busiest bench.
-- Every frame measures root and hip (AttachPoint on def_c_hips_joint) in the seat slot's frame; one SEATTRACE row per
-- 250 ms keeps the largest one-frame step minus that window's mean step (pop), plus a row at every phase / clip change. tools/seat_trace.py summarises.
-- SHOWCASE_CUE lines let tools/record_showcase.py --plan seat_film_career film it (before / after comparison).
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_nRowSec = 0.25          -- one row per window
local c_sHipBone = "def_c_hips_joint" -- from build/jump_rigs.npz (AM/AF/TM/TF)
local c_nOwnSeatedSec = 3.0
local c_nNpcWatchSec = 150.0
local c_nNpcStartM = 2.0        -- an NPC this close to a slot gets a session
local c_nNpcEndM = 2.5
local c_nNpcSessionMaxSec = 40.0
local c_nNpcMaxActive = 4
local c_nNpcMaxPerKind = 4
local c_nWatchSeats = 6
local c_nGuestScanMax = 80
-- Camera framing knobs (calibrate from a still of the recording). Yaw convention: facing = (sin, cos), as seats use.
local c_nOwnShotYawOff = 0.6    -- camera looks back at the seat front, turned 0.6 rad to one side
local c_nOwnStartFwdM = 2.6     -- own walk-up starts this far in front of the entry point
local c_nTripodDistM = 4.5
local c_nTripodYawOff = 0.55
local c_nShotPitch = -0.12      -- ponytail: guessed sign/size, check a frame of raw.mp4 and adjust
local c_tSeatKinds = {bench = "bench", picnic = "table", restaurant = "table", chair = "chair"}

local WrapAngle = function(_n)
  return math.atan(math.sin(_n), math.cos(_n))
end

local World = function()
  return api.world.GetWorldAPIs()
end

local EmitCue = function(_tCue)
  local bOk, r1, r2 = pcall(api.json.Stringify, _tCue)
  local sJson = (type(r1) == "string" and r1) or (r1 == true and type(r2) == "string" and r2) or nil
  if bOk and type(sJson) == "string" then
    Bridge.Log("SHOWCASE_CUE " .. sJson)
    Bridge.Flush(true)
  end
end

-- World position and facing yaw of an entity, or nil.
local Pose = function(_nEnt)
  if _nEnt == nil then
    return nil
  end
  local bOk, x, y, z, yaw = pcall(function()
    local tr = World().transform:CalculateWorldTransform(_nEnt)
    if tr == nil then
      return nil
    end
    local v = tr.GetPos and tr:GetPos() or tr:Pos()
    local vF = tr:GetF()
    return v:GetX(), v:GetY(), v:GetZ(), math.atan(vF:GetX(), vF:GetZ())
  end)
  if bOk and type(x) == "number" then
    return x, y, z, yaw
  end
  return nil
end

local Alive = function(_nEnt)
  local bOk, bHas = pcall(function()
    return World().transform:HasTransform(_nEnt)
  end)
  return bOk and bHas == true
end

local NewProbe = function(_nParent)
  if _nParent == nil then
    return nil
  end
  local bOk, nId, tok = pcall(function()
    local t = api.entity.CreateRequestCompletionToken()
    return api.entity.InstantiatePrefab("AttachPoint", "PZ2CoopHipProbe", t, nil, _nParent, true,
      {AttachBone = c_sHipBone}), t
  end)
  if bOk and nId ~= nil then
    return {nId = nId, tok = tok}
  end
  return nil
end

local ProbeY = function(_tProbe)
  if _tProbe == nil then
    return nil
  end
  if not _tProbe.bReady then
    local bOk, bDone = pcall(api.entity.HaveRequestsCompleted, _tProbe.tok)
    _tProbe.bReady = bOk and bDone == true
    if not _tProbe.bReady then
      return nil
    end
  end
  local _, y = Pose(_tProbe.nId)
  return y
end

local DropProbe = function(_tProbe)
  if _tProbe ~= nil and Alive(_tProbe.nId) then
    pcall(api.entity.DestroyEntity, _tProbe.nId)
  end
end

-- Phase from the clip, for bodies whose seat state is not ours to read (friend).
local ClipPhase = function(_sClip)
  if _sClip == nil then
    return "free"
  end
  if string.find(_sClip, "Out$") then
    return "exiting"
  end
  if string.find(_sClip, "In$") or string.find(_sClip, "InNoFood$") then
    return "entering"
  end
  if string.find(_sClip, "Sit") then
    return "seated"
  end
  return "free"
end

local NearestSlot = function(_tSlots, _x, _z)
  local tBest, nBest = nil, math.huge
  for _, sl in ipairs(_tSlots or {}) do
    local d = math.sqrt((sl.seatX - _x) ^ 2 + (sl.seatZ - _z) ^ 2)
    if d < nBest then
      tBest, nBest = sl, d
    end
  end
  return tBest, nBest
end

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.sx = nil

  -- One traced body. _sub = {who, kind, sess, nEnt, tProbe}; fields below are filled as it runs.
  local Sample = function(_sub, _nNow, _sPhase, _sClip, _tSlot)
    local x, y, z, yaw = Pose(_sub.nEnt)
    if x == nil or _tSlot == nil then
      return
    end
    local hy = ProbeY(_sub.tProbe)
    if _sub.t0 == nil then
      _sub.t0, _sub.nWinAt, _sub.nMaxRoot, _sub.nMaxHip = _nNow, _nNow, 0, 0
      _sub.nSumRoot, _sub.nSumHip, _sub.nFrames = 0, 0, 0
    end
    if _sub.lx ~= nil and (x - _sub.lx) ^ 2 + (z - _sub.lz) ^ 2 > 9 then
      _sub.lx, _sub.lhy = nil, nil -- teleport (camera shot move), not a pop
    end
    if _sub.lx ~= nil then
      local nStep = math.sqrt((x - _sub.lx) ^ 2 + (y - _sub.ly) ^ 2 + (z - _sub.lz) ^ 2)
      _sub.nMaxRoot = math.max(_sub.nMaxRoot, nStep)
      _sub.nSumRoot, _sub.nFrames = _sub.nSumRoot + nStep, _sub.nFrames + 1
      if hy ~= nil and _sub.lhy ~= nil then
        _sub.nMaxHip = math.max(_sub.nMaxHip, math.abs(hy - _sub.lhy))
        _sub.nSumHip = _sub.nSumHip + math.abs(hy - _sub.lhy)
      end
      -- NPC stillness: near the slot and not moving for 1 s (it really sat down)
      local nFrameStill = nStep < 0.004 and math.sqrt((x - _tSlot.seatX) ^ 2 + (z - _tSlot.seatZ) ^ 2) < 0.45
      _sub.nStillFor = nFrameStill and ((_sub.nStillFor or 0) + (_nNow - (_sub.lt or _nNow))) or 0
      if _sub.nStillFor >= 1.0 then
        _sub.bStill = true
      end
    end
    _sub.lx, _sub.ly, _sub.lz, _sub.lhy, _sub.lt = x, y, z, hy, _nNow
    if hy ~= nil then
      _sub.bHip = true
    end
    _sub.tPhases = _sub.tPhases or {}
    _sub.tPhases[_sPhase] = true
    local sClip = _sClip or "-"
    local bChange = _sPhase ~= _sub.sLastPhase or sClip ~= _sub.sLastClip
    if not bChange and (_nNow - _sub.nWinAt) < c_nRowSec then
      return
    end
    -- Pop = largest one-frame step minus the window's mean step: steady walking reads ~0 at any frame rate.
    local nN = math.max(1, _sub.nFrames)
    local nPopRoot, nPopHip = _sub.nMaxRoot - _sub.nSumRoot / nN, _sub.nMaxHip - _sub.nSumHip / nN
    local dx, dz = x - _tSlot.seatX, z - _tSlot.seatZ
    local fs, fc = math.sin(_tSlot.seatYaw), math.cos(_tSlot.seatYaw)
    Log(string.format("SEATTRACE %s %s %d %.2f %s %s %d %d %d %d %s %d %d %s",
      _sub.who, _sub.kind, _sub.sess, _nNow - _sub.t0, _sPhase, sClip,
      math.floor((dx * fs + dz * fc) * 100 + 0.5), math.floor((dx * fc - dz * fs) * 100 + 0.5),
      math.floor((y - _tSlot.seatY) * 100 + 0.5), math.floor(math.deg(WrapAngle(yaw - _tSlot.seatYaw)) + 0.5),
      hy ~= nil and tostring(math.floor((hy - _tSlot.seatY) * 100 + 0.5)) or "na",
      math.floor(nPopRoot * 100 + 0.5), math.floor(nPopHip * 100 + 0.5), tostring(_tSlot.slot or 0)))
    _sub.sLastPhase, _sub.sLastClip = _sPhase, sClip
    _sub.nWinAt, _sub.nMaxRoot, _sub.nMaxHip = _nNow, 0, 0
    _sub.nSumRoot, _sub.nSumHip, _sub.nFrames = 0, 0, 0
  end

  -- Seat parts the spatial hit belongs to (walks up to 5 parents, as at_seats FindPlacedEntityNear).
  local ResolveSeat = function(_tWorld, _nHit)
    local puppets, placement, trApi = _tWorld.scenery_puppets, _tWorld.placement, _tWorld.transform
    local Actions = require("PZ2Coop.Actions")
    local nCur = _nHit
    for _ = 1, 5 do
      if nCur == nil then
        return nil
      end
      local bPOk, nPid = pcall(puppets.EntityIDToPlacementID, puppets, nCur)
      if bPOk and nPid ~= nil then
        local bROk, sRes = pcall(placement.GetPartResourceName, placement, nPid)
        if bROk and type(sRes) == "string" then
          local sKind = Actions.ClassifyResourceName(sRes)
          if c_tSeatKinds[sKind] ~= nil then
            return nCur, nPid, sRes, sKind
          end
        end
      end
      local bPar, nPar = pcall(trApi.GetParent, trApi, nCur)
      if not bPar or nPar == nil or nPar == nCur then
        return nil
      end
      nCur = nPar
    end
    return nil
  end

  -- sx_find: guests -> nearby seats, scored by how many guests are near. Spread over frames.
  local StepFind = function()
    local tWorld = World()
    local Seats = require("PZ2Coop.Seats")
    local Vector3 = require("Vector3")
    if s.sx == nil then
      local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
      local gy = H.RaycastGroundY(vCam:GetX(), vCam:GetZ(), 0)
      local tNpcs = Seats.CollectNearbyNpcs(tWorld, vCam:GetX(), gy, vCam:GetZ(), 400.0, true)
      s.sx = {tGuests = tNpcs, nScan = 1, tSeats = {}, nTraceSess = 0}
      Log(string.format("seat_trace: %d guests near camera, scanning up to %d", #tNpcs, c_nGuestScanMax))
      return
    end
    local sx = s.sx
    local sp = tWorld.spatial
    local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_PathExtra or 0) | (sp.Flag_Facility or 0) | (sp.Flag_NonStaticScenery or 0)
    for _ = 1, 4 do
      local g = sx.tGuests[sx.nScan]
      if g == nil or sx.nScan > c_nGuestScanMax then
        break
      end
      sx.nScan = sx.nScan + 1
      local bOk, tHits = pcall(sp.SphereQuery, sp, Vector3:new(g.x, g.y + 0.5, g.z), 10.0, nFlags, 0, 64)
      local tCounted = {}
      for _, nHit in ipairs(bOk and type(tHits) == "table" and tHits or {}) do
        local nRoot, nPid, sRes, sKind = ResolveSeat(tWorld, nHit)
        if nRoot ~= nil and not tCounted[nRoot] then
          tCounted[nRoot] = true
          local t = sx.tSeats[nRoot] or {nRoot = nRoot, nPid = nPid, part = sRes, kind = sKind, nScore = 0}
          t.nScore = t.nScore + 1
          sx.tSeats[nRoot] = t
        end
      end
    end
    if sx.tGuests[sx.nScan] ~= nil and sx.nScan <= c_nGuestScanMax then
      return
    end
    -- Rank, discover slots, pick own seats (best of each kind group) and the tripod bench.
    local Actions = require("PZ2Coop.Actions")
    local tList = {}
    for _, t in pairs(sx.tSeats) do
      table.insert(tList, t)
    end
    table.sort(tList, function(a, b) return a.nScore > b.nScore end)
    sx.tWatch, sx.tOwnQueue = {}, {}
    local tGroupTaken = {}
    for _, t in ipairs(tList) do
      local x, y, z, yaw = Pose(t.nRoot)
      if x ~= nil then
        t.wx, t.wy, t.wz, t.wyaw = x, y, z, WrapAngle(yaw)
        t.tSlots = Actions.DiscoverSeatsForEntity(tWorld, t.nRoot, t.part, t.nPid, x, y, z, t.wyaw)
        if type(t.tSlots) == "table" and #t.tSlots > 0 then
          if #sx.tWatch < c_nWatchSeats then
            table.insert(sx.tWatch, t)
          end
          -- Own sits take the quietest seat of each group (tList is busiest first): busy benches fill up with NPCs
          -- mid-sit ("seat taken by npc during enter") and crowd the shot.
          local sGroup = c_tSeatKinds[t.kind]
          if tGroupTaken[sGroup] == nil then
            table.insert(sx.tOwnQueue, t)
          else
            sx.tOwnQueue[tGroupTaken[sGroup]] = t
          end
          tGroupTaken[sGroup] = tGroupTaken[sGroup] or #sx.tOwnQueue
          if sx.tTripod == nil and t.kind == "bench" then
            sx.tTripod = t
          end
        end
      end
    end
    sx.tTripod = sx.tTripod or sx.tWatch[1]
    local tNames = {}
    for _, t in ipairs(sx.tWatch) do
      table.insert(tNames, string.format("%s(%s,score=%d,slots=%d)", t.part, t.kind, t.nScore, #t.tSlots))
    end
    Log("seat_trace: seats " .. table.concat(tNames, " "))
    if sx.tTripod == nil then
      Record("seat_trace_own", false, string.format("no seats found near %d guests", #sx.tGuests))
      SetStage("cleanup")
      return
    end
    SetStage("sx_run")
  end

  -- NPC watch: start sessions near watched slots every 0.5 s, sample active sessions every frame.
  local StepNpcs = function(_nNow)
    local sx = s.sx
    local tWorld = World()
    sx.tNpcSess = sx.tNpcSess or {}
    sx.tNpcPerKind = sx.tNpcPerKind or {}
    if _nNow >= (sx.nNpcScanAt or 0) then
      sx.nNpcScanAt = _nNow + 0.5
      local Seats = require("PZ2Coop.Seats")
      local nActive = 0
      for _ in pairs(sx.tNpcSess) do
        nActive = nActive + 1
      end
      for _, t in ipairs(sx.tWatch) do
        local tNpcs = Seats.CollectNearbyNpcs(tWorld, t.wx, t.wy, t.wz, 4.0, true)
        for _, n in ipairs(tNpcs) do
          if sx.tNpcSess[n.id] == nil and nActive < c_nNpcMaxActive and (sx.tNpcPerKind[t.kind] or 0) < c_nNpcMaxPerKind then
            local sl, d = NearestSlot(t.tSlots, n.x, n.z)
            if sl ~= nil and d < c_nNpcStartM and math.abs(n.y - sl.seatY) < 1.2 then
              local bVis, nVis = pcall(tWorld.guests.GetGuestVisualEntityID, tWorld.guests, n.id)
              if bVis and nVis ~= nil then
                sx.nTraceSess = sx.nTraceSess + 1
                sx.tNpcSess[n.id] = {who = "npc", kind = t.kind, sess = sx.nTraceSess, nEnt = nVis, seat = t,
                  tProbe = NewProbe(nVis), nStart = _nNow, bTripod = t == sx.tTripod}
                sx.tNpcPerKind[t.kind] = (sx.tNpcPerKind[t.kind] or 0) + 1
                nActive = nActive + 1
              end
            end
          end
        end
      end
    end
    for nId, sub in pairs(sx.tNpcSess) do
      local x, _, z = Pose(sub.nEnt)
      local sl, d = nil, math.huge
      if x ~= nil then
        sl, d = NearestSlot(sub.seat.tSlots, x, z)
      end
      if x == nil or d > c_nNpcEndM or (_nNow - sub.nStart) > c_nNpcSessionMaxSec then
        DropProbe(sub.tProbe)
        sx.tNpcSess[nId] = nil
        sx.tNpcDone = sx.tNpcDone or {}
        table.insert(sx.tNpcDone, sub)
      else
        Sample(sub, _nNow, (sub.nStillFor or 0) >= 0.5 and "still" or (d < 0.30 and "near" or "walk"), nil, sl)
      end
    end
  end

  -- Moves the walking eye to (x, ground + 1.6, z) looking along yaw / pitch (as Presence's TeleportLocalToEyePose).
  local ShotTo = function(_x, _z, _yHint, _nYaw, _nPitch)
    local Vector3 = require("Vector3")
    local gy = H.RaycastGroundY(_x, _z, _yHint)
    pcall(function()
      World().CameraModeManager:RequestMode("Walking", {vStartingPos = Vector3:new(_x, gy + 1.6, _z),
        vStartingYPR = Vector3:new(_nYaw, _nPitch, 0), bIsWildArea = true, bMagnifyEnabled = false, bWalkingRotateLock = true})
    end)
  end

  local TripodShot = function(_t)
    local cx, cz, n = 0, 0, 0
    for _, sl in ipairs(_t.tSlots) do
      cx, cz, n = cx + sl.seatX, cz + sl.seatZ, n + 1
    end
    cx, cz = cx / n, cz / n
    local nFace = _t.tSlots[1].seatYaw + c_nTripodYawOff
    local px, pz = cx + math.sin(nFace) * c_nTripodDistM, cz + math.cos(nFace) * c_nTripodDistM
    require("PZ2Coop.Presence").SetThirdPerson(false)
    ShotTo(px, pz, _t.wy, math.atan(cx - px, cz - pz), c_nShotPitch)
  end

  local OwnShot = function(_t)
    local Presence = require("PZ2Coop.Presence")
    local Seats = require("PZ2Coop.Seats")
    local sl = Seats.PickBestFreeSeat(World(), _t.nRoot, _t.kind, _t.part, _t.nPid, _t.wx, _t.wy, _t.wz, _t.wyaw,
      _t.wx, _t.wy, _t.wz, "AM", {}, Seats.CollectNearbyNpcs(World(), _t.wx, _t.wy, _t.wz, 6.0, true)) or _t.tSlots[1]
    local fs, fc = math.sin(sl.seatYaw), math.cos(sl.seatYaw)
    local px, pz = sl.entryX + fs * c_nOwnStartFwdM + fc * 0.8, sl.entryZ + fc * c_nOwnStartFwdM - fs * 0.8
    Presence.SetThirdPerson(true)
    ShotTo(px, pz, sl.entryY, WrapAngle(sl.seatYaw + math.pi + c_nOwnShotYawOff), c_nShotPitch)
    return sl
  end

  -- Loopback's mirror friend sits on our own slot and would refuse / move our sit ("seat taken by player").
  -- While own sits are traced, occupancy ignores friends; restored afterwards. Test-only wrap.
  local IgnoreFriends = function(_bOn)
    local Seats = require("PZ2Coop.Seats")
    local sx = s.sx
    if _bOn and sx.fnOccOrig == nil then
      sx.fnOccOrig = Seats.IsSlotOccupied
      Seats.IsSlotOccupied = function(_tSlot, _tFriends, _tNpcs)
        return sx.fnOccOrig(_tSlot, {}, _tNpcs)
      end
    elseif not _bOn and sx.fnOccOrig ~= nil then
      Seats.IsSlotOccupied = sx.fnOccOrig
      sx.fnOccOrig = nil
    end
  end

  local StepRun = function()
    local sx = s.sx
    local nNow = s.nStageTime
    local Actions = require("PZ2Coop.Actions")
    local Presence = require("PZ2Coop.Presence")
    local Vector3 = require("Vector3")
    local bLoop = s.tPlan ~= nil and s.tPlan.loopback == true
    sx.sub = sx.sub or "walk"

    if sx.sub == "walk" then
      if not sx.bWalkReq then
        sx.bWalkReq = true
        local t = sx.tOwnQueue[1] or sx.tTripod
        Presence.SetThirdPerson(true)
        require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {vStartingPos = Vector3:new(t.wx, t.wy + 1.6, t.wz + 4)})
        return
      end
      local tBody = Presence.GetOwnBody()
      local tFB = Presence.GetFriendBody()
      local bOwn = tBody ~= nil and tBody.nAvatar ~= nil and tBody.tAnim ~= nil
      if bOwn and (not bLoop or (tFB ~= nil and tFB.nAvatar ~= nil) or nNow >= 20.0) and nNow >= 2.0 then
        EmitCue({event = "showcase_ready", id = "seat_trace"})
        sx.nOwnIdx, sx.sub = 1, "own_pos"
      elseif nNow >= 25.0 then
        Record("seat_trace_own", false, "own avatar never built")
        SetStage("cleanup")
      end
      return
    end

    StepNpcs(nNow)

    if sx.sub == "own_pos" then
      local t = sx.tOwnQueue[sx.nOwnIdx]
      if t == nil then
        sx.sub = "npc_pos"
        return
      end
      IgnoreFriends(bLoop)
      sx.tOwnSlot = OwnShot(t)
      sx.nAt, sx.sub = nNow, "own_settle"
    elseif sx.sub == "own_settle" and nNow - sx.nAt >= 1.5 then
      local t = sx.tOwnQueue[sx.nOwnIdx]
      EmitCue({event = "scene_start", id = "own_" .. t.kind, title = t.part})
      if not Actions.StartSeat(t.kind, t.wx, t.wy, t.wz, t.wyaw, t.nRoot, t.part, t.nPid) then
        Log("seat_trace: StartSeat refused on " .. t.part)
        EmitCue({event = "scene_end", id = "own_" .. t.kind})
        sx.nOwnIdx, sx.sub = sx.nOwnIdx + 1, "own_pos"
        return
      end
      local tBody = Presence.GetOwnBody()
      sx.nTraceSess = sx.nTraceSess + 1
      sx.tOwn = {who = "own", kind = t.kind, sess = sx.nTraceSess, nEnt = tBody.nAvatar, tProbe = NewProbe(tBody.nAvatar)}
      local tFB = bLoop and Presence.GetFriendBody() or nil
      if tFB ~= nil and tFB.nAvatar ~= nil then
        sx.tFriend = {who = "friend", kind = t.kind, sess = sx.nTraceSess, nEnt = tFB.nAvatar, tProbe = NewProbe(tFB.nAvatar)}
      end
      sx.nAt, sx.nSeatedAt, sx.nFreeAt, sx.sub = nNow, nil, nil, "own_sit"
    elseif sx.sub == "own_sit" then
      local tAct = Actions.GetActiveSeat()
      if tAct ~= nil and tAct.seatX ~= nil then
        sx.tOwnSlot = {seatX = tAct.seatX, seatY = tAct.seatY, seatZ = tAct.seatZ, seatYaw = tAct.seatYaw, slot = tAct.slot}
      end
      local tBody = Presence.GetOwnBody()
      Sample(sx.tOwn, nNow, tAct and tAct.phase or "free", tBody and tBody.tAnim and tBody.tAnim.sOverrideSuffix, sx.tOwnSlot)
      if sx.tFriend ~= nil then
        local tFB = Presence.GetFriendBody()
        local sClip = tFB and tFB.tAnim and tFB.tAnim.sOverrideSuffix or nil
        local tFS = Actions.GetFriendSeat ~= nil and Actions.GetFriendSeat() or nil
        Sample(sx.tFriend, nNow, tFS ~= nil and tFS.phase or ClipPhase(sClip), sClip, sx.tOwnSlot)
      end
      if tAct ~= nil and tAct.phase == "seated" then
        sx.nSeatedAt = sx.nSeatedAt or nNow
        if nNow - sx.nSeatedAt >= c_nOwnSeatedSec then
          Actions.StandUp(false)
        end
      elseif tAct == nil then
        sx.nFreeAt = sx.nFreeAt or nNow
      end
      if (sx.nFreeAt ~= nil and nNow - sx.nFreeAt >= 1.2) or nNow - sx.nAt >= 25.0 then
        if tAct ~= nil then
          Actions.StandUp(true)
        end
        DropProbe(sx.tOwn.tProbe)
        sx.tOwnDone = sx.tOwnDone or {}
        table.insert(sx.tOwnDone, sx.tOwn)
        if sx.tFriend ~= nil then
          DropProbe(sx.tFriend.tProbe)
          sx.tFriendDone = sx.tFriendDone or {}
          table.insert(sx.tFriendDone, sx.tFriend)
        end
        sx.tOwn, sx.tFriend = nil, nil
        EmitCue({event = "scene_end", id = "own_" .. sx.tOwnQueue[sx.nOwnIdx].kind})
        sx.nOwnIdx, sx.sub = sx.nOwnIdx + 1, "own_pos"
      end
    elseif sx.sub == "npc_pos" then
      IgnoreFriends(false)
      TripodShot(sx.tTripod)
      EmitCue({event = "scene_start", id = "npc_" .. sx.tTripod.kind, title = sx.tTripod.part})
      sx.nAt, sx.sub = nNow, "npc_watch"
    elseif sx.sub == "npc_watch" then
      local nTripodSat = 0
      for _, sub in ipairs(sx.tNpcDone or {}) do
        if sub.bTripod and sub.bStill then
          nTripodSat = nTripodSat + 1
        end
      end
      if nTripodSat >= 2 or nNow - sx.nAt >= c_nNpcWatchSec then
        EmitCue({event = "scene_end", id = "npc_" .. sx.tTripod.kind})
        for nId, sub in pairs(sx.tNpcSess) do
          DropProbe(sub.tProbe)
          sx.tNpcSess[nId] = nil
          sx.tNpcDone = sx.tNpcDone or {}
          table.insert(sx.tNpcDone, sub)
        end
        sx.sub = "report"
      end
    elseif sx.sub == "report" then
      -- Data checks only: each says the trace has what tools/seat_trace.py needs.
      local tOwnBad, tKinds = {}, {}
      for _, sub in ipairs(sx.tOwnDone or {}) do
        local p = sub.tPhases or {}
        table.insert(tKinds, sub.kind)
        if not (p.entering and p.seated and p.exiting) then
          table.insert(tOwnBad, sub.kind)
        end
      end
      Record("seat_trace_own", #tKinds > 0 and #tOwnBad == 0, string.format("kinds=%s missingPhases=%s hip=%s",
        table.concat(tKinds, ","), table.concat(tOwnBad, ","), tostring(sx.tOwnDone and sx.tOwnDone[1] and sx.tOwnDone[1].bHip)))
      if bLoop then
        local nOk = 0
        for _, sub in ipairs(sx.tFriendDone or {}) do
          local p = sub.tPhases or {}
          if p.entering and p.seated and p.exiting then
            nOk = nOk + 1
          end
        end
        Record("seat_trace_friend", nOk > 0 and nOk == #(sx.tFriendDone or {}),
          string.format("sessions=%d complete=%d", #(sx.tFriendDone or {}), nOk))
      end
      local nSat, nAll, bHip = 0, #(sx.tNpcDone or {}), false
      for _, sub in ipairs(sx.tNpcDone or {}) do
        nSat = nSat + (sub.bStill and 1 or 0)
        bHip = bHip or sub.bHip == true
      end
      Record("seat_trace_npc", nSat > 0, string.format("sessions=%d sat=%d hipProbe=%s", nAll, nSat, bHip and "ok" or "none"))
      IgnoreFriends(false)
      Presence.SetThirdPerson(false)
      pcall(function() require("Editors.Shared.BaseUIMode").SetNewMode("Select") end)
      SetStage("cleanup")
    end
  end

  return {
    sx_find = StepFind,
    sx_run = StepRun,
  }
end
