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
      if st.tSeats[i] ~= nil and st.tSeats[i].peer == "friend" then
        st.tSeats[i] = nil
      end
    end
    if _nSeat ~= nil then
      st.tSeats[_nSeat] = {peer = "friend", name = "Mirror"}
    end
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
      tData = {k = "vpose", x = _x, y = _y, z = _z, yaw = _yaw, pitch = 0, roll = 0, spd = _spd or 0, steer = _steer or 0},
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
    Vehicles().OnPacket({nType = c_nEventPacket, tData = {k = "vehicle", op = "lights", on = not bBefore}})
    local bAfterPassengerPkt = st.bHeadlightsOn == true
    -- Friend moves to the driver seat: their toggle must apply.
    SetFriendSeat(1)
    Vehicles().OnPacket({nType = c_nEventPacket, tData = {k = "vehicle", op = "lights", on = not bBefore}})
    local bAfterDriverPkt = st.bHeadlightsOn == true
    -- Restore original state through the driver path.
    Vehicles().OnPacket({nType = c_nEventPacket, tData = {k = "vehicle", op = "lights", on = bBefore}})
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
    vc_lights = StepLights,
    vc_exit = StepExit,
    vc_cleanup = StepCleanup,
  }
end
