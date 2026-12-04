-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): co-op Research Vehicle regression (batch VEH-01..05).
-- Solo emulation of a remote peer: loopback mirrors our own presence pose/avatar as the "friend", the friend's seat is
-- written into the Vehicles seat registry (loopback ignores echoed seat packets by design) and the friend's driving is
-- fed as validated 0x13 "vpose" packets through Vehicles.OnPacket, exactly as the network path delivers them.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local pairs = global.pairs
local table = global.table
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  local RaycastGroundY = H.RaycastGroundY

  local c_nPosePacket = 0x13
  local c_nEventPacket = 0x12
  local c_nFeedSpeed = 5.0 -- m/s friend driving speed fed during the exit check

  local Vehicles = function()
    return require("PZ2Coop.Vehicles")
  end
  local Presence = function()
    return require("PZ2Coop.Presence")
  end

  local SetFriendSeat = function(_nSeat)
    local st = Vehicles().GetState()
    for i = 1, 4 do
      if st.tSeats[i] ~= nil and st.tSeats[i].peer == 0 then
        st.tSeats[i] = nil
      end
    end
    if _nSeat ~= nil then
      st.tSeats[_nSeat] = {peer = 0, name = "Mirror"}
    end
  end

  -- Registry vid of the test vehicle: real senders always stamp it, and vid-less packets are dropped once the park
  -- holds more than one vehicle (IMP-04 multi-vehicle routing).
  local TestVid = function()
    local tMap = Vehicles().GetState().tEntToVid
    return s.vc ~= nil and tMap ~= nil and tMap[s.vc.nVeh] or nil
  end

  local VehPose = function(_nVeh)
    local tWorld = api.world.GetWorldAPIs()
    local tr = tWorld.transform:CalculateWorldTransform(_nVeh)
    if tr == nil then
      return nil
    end
    local vP = tr:GetPos()
    local vU = tr:GetU()
    local nYaw = tr:GetOr():ToYawPitchRoll():GetX()
    return vP:GetX(), vP:GetY(), vP:GetZ(), nYaw, vU:GetY()
  end

  local FeedPose = function(_x, _y, _z, _yaw, _spd, _steer)
    Vehicles().OnPacket({
      nType = c_nPosePacket,
      tData = {k = "vpose", vid = TestVid(), x = _x, y = _y, z = _z, yaw = _yaw, pitch = 0, roll = 0, spd = _spd or 0, steer = _steer or 0},
    })
  end

  local ClipInfo = function(_tBody)
    if _tBody == nil or _tBody.tAnim == nil or _tBody.nAvatar == nil then
      return nil, "no-body"
    end
    local bPlaying = nil
    pcall(function()
      bPlaying = api.animationcontrol.IsRequestedBaseAnimationPlayingNow(_tBody.nAvatar)
    end)
    return _tBody.tAnim.sClip, string.format("%s(anim=%s,hidden=%s,play=%s)", tostring(_tBody.tAnim.sClip),
      tostring(_tBody.tAnim.bAnimated), tostring(_tBody.bHidden), tostring(bPlaying))
  end

  local EndsWith = function(_s, _sSuffix)
    return type(_s) == "string" and string.sub(_s, -#_sSuffix) == _sSuffix
  end

  local StepSetup = function()
    local tWorld = api.world.GetWorldAPIs()
    local Vector3 = require("Vector3")
    local Quaternion = require("Quaternion")
    local TransformQ = require("TransformQ")
    if s.vc == nil then
      local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
      local gx, gz = vCam:GetX() + 6, vCam:GetZ() + 6
      local gy = RaycastGroundY(gx, gz, vCam:GetY() - 10)
      local bOk, nV = pcall(api.entity.InstantiatePrefab, "VEH_Staff_Buggy", "AutotestCoopBuggy", nil,
        TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(gx, gy + 0.25, gz)),
        api.entity.NullEntityID, true, {})
      s.vc = {gx = gx, gy = gy, gz = gz, nVeh = (bOk and nV) or nil, phase = "spawn", t = 0}
      Log(string.format("vc_setup: buggy ok=%s id=%s at (%.1f,%.1f,%.1f)", tostring(bOk), tostring(nV), gx, gy, gz))
      if not bOk or nV == nil then
        Record("vc_setup", false, "VEH_Staff_Buggy spawn failed: " .. tostring(nV))
        SetStage("cleanup")
      end
      return
    end
    local vc = s.vc
    if not tWorld.transform:HasTransform(vc.nVeh) or s.nStageTime < 1.0 then
      if s.nStageTime >= 15.0 then
        Record("vc_setup", false, "buggy never got a transform")
        SetStage("cleanup")
      end
      return
    end
    -- Enter as Front Passenger (seat 2): we are the non-driving peer for the whole plan.
    require("Editors.Shared.BaseUIMode").SetNewMode("DriveVehicle", {nVehicle = vc.nVeh, nSeat = 2, bThirdPersonCamera = true})
    Record("vc_setup", true, "veh=" .. tostring(vc.nVeh))
    SetStage("vc_driver")
  end

  -- VEH-02: a remote driver in Seat 1 must use the vanilla motion-graph driver rig (isBuggyDriver + steering),
  -- not the seated passenger clip on the presence body.
  local StepDriver = function()
    local vc = s.vc
    local st = Vehicles().GetState()
    if vc.bDriverSeatSet == nil then
      if s.nStageTime < 1.0 then
        return
      end
      vc.bDriverSeatSet = true
      SetFriendSeat(1)
      Log("vc_driver: local seat=" .. tostring(st.nLocalSeat) .. ", friend -> seat 1")
    end
    local x, y, z, yaw = VehPose(vc.nVeh)
    if x ~= nil then
      FeedPose(x, y, z, yaw, 0, 0.6)
    end
    local tFD = st.tFriendDriver
    local bRig = tFD ~= nil and tFD.nAvatar ~= nil and api.world.GetWorldAPIs().transform:HasTransform(tFD.nAvatar) == true
    local tFB = Presence().GetFriendBody()
    local bBodyHidden = tFB ~= nil and tFB.bHidden == true
    if (bRig and bBodyHidden and s.nStageTime >= 3.0) or s.nStageTime >= 12.0 then
      local _, sFriend = ClipInfo(tFB)
      Record("veh_remote_driver_rig", st.nLocalSeat == 2 and bRig and bBodyHidden,
        string.format("localSeat=%s rig=%s rigAvatar=%s steer=%s friendBody=%s", tostring(st.nLocalSeat), tostring(bRig),
          tostring(tFD and tFD.nAvatar), tostring(tFD and tFD.nSteer), sFriend))
      SetFriendSeat(3)
      SetStage("vc_seated")
    end
  end

  -- VEH-03: seated avatars (friend in Back Left, own body in Front Passenger) must play $OnRideSitIdle, never standing idle.
  local StepSeated = function()
    local st = Vehicles().GetState()
    local tFD = st.tFriendDriver
    local tFB = Presence().GetFriendBody()
    local tOB = Presence().GetOwnBody()
    local sFriendClip, sFriend = ClipInfo(tFB)
    local sOwnClip, sOwn = ClipInfo(tOB)
    local bFriendOk = EndsWith(sFriendClip, "$OnRideSitIdle") and tFB.bHidden ~= true and tFB.nVehicleParent == s.vc.nVeh
    local bOwnOk = EndsWith(sOwnClip, "$OnRideSitIdle") and tOB.nVehicleParent == s.vc.nVeh
    if (bFriendOk and bOwnOk and s.nStageTime >= 3.0) or s.nStageTime >= 10.0 then
      Record("veh_seated_clips", bFriendOk and bOwnOk and tFD == nil,
        string.format("friend(seat3)=%s own(seat2)=%s driverRigLeft=%s", sFriend, sOwn, tostring(tFD ~= nil)))
      SetStage("vc_many")
    end
  end

  -- Four players in one buggy: slot 1 drives, we sit in seat 2, slots 2 and 3 in the back. Seats are written into the
  -- registry (loopback ignores seat packets); looks and poses arrive as packets.
  local StepMany = function()
    local vc = s.vc
    local st = Vehicles().GetState()
    local P = Presence()
    local tM = vc.tMany
    if tM == nil then
      tM = {}
      vc.tMany = tM
      local tLook = P.GetFriendAvatarData(0)
      for n = 1, 3 do
        P.OnPacket({nType = 0x12, nSender = n, tData = tLook})
      end
      SetFriendSeat(nil)
      st.tSeats[1], st.tSeats[3], st.tSeats[4] = {peer = 1, name = "P1"}, {peer = 2, name = "P2"}, {peer = 3, name = "P3"}
      tM.x, tM.y, tM.z, tM.yaw = VehPose(vc.nVeh)
    end
    for n = 1, 3 do
      P.OnPacket({nType = 0x10, nSender = n, tData = {cx = tM.x, cy = tM.y + 1.55, cz = tM.z, px = tM.x, py = tM.y, pz = tM.z,
        yaw = 0, pitch = 0, m = 1}})
    end
    local Pose = function(_nSlot, _nDx)
      Vehicles().OnPacket({nType = c_nPosePacket, nSender = _nSlot, tData = {k = "vpose", vid = TestVid(), x = tM.x + _nDx, y = tM.y, z = tM.z,
        yaw = tM.yaw, pitch = 0, roll = 0, spd = 0, steer = 0}})
    end
    if tM.sPhase == nil then
      local tFD = st.tFriendDriver
      local b1 = P.GetFriendBody(1)
      local bRig = tFD ~= nil and tFD.nAvatar ~= nil and tFD.co == nil and b1 ~= nil and b1.bHidden == true
      local b2, b3 = P.GetFriendBody(2), P.GetFriendBody(3)
      local s2, i2 = ClipInfo(b2)
      local s3, i3 = ClipInfo(b3)
      local bBack = EndsWith(s2, "$OnRideSitIdle") and EndsWith(s3, "$OnRideSitIdle") and b2.nVehicleParent == vc.nVeh and
        b3.nVehicleParent == vc.nVeh and b2.bHidden ~= true and b3.bHidden ~= true
      if not (bRig and bBack and s.nStageTime >= 3.0) and s.nStageTime < 20.0 then
        Pose(1, 0)
        return
      end
      local nGap = -1
      pcall(function()
        local t = api.world.GetWorldAPIs().transform
        local a, b = t:CalculateWorldTransform(b2.tParent.nId):GetPos(), t:CalculateWorldTransform(b3.tParent.nId):GetPos()
        nGap = math.sqrt((a:GetX() - b:GetX()) ^ 2 + (a:GetZ() - b:GetZ()) ^ 2)
      end)
      Record("veh_four_players", st.nLocalSeat == 2 and bRig and bBack and nGap > 0.4, string.format(
        "localSeat=%s driverRig(slot1)=%s slot2(seat3)=%s slot3(seat4)=%s gap=%.2fm", tostring(st.nLocalSeat), tostring(bRig), i2,
        i3, nGap))
      tM.sPhase, tM.nAt = "passenger", s.nStageTime
    end
    local x, _, z = VehPose(vc.nVeh)
    local nMoved = x and math.sqrt((x - tM.x) ^ 2 + (z - tM.z) ^ 2) or -1
    if tM.sPhase == "passenger" then
      Pose(1, 0)
      Pose(2, 4.0) -- slot 2 is a passenger: must be ignored
      tM.nPassenger = math.max(tM.nPassenger or 0, nMoved)
      if s.nStageTime - tM.nAt >= 2.0 then
        tM.sPhase, tM.nAt = "driver", s.nStageTime
      end
    elseif tM.sPhase == "driver" then
      Pose(1, math.min(4.0, (s.nStageTime - tM.nAt) * 3.0))
      if s.nStageTime - tM.nAt >= 3.0 then
        Record("veh_only_driver_moves", tM.nPassenger < 0.3 and math.abs(nMoved - 4.0) < 0.5, string.format(
          "moved by passenger=%.2fm by driver=%.2fm (want 0, 4)", tM.nPassenger, nMoved))
        tM.sPhase, tM.nAt = "leave", s.nStageTime
        local fnHere = Bridge.IsPlayerHere
        tM.fnHere = fnHere
        Bridge.IsPlayerHere = function(_n, ...)
          return _n ~= 2 and fnHere(_n, ...)
        end
      end
    elseif s.nStageTime - tM.nAt >= 1.5 then
      Bridge.IsPlayerHere = tM.fnHere
      local b3 = P.GetFriendBody(3)
      Record("veh_leave_frees_seat", st.tSeats[3] == nil and st.tSeats[1] ~= nil and st.tSeats[1].peer == 1 and
        st.tSeats[4] ~= nil and st.tSeats[4].peer == 3 and st.nLocalSeat == 2 and b3 ~= nil and b3.nVehicleParent == vc.nVeh,
        string.format("seat1=%s seat3=%s seat4=%s local=%s", tostring(st.tSeats[1] and st.tSeats[1].peer),
        tostring(st.tSeats[3] and st.tSeats[3].peer), tostring(st.tSeats[4] and st.tSeats[4].peer), tostring(st.nLocalSeat)))
      st.tSeats[1], st.tSeats[4] = nil, nil
      st.tRemotePose, st.tSmoothPose = nil, nil
      SetFriendSeat(3)
      SetStage("vc_lights")
    end
  end

  -- VEH-05: only the Seat 1 occupant may toggle headlights (local L and incoming op = "lights").
  local StepLights = function()
    local st = Vehicles().GetState()
    local bBefore = st.bHeadlightsOn == true
    local bResult = Vehicles().ToggleHeadlights()
    local bAfterLocal = st.bHeadlightsOn == true
    -- Friend is a passenger (seat 3): their toggle must be ignored.
    Vehicles().OnPacket({nType = c_nEventPacket, tData = {k = "vehicle", op = "lights", vid = TestVid(), on = not bBefore}})
    local bAfterPassengerPkt = st.bHeadlightsOn == true
    -- Friend moves to the driver seat: their toggle must apply.
    SetFriendSeat(1)
    Vehicles().OnPacket({nType = c_nEventPacket, tData = {k = "vehicle", op = "lights", vid = TestVid(), on = not bBefore}})
    local bAfterDriverPkt = st.bHeadlightsOn == true
    -- Restore original state through the driver path.
    Vehicles().OnPacket({nType = c_nEventPacket, tData = {k = "vehicle", op = "lights", vid = TestVid(), on = bBefore}})
    local bOk = bAfterLocal == bBefore and bAfterPassengerPkt == bBefore and bAfterDriverPkt == (not bBefore)
    Record("veh_lights_driver_only", bOk,
      string.format("before=%s localPassengerToggle=%s(ret=%s) friendPassengerPkt=%s friendDriverPkt=%s",
        tostring(bBefore), tostring(bAfterLocal), tostring(bResult), tostring(bAfterPassengerPkt), tostring(bAfterDriverPkt)))
    SetStage("vc_exit")
  end

  -- VEH-01: friend drives (fed 0x13 poses), we exit from the passenger seat; the vehicle must keep tracking the
  -- driver's pose (no teleport, no flip) on our screen before and after the exit.
  local StepExit = function()
    local vc = s.vc
    local st = Vehicles().GetState()
    local nDt = 1 / 30
    pcall(function() nDt = api.time.GetDeltaTimeUnscaled() end)
    if vc.tFeed == nil then
      local x, y, z, yaw = VehPose(vc.nVeh)
      vc.tFeed = {x = x, y = y, z = z, yaw = yaw, fx = math.sin(yaw), fz = math.cos(yaw), t = 0}
      vc.nMaxErrBefore, vc.nMaxErrAfter, vc.nMinUp, vc.nMaxSpd, vc.bExited = 0, 0, 1, 0, false
      Log(string.format("vc_exit: feed start (%.2f,%.2f,%.2f) yaw=%.2f", x, y, z, yaw))
    end
    local f = vc.tFeed
    f.t = f.t + nDt
    f.x = f.x + f.fx * c_nFeedSpeed * nDt
    f.z = f.z + f.fz * c_nFeedSpeed * nDt
    f.y = RaycastGroundY(f.x, f.z, f.y) + 0.25
    FeedPose(f.x, f.y, f.z, f.yaw, c_nFeedSpeed, 0)

    if not vc.bExited and f.t >= 2.0 then
      vc.bExited = true
      local x, y, z, yaw = VehPose(vc.nVeh)
      local Vector3 = require("Vector3")
      -- Same mode switch the vehicle exit key performs (fnSwitchToWalk), 2.2 m off the passenger side.
      local rx, rz = math.cos(yaw), -math.sin(yaw)
      require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {
        vStartingPos = Vector3:new(x + rx * 2.2, y + 1.6, z + rz * 2.2),
        vStartingYPR = Vector3:new(yaw, 0, 0),
      })
      Log("vc_exit: local passenger exited at t=2.0")
    end
    -- Sample after the pose stream has settled (smoothing lag at 5 m/s is ~0.36 m).
    if f.t >= 0.6 then
      local x, y, z, _, nUp = VehPose(vc.nVeh)
      if x ~= nil then
        local nErr = math.sqrt((x - f.x) ^ 2 + (z - f.z) ^ 2)
        if vc.bExited then
          vc.nMaxErrAfter = math.max(vc.nMaxErrAfter, nErr)
        else
          vc.nMaxErrBefore = math.max(vc.nMaxErrBefore, nErr)
        end
        vc.nMinUp = math.min(vc.nMinUp, nUp or 1)
      end
      local tWorld = api.world.GetWorldAPIs()
      local nSpd = 0
      pcall(function() nSpd = tWorld.vehicles:GetVehicleSpeed(vc.nVeh) or 0 end)
      vc.nMaxSpd = math.max(vc.nMaxSpd, math.abs(nSpd))
    end
    if f.t >= 5.0 then
      local bOk = st.nLocalSeat == nil and vc.nMaxErrBefore < 1.0 and vc.nMaxErrAfter < 1.0 and vc.nMinUp > 0.8
      Record("veh_passenger_exit_tracks", bOk,
        string.format("localSeat=%s maxErrBefore=%.2fm maxErrAfter=%.2fm minUp=%.2f nativeSpd=%.2f",
          tostring(st.nLocalSeat), vc.nMaxErrBefore, vc.nMaxErrAfter, vc.nMinUp, vc.nMaxSpd))
      SetStage("vc_multi")
    end
  end

  -- IMP-04: Unlimited Research Outposts (`bMultipleOutposts` C++ patch) & independent multi-vehicle sync.
  local StepMulti = function()
    local vc = s.vc
    local V = Vehicles()
    local BuildSync = require("PZ2Coop.BuildSync")
    local Stat = function(_sKey)
      local tSt = BuildSync.GetStats and BuildSync.GetStats() or nil
      return (tSt ~= nil and tSt[_sKey]) or 0
    end
    local tM = vc.tMulti
    if tM == nil then
      tM = {
        sPhase = "place",
        nAt = s.nStageTime,
        nBefore = Stat("applied part FAC_Wild_ResearchOutpost"),
        nFailBefore = Stat("apply failed"),
      }
      vc.tMulti = tM
      local x1, z1 = vc.gx + 28, vc.gz + 28
      local x2, z2 = vc.gx + 28, vc.gz + 52
      local y1 = RaycastGroundY(x1, z1, vc.gy)
      local y2 = RaycastGroundY(x2, z2, vc.gy)
      BuildSync.OnPacket({nType = 0x20, tData = {
        k = "p", n = "FAC_Wild_ResearchOutpost", yaw = 0, pitch = 0, roll = 0, h = 0, r = 600,
        x = math.floor(x1 * 100 + 0.5), y = math.floor(y1 * 100 + 0.5), z = math.floor(z1 * 100 + 0.5),
      }})
      BuildSync.OnPacket({nType = 0x20, tData = {
        k = "p", n = "FAC_Wild_ResearchOutpost", yaw = 0, pitch = 0, roll = 0, h = 0, r = 600,
        x = math.floor(x2 * 100 + 0.5), y = math.floor(y2 * 100 + 0.5), z = math.floor(z2 * 100 + 0.5),
      }})
      Log(string.format("vc_multi: queued 2 FAC_Wild_ResearchOutpost placements at (%.1f,%.1f) and (%.1f,%.1f)",
        x1, z1, x2, z2))
      return
    end

    if tM.sPhase == "place" then
      local nPlaced = Stat("applied part FAC_Wild_ResearchOutpost") - tM.nBefore
      local nFailed = Stat("apply failed") - tM.nFailBefore
      local tAll = V.GetVehicles()
      local tOutpostVehs = {}
      local tWorld = api.world.GetWorldAPIs()
      for sVid, tRec in pairs(tAll) do
        if tRec.nVehicle ~= vc.nVeh then
          local bHasSp = false
          pcall(function()
            bHasSp = tWorld.vehicles ~= nil and tWorld.vehicles.GetSpawnPoint ~= nil and
              tWorld.vehicles:GetSpawnPoint(tRec.nVehicle) ~= nil
          end)
          table.insert(tOutpostVehs, {vid = sVid, rec = tRec, hasSp = bHasSp})
        end
      end
      if #tOutpostVehs >= 2 or (s.nStageTime - tM.nAt >= 15.0) then
        local bOk = #tOutpostVehs >= 2 and
          tOutpostVehs[1].vid ~= tOutpostVehs[2].vid and tOutpostVehs[1].hasSp and tOutpostVehs[2].hasSp
        Record("veh_unlimited_outposts", bOk,
          string.format("outpostVehs=%d vid1=%s(sp=%s) vid2=%s(sp=%s)",
            #tOutpostVehs,
            tostring(tOutpostVehs[1] and tOutpostVehs[1].vid), tostring(tOutpostVehs[1] and tOutpostVehs[1].hasSp),
            tostring(tOutpostVehs[2] and tOutpostVehs[2].vid), tostring(tOutpostVehs[2] and tOutpostVehs[2].hasSp)))
        if not bOk then
          Record("veh_multi_no_crosstalk", false, "skipped: fewer than 2 outpost vehicles spawned")
          SetStage("vc_cleanup")
          return
        end
        tM.v1, tM.v2 = tOutpostVehs[1].rec, tOutpostVehs[2].rec
        tM.x1, tM.y1, tM.z1, tM.yaw1 = VehPose(tM.v1.nVehicle)
        tM.x2, tM.y2, tM.z2, tM.yaw2 = VehPose(tM.v2.nVehicle)
        tM.v1.tSeats[1] = {peer = 1, name = "P1"}
        tM.v2.tSeats[1] = {peer = 2, name = "P2"}
        -- Toggle headlights on vid1 ONLY via sender 1; vid2 must stay OFF.
        V.OnPacket({nType = c_nEventPacket, nSender = 1, tData = {k = "vehicle", op = "lights", vid = tM.v1.sVid, on = true}})
        tM.bLightsOk = (tM.v1.bHeadlightsOn == true) and (tM.v2.bHeadlightsOn == false)
        tM.bSlotHelperOk = V.IsSlotInAnyVehicle(1) == true and V.IsSlotInAnyVehicle(2) == true and V.IsSlotInAnyVehicle(99) == false
        tM.sPhase = "drive"
        tM.nAt = s.nStageTime
      end
      return
    end

    if tM.sPhase == "drive" then
      local nT = s.nStageTime - tM.nAt
      local nStep = math.min(4.0, nT * 3.0)
      -- Drive vid1 along +X only and vid2 along +Z only.
      V.OnPacket({nType = c_nPosePacket, nSender = 1, tData = {
        k = "vpose", vid = tM.v1.sVid, x = tM.x1 + nStep, y = tM.y1, z = tM.z1, yaw = tM.yaw1, pitch = 0, roll = 0, spd = 3, steer = 0,
      }})
      V.OnPacket({nType = c_nPosePacket, nSender = 2, tData = {
        k = "vpose", vid = tM.v2.sVid, x = tM.x2, y = tM.y2, z = tM.z2 + nStep, yaw = tM.yaw2, pitch = 0, roll = 0, spd = 3, steer = 0,
      }})
      if nT >= 2.5 then
        local cx1, _, cz1 = VehPose(tM.v1.nVehicle)
        local cx2, _, cz2 = VehPose(tM.v2.nVehicle)
        tM.v1dx, tM.v1dz = (cx1 or tM.x1) - tM.x1, (cz1 or tM.z1) - tM.z1
        tM.v2dx, tM.v2dz = (cx2 or tM.x2) - tM.x2, (cz2 or tM.z2) - tM.z2
        -- Recall vid1 to outpost ONLY; vid2 must remain at +4m Z.
        V.OnPacket({nType = c_nEventPacket, nSender = 1, tData = {
          k = "vehicle", op = "recall", vid = tM.v1.sVid, outpost = true,
          x = math.floor(tM.x1 * 100), y = math.floor(tM.y1 * 100), z = math.floor(tM.z1 * 100), yaw = 0,
        }})
        tM.sPhase = "recall"
        tM.nAt = s.nStageTime
      end
      return
    end

    if s.nStageTime - tM.nAt >= 0.6 then
      local rx1, _, rz1 = VehPose(tM.v1.nVehicle)
      local rx2, _, rz2 = VehPose(tM.v2.nVehicle)
      local nV1Back = math.sqrt(((rx1 or 999) - tM.x1) ^ 2 + ((rz1 or 999) - tM.z1) ^ 2)
      local nV2Stay = math.sqrt(((rx2 or 0) - tM.x2) ^ 2 + ((rz2 or 0) - (tM.z2 + 4.0)) ^ 2)
      local bPoseOk = math.abs(tM.v1dx - 4.0) < 0.6 and math.abs(tM.v1dz) < 0.6 and
        math.abs(tM.v2dz - 4.0) < 0.6 and math.abs(tM.v2dx) < 0.6
      local bRecallOk = nV1Back < 1.5 and nV2Stay < 0.8
      local bOk = tM.bLightsOk and tM.bSlotHelperOk and bPoseOk and bRecallOk
      Record("veh_multi_no_crosstalk", bOk,
        string.format("lights=%s slots=%s v1=(%.2f,%.2f) v2=(%.2f,%.2f) v1Back=%.2fm v2StayErr=%.2fm",
          tostring(tM.bLightsOk), tostring(tM.bSlotHelperOk), tM.v1dx, tM.v1dz, tM.v2dx, tM.v2dz, nV1Back, nV2Stay))
      tM.v1.tSeats[1] = nil
      tM.v2.tSeats[1] = nil
      tM.v1.tRemotePose, tM.v1.tSmoothPose = nil, nil
      tM.v2.tRemotePose, tM.v2.tSmoothPose = nil, nil
      SetStage("vc_cleanup")
    end
  end

  local StepCleanup = function()
    local vc = s.vc
    if not vc.bCleaned then
      vc.bCleaned = true
      SetFriendSeat(nil)
      pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "Select")
      return
    end
    if s.nStageTime >= 0.5 then
      pcall(api.entity.DestroyEntity, vc.nVeh)
      SetStage("cleanup")
    end
  end

  return {
    vc_setup = StepSetup,
    vc_driver = StepDriver,
    vc_seated = StepSeated,
    vc_many = StepMany,
    vc_lights = StepLights,
    vc_exit = StepExit,
    vc_multi = StepMulti,
    vc_cleanup = StepCleanup,
  }
end
