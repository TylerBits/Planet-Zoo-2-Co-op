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
local tonumber = global.tonumber
local pairs = global.pairs
local ipairs = global.ipairs
local next = global.next
local table = global.table
local require = global.require
local rawget = global.rawget
local coroutine = global.coroutine
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Log, Record = ctx.s, ctx.Log, ctx.Record
  local RaycastGroundY = H.RaycastGroundY
  -- --case <name>: vc_setup, then only that group of stages, then vc_cleanup (+ vc_speed only in case speed).
  local c_tCaseStart = {seats = "vc_driver", exit = "vc_camera", outpost = "vc_multi", speed = "vc_drift_cam", rail = "vc_rail"}
  local c_tStageCase = {vc_driver = "seats", vc_seated = "seats", vc_many = "seats", vc_lights = "seats",
    vc_camera = "exit", vc_exit = "exit", vc_multi = "outpost", vc_solo_dup = "outpost", vc_park = "outpost",
    vc_place = "outpost", vc_outpost_raw = "outpost", vc_drift_cam = "speed", vc_speed = "speed", vc_rail = "rail"}
  local SetStage = function(_sStage)
    local sCase = c_tStageCase[_sStage]
    local vc = s.vc
    if s.sCase ~= nil and sCase ~= nil and sCase ~= s.sCase and vc ~= nil then
      if not vc.bCaseStarted then
        vc.bCaseStarted = true
        if c_tCaseStart[s.sCase] == nil then
          Record("case_filter", false, "vehicle_coop has no case named " .. s.sCase)
        end
        _sStage = c_tCaseStart[s.sCase] or "vc_cleanup"
        if _sStage == "vc_multi" and vc.nVeh ~= nil then
          -- The full run reaches vc_multi on foot (vc_exit); start the outpost case the same way.
          pcall(function()
            local v = api.world.GetWorldAPIs().transform:CalculateWorldTransform(vc.nVeh):GetPos()
            local x, y, z = v:GetX(), v:GetY(), v:GetZ()
            require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {
              vStartingPos = require("Vector3"):new(x + 2.5, y + 1.6, z), vStartingYPR = require("Vector3"):new(0, 0, 0)})
          end)
        end
      else
        _sStage = vc.bCleaned and "cleanup" or "vc_cleanup"
      end
    end
    return ctx.SetStage(_sStage)
  end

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

  -- A remote player's seat event as the network delivers it (loopback ignores echoed seat packets by design).
  local SendSeatNonLoopback = function(_nSlot, _nSeat, _sVid, _tExtra)
    local tData = {k = "vehicle", op = "seat", seat = _nSeat, vid = _sVid}
    for k, v in pairs(_tExtra or {}) do
      tData[k] = v
    end
    local fnOrig = Bridge.IsLoopback
    Bridge.IsLoopback = function() return false end
    pcall(Vehicles().OnPacket, {nType = c_nEventPacket, nSender = _nSlot, tData = tData})
    Bridge.IsLoopback = fnOrig
  end

  -- VEH-10: every vehicle entity in the park (FirstPersonInteraction list + registry), grouped by its owning
  -- VehicleSpawnPoint. Exactly one per spawn point is right; two at one spawn point is the outpost duplication.
  local OutpostCensus = function()
    local tWorld = api.world.GetWorldAPIs()
    local tVehs = {}
    local fpi = tWorld.FirstPersonInteraction
    if fpi ~= nil and type(fpi.tEntities) == "table" then
      for nEnt, tInfo in pairs(fpi.tEntities) do
        if type(tInfo) == "table" and tInfo.sType == "Vehicle" then
          tVehs[tInfo.nParentEntityID or nEnt] = true
        end
      end
    end
    for _, t in pairs(Vehicles().GetVehicles()) do
      if t.nVehicle ~= nil then
        tVehs[t.nVehicle] = true
      end
    end
    local tBySp, nSpawns, nVehs, nWorst, tDup = {}, 0, 0, 0, {}
    for nVeh in pairs(tVehs) do
      local nSp = nil
      pcall(function()
        if tWorld.transform:HasTransform(nVeh) == true then
          nSp = tWorld.vehicles:GetSpawnPoint(nVeh)
          if nSp ~= nil and tWorld.transform:HasTransform(nSp) ~= true then
            nSp = nil
          end
        end
      end)
      if nSp ~= nil then
        nVehs = nVehs + 1
        if tBySp[nSp] == nil then
          nSpawns = nSpawns + 1
          tBySp[nSp] = {}
        end
        table.insert(tBySp[nSp], nVeh)
        nWorst = math.max(nWorst, #tBySp[nSp])
      end
    end
    for nSp, t in pairs(tBySp) do
      if #t > 1 then
        local x, y, z = -1, -1, -1
        pcall(function()
          local v = tWorld.transform:CalculateWorldTransform(nSp):GetPos()
          x, y, z = v:GetX(), v:GetY(), v:GetZ()
        end)
        tDup[#tDup + 1] = string.format("sp%s(%.0f,%.0f,%.0f)=%d", tostring(nSp), x, y, z, #t)
      end
    end
    return nSpawns, nVehs, nWorst, table.concat(tDup, " ")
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
      -- #4: outside Career the research vehicle's compass (outpost radar) stays off; Career keeps it.
      local cm = api.world.GetWorldAPIs().CompassManager
      local V = Vehicles()
      local bSandbox = V.HidesCompass ~= nil and V.HidesCompass() == true
      local bCareer = V.HidesCompass ~= nil and V.HidesCompass("ScenarioCareer") == false
      Record("veh_compass_hidden_sandbox", st.nLocalSeat == 2 and cm ~= nil and cm.context == nil and bSandbox and bCareer,
        string.format("seat=%s compassOn=%s hideHere=%s careerKeeps=%s", tostring(st.nLocalSeat),
          tostring(cm ~= nil and cm.context ~= nil), tostring(bSandbox), tostring(bCareer)))
      -- VEH-15: read from the game's own prompt manager, after it polled the condition: a passenger gets no driving keys.
      local mode = st.tDriveModeSelf
      local mgr = mode ~= nil and mode.buttonPromptsManager or nil
      local tC = mgr ~= nil and mgr.tConditions ~= nil and mgr.tConditions.PZ2CoopDriver or nil
      local nDriving, nOpen = 0, 0
      for _, e in ipairs(require("Database.GameDatabase").GetButtonPromptData("Empty").DriveVehicle.tMouse) do
        if e.tConditions ~= nil and e.tConditions.PZ2CoopDriver == true then
          nDriving = nDriving + 1
        elseif e.sLogicalControl == "Car_Forward_Button" or e.sLogicalControl == "Car_Handbrake" then
          nOpen = nOpen + 1
        end
      end
      Record("veh_passenger_prompts", st.nLocalSeat == 2 and tC ~= nil and tC.value == false and nDriving >= 3 and nOpen == 0,
        string.format("localSeat=%s condition=%s driverOnlyPrompts=%d unmarked=%d", tostring(st.nLocalSeat),
          tostring(tC ~= nil and tostring(tC.value) or "missing"), nDriving, nOpen))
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
    SetStage("vc_camera")
  end

  -- C5: friend drives fast through a turn while we ride in the Front Passenger 1P cabin view. The camera must sit at
  -- the same vehicle-local eye point it holds when parked (it follows the smoothed pose in the same tick, no lag).
  local c_nCamSpeed = 12.0 -- m/s, near the buggy's 13.4 m/s top speed
  local c_nCamTurnR = 15.0 -- metres turn radius
  local CamLocal = function(_nVeh)
    local x, y, z, yaw = VehPose(_nVeh)
    local bOk, vCam = pcall(function() return api.world.GetWorldAPIs().CameraModeManager:GetCurrentBaseTransQ():GetPos() end)
    if x == nil or not bOk or vCam == nil then
      return nil
    end
    local dx, dy, dz = vCam:GetX() - x, vCam:GetY() - y, vCam:GetZ() - z
    local fx, fz = math.sin(yaw), math.cos(yaw)
    return dx * fx + dz * fz, dx * fz - dz * fx, dy
  end
  local StepCamera = function()
    local vc = s.vc
    local st = Vehicles().GetState()
    local nDt = 1 / 30
    pcall(function() nDt = api.time.GetDeltaTimeUnscaled() end)
    if vc.tCam == nil then
      local x, y, z, yaw = VehPose(vc.nVeh)
      vc.tCam = {x = x, y = y, z = z, yaw = yaw, t = 0, n = 0, nMax = 0}
      require("Editors.Shared.BaseUIMode").SetNewMode("DriveVehicle", {nVehicle = vc.nVeh, nSeat = 2, bThirdPersonCamera = false})
      Log("vc_camera: front passenger 1P, friend drives")
      return
    end
    local c = vc.tCam
    c.t = c.t + nDt
    if c.t < 1.5 then -- parked: mode switch settles, then measure the resting eye offset
      FeedPose(c.x, c.y, c.z, c.yaw, 0, 0)
      if c.t >= 1.2 then
        local f, r, u = CamLocal(vc.nVeh)
        if f ~= nil then
          c.f0, c.r0, c.u0 = f, r, u
        end
      end
      return
    end
    c.yaw = c.yaw + (c_nCamSpeed / c_nCamTurnR) * nDt
    c.x = c.x + math.sin(c.yaw) * c_nCamSpeed * nDt
    c.z = c.z + math.cos(c.yaw) * c_nCamSpeed * nDt
    c.y = RaycastGroundY(c.x, c.z, c.y) + 0.25
    FeedPose(c.x, c.y, c.z, c.yaw, c_nCamSpeed, 0.5)
    if c.t >= 2.0 and c.f0 ~= nil then
      local f, r, u = CamLocal(vc.nVeh)
      if f ~= nil then
        c.n = c.n + 1
        c.nMax = math.max(c.nMax, math.sqrt((f - c.f0) ^ 2 + (r - c.r0) ^ 2 + (u - c.u0) ^ 2))
      end
    end
    if c.t >= 4.5 then
      local sMode = nil
      pcall(function() sMode = api.world.GetWorldAPIs().CameraModeManager:GetCurrentModeName() end)
      Record("veh_camera_follows_fast_turn", st.nLocalSeat == 2 and sMode == "Vehicle" and c.n >= 10 and c.nMax < 0.08,
        string.format("seat=%s cam=%s samples=%d maxEyeDrift=%.3fm (want < 0.08) rest=(%.2f,%.2f,%.2f) at %.0f m/s r=%.0f m",
          tostring(st.nLocalSeat), tostring(sMode), c.n, c.nMax, c.f0 or -1, c.r0 or -1, c.u0 or -1, c_nCamSpeed, c_nCamTurnR))
      SetStage("vc_exit")
    end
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
      -- On foot again, Explore's own compass (vanilla WalkingCameraUIMode) must be back on.
      local cm = api.world.GetWorldAPIs().CompassManager
      local sMode = nil
      pcall(function()
        local BaseUIMode = require("Editors.Shared.BaseUIMode")
        sMode = api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity())
      end)
      Record("veh_compass_restored_on_exit", st.nLocalSeat == nil and st.bCompassHidden ~= true and cm ~= nil and
        sMode == "WalkingCamera" and cm.context ~= nil, string.format("seat=%s hiddenFlag=%s mode=%s compassOn=%s",
        tostring(st.nLocalSeat), tostring(st.bCompassHidden), tostring(sMode), tostring(cm ~= nil and cm.context ~= nil)))
      SetStage("vc_multi")
    end
  end

  -- Clear, flat ground around the test buggy for Research Outposts (the test zoo is busy and changes), tried in order by
  -- vc_multi then vc_place: no solid within a 6 m radius column, corners within 1 m height, nearest first.
  local c_tClearFlags = {"Flag_Building", "Flag_Scenery", "Flag_NonStaticScenery", "Flag_Prop", "Flag_HabitatBoundary",
    "Flag_Tree_trunk", "Flag_Facility", "Flag_Ride", "Flag_Exhibit", "Flag_StaticEnrichment", "Flag_Enrichment",
    "Flag_Animal", "Flag_Path"}
  local FindClearSpots = function(_vc)
    local Vector3 = require("Vector3")
    local ph = api.physics
    local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
    local nSolid = 0
    for _, k in ipairs(c_tClearFlags) do nSolid = nSolid | (ph[k] or 0) end
    local tSpots = {}
    for ix = -10, 10 do
      for iz = -10, 10 do
        local x, z = _vc.gx + ix * 20, _vc.gz + iz * 20
        local d2 = (ix * ix + iz * iz)
        if d2 >= 1 then
          local y = RaycastGroundY(x, z, nil)
          local bFlat = y ~= nil and math.abs(y - _vc.gy) < 5.0 -- not down in a valley or the fjord
          for _, c in ipairs({{-6, -6}, {6, -6}, {-6, 6}, {6, 6}}) do
            local yc = bFlat and RaycastGroundY(x + c[1], z + c[2], y) or nil
            bFlat = bFlat and yc ~= nil and math.abs(yc - y) < 1.0
          end
          if bFlat then
            local bS, tH = pcall(ph.SphereSweep, nPhys, Vector3:new(x, y + 12, z), Vector3:new(x, y + 1.0, z), 6.0, nSolid, 4)
            if bS and (type(tH) ~= "table" or tH[1] == nil) then
              tSpots[#tSpots + 1] = {x = x, y = y, z = z, d2 = d2}
            end
          end
        end
      end
    end
    table.sort(tSpots, function(a, b) return a.d2 < b.d2 end)
    Log(string.format("outpost spots: %d clear of %d checked", #tSpots, 21 * 21 - 1))
    return tSpots
  end
  -- Queues the next clear spot's outpost as the other player's placement (0x20 "p"); false once all are used.
  local PlaceOutpost = function(_vc, _nYawMilli)
    _vc.tClearSpots = _vc.tClearSpots or FindClearSpots(_vc)
    _vc.nNextSpot = (_vc.nNextSpot or 0) + 1
    local t = _vc.tClearSpots[_vc.nNextSpot]
    if t == nil then
      return false
    end
    local x, y, z = t.x, t.y, t.z
    require("PZ2Coop.BuildSync").OnPacket({nType = 0x20, tData = {
      k = "p", n = "FAC_Wild_ResearchOutpost", yaw = _nYawMilli, pitch = 0, roll = 0, h = 0, r = 600,
      x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5), z = math.floor(z * 100 + 0.5),
    }})
    _vc.tOutpostPlace = _vc.tOutpostPlace or {}
    if _nYawMilli == 0 then
      table.insert(_vc.tOutpostPlace, {x, y, z})
    end
    Log(string.format("outpost spot %d queued at (%.1f,%.1f) yaw=%d", _vc.nNextSpot, x, z, _nYawMilli))
    return true, x, y, z
  end

  -- IMP-04: Unlimited Research Outposts (`bMultipleOutposts` C++ patch) & independent multi-vehicle sync.
  local StepMulti = function()
    local vc = s.vc
    local V = Vehicles()
    local tM = vc.tMulti
    if tM == nil then
      tM = {sPhase = "place", nAt = s.nStageTime, tKnown = {}}
      for sVid in pairs(V.GetVehicles()) do
        tM.tKnown[sVid] = true
      end
      vc.tMulti = tM
    end
    if tM.sPhase == "place" then
      local tAll = V.GetVehicles()
      local tOutpostVehs = {}
      local tWorld = api.world.GetWorldAPIs()
      -- One outpost per free spot until two vehicles stand (a busy test zoo refuses obstructed spots).
      local nNew = 0
      -- Live for 2 s: a refused placement's preview buggy can hold a transform for over a second, then dies.
      tM.tLiveSince = tM.tLiveSince or {}
      for sVid, tRec in pairs(tAll) do
        if not tM.tKnown[sVid] and tRec.nVehicle ~= nil and tWorld.transform:HasTransform(tRec.nVehicle) == true then
          tM.tLiveSince[sVid] = tM.tLiveSince[sVid] or s.nStageTime
          nNew = nNew + 1
        else
          tM.tLiveSince[sVid] = nil
        end
      end
      if nNew < 2 and s.nStageTime - (tM.nSpotAt or -99) >= 1.0 and PlaceOutpost(vc, 0) then
        tM.nSpotAt = s.nStageTime
        return
      end
      for sVid, tRec in pairs(tAll) do
        if tM.tLiveSince[sVid] ~= nil and s.nStageTime - tM.tLiveSince[sVid] >= 2.0 then
          local bHasSp = false
          pcall(function()
            bHasSp = tWorld.vehicles ~= nil and tWorld.vehicles.GetSpawnPoint ~= nil and
              tWorld.vehicles:GetSpawnPoint(tRec.nVehicle) ~= nil
          end)
          table.insert(tOutpostVehs, {vid = sVid, rec = tRec, hasSp = bHasSp})
        end
      end
      if #tOutpostVehs >= 2 or (s.nStageTime - tM.nAt >= 60.0) then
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
      SetStage("vc_solo_dup")
    end
  end

  -- Phase 2C (VEH-05 + VEH-06): with >=2 outposts alive and local player on foot (legacy s.tFriendDriver == nil),
  -- peer 1 drives outpost 1 solo using a 3.0 m offset vid (> old 25 cm limit):
  --   1) offset vid resolves to v1 cleanly without crosstalk onto v2;
  --   2) strictly 1 driver visual is visible (SeatDriver rig ready, Presence tFriendBody hidden);
  --   3) on exit (seat=0), driver rig is removed and tFriendBody restores visibly on foot.
  local StepSoloDup = function()
    local vc = s.vc
    local V = Vehicles()
    local P = Presence()
    local tM = vc.tMulti
    if tM == nil or tM.v1 == nil or tM.v2 == nil then
      Record("veh_solo_driver_no_dup", false, "skipped: multi-outpost vehicles unavailable")
      SetStage("vc_park")
      return
    end
    local sd = vc.tSoloDup
    if sd == nil then
      sd = {sPhase = "drive", nAt = s.nStageTime}
      local tLook = P.GetFriendAvatarData(0)
      if tLook ~= nil then
        P.OnPacket({nType = 0x12, nSender = 1, tData = tLook})
      end
      sd.x1, sd.y1, sd.z1, sd.yaw1 = VehPose(tM.v1.nVehicle)
      sd.x2, sd.y2, sd.z2 = VehPose(tM.v2.nVehicle)
      sd.sOffsetVid = string.format("%d,%d,%d",
        math.floor((tM.v1.sx or sd.x1) * 100 + 300.5),
        math.floor((tM.v1.sy or sd.y1) * 100 + 0.5),
        math.floor((tM.v1.sz or sd.z1) * 100 + 0.5))
      SendSeatNonLoopback(1, 1, sd.sOffsetVid)
      vc.tSoloDup = sd
      Log("vc_solo_dup: sent offset seat=1 vid=" .. tostring(sd.sOffsetVid) .. " (actual=" .. tostring(tM.v1.sVid) .. ")")
    end
    if sd.sPhase == "drive" then
      local nT = s.nStageTime - sd.nAt
      local nStep = math.min(2.5, nT * 2.5)
      P.OnPacket({nType = 0x10, nSender = 1, tData = {
        cx = sd.x1 + nStep, cy = sd.y1 + 1.55, cz = sd.z1,
        px = sd.x1 + nStep, py = sd.y1, pz = sd.z1, yaw = sd.yaw1, pitch = 0, m = 1,
      }})
      V.OnPacket({nType = c_nPosePacket, nSender = 1, tData = {
        k = "vpose", vid = sd.sOffsetVid, x = sd.x1 + nStep, y = sd.y1, z = sd.z1,
        yaw = sd.yaw1, pitch = 0, roll = 0, spd = 3, steer = 0.25,
      }})
      local tFD = V.GetFriendDriverForVehicle(tM.v1.nVehicle)
      local bRigReady = tFD ~= nil and tFD.nAvatar ~= nil and tFD.co == nil
      local tFB = P.GetFriendBody(1)
      local bBodyBuilt = tFB ~= nil and tFB.nAvatar ~= nil
      local cx1 = VehPose(tM.v1.nVehicle)
      local nMoved1 = cx1 ~= nil and math.abs(cx1 - sd.x1) or 0
      if (bRigReady and bBodyBuilt and nMoved1 >= 1.5 and nT >= 1.5) or nT >= 12.0 then
        local cx2, _, cz2 = VehPose(tM.v2.nVehicle)
        local nMoved2 = (cx2 ~= nil and cz2 ~= nil) and math.sqrt((cx2 - sd.x2) ^ 2 + (cz2 - sd.z2) ^ 2) or 99
        sd.bRigReady = bRigReady
        sd.bBodyHidden = tFB ~= nil and tFB.bHidden == true
        sd.nVisCount = V.CountVisibleDriverVisuals(tM.v1.nVehicle, 1)
        sd.nMoved1 = nMoved1
        sd.nMoved2 = nMoved2
        SendSeatNonLoopback(1, 0, sd.sOffsetVid)
        sd.sPhase = "exit"
        sd.nAt = s.nStageTime
      end
      return
    end
    local nExitT = s.nStageTime - sd.nAt
    P.OnPacket({nType = 0x10, nSender = 1, tData = {
      cx = sd.x1 + 3.0, cy = sd.y1 + 1.55, cz = sd.z1 + 3.0,
      px = sd.x1 + 3.0, py = sd.y1, pz = sd.z1 + 3.0, yaw = 0, pitch = 0, m = 1,
    }})
    local tFDAfter = V.GetFriendDriverForVehicle(tM.v1.nVehicle)
    local tFBAfter = P.GetFriendBody(1)
    local bRestored = tFDAfter == nil and tFBAfter ~= nil and tFBAfter.nAvatar ~= nil and
      tFBAfter.nVehicleParent == nil and tFBAfter.bHidden ~= true
    if (bRestored and nExitT >= 0.8) or nExitT >= 10.0 then
      local bOk = sd.bRigReady == true and sd.bBodyHidden == true and sd.nVisCount == 1 and
        (sd.nMoved1 or 0) >= 1.2 and (sd.nMoved2 or 99) < 0.3 and bRestored
      Record("veh_solo_driver_no_dup", bOk,
        string.format("rig=%s bodyHidden=%s visCount=%s offsetMoved=%.2fm v2Moved=%.2fm restoredOnExit=%s",
          tostring(sd.bRigReady), tostring(sd.bBodyHidden), tostring(sd.nVisCount),
          sd.nMoved1 or -1, sd.nMoved2 or -1, tostring(bRestored)))
      V.OnPeerDisconnected(1)
      SetStage("vc_park")
    end
  end

  -- VEH-09: the friend drives outpost vehicle 1 about 8 m away and exits (seat = 0 carrying the final parked pose, as
  -- DriveVehicleUIMode.TransitionOut sends it). With no more poses arriving, the vehicle must stay parked there on
  -- our screen for 6 s, never snapping back to its outpost's VehicleSpawnPoint (2-PC: it did on the guest).
  local c_nParkDist = 8.0
  local StepPark = function()
    local vc = s.vc
    local V = Vehicles()
    local tM = vc.tMulti
    if tM == nil or tM.v1 == nil or tM.v1.nVehicle == nil then
      Record("veh_remote_exit_parks", false, "skipped: no outpost vehicle")
      SetStage("vc_place")
      return
    end
    local tRec = tM.v1
    local pk = vc.tPark
    if pk == nil then
      pk = {sPhase = "drive", nAt = s.nStageTime, nMaxErr = 0, nMaxSpDist = 0}
      pk.x0, pk.y0, pk.z0, pk.yaw0 = VehPose(tRec.nVehicle)
      pk.sx, pk.sz = tRec.sx or pk.x0, tRec.sz or pk.z0
      vc.tPark = pk
      SendSeatNonLoopback(1, 1, tRec.sVid)
      Log(string.format("vc_park: friend drives %s from (%.1f,%.1f)", tostring(tRec.sVid), pk.x0, pk.z0))
      return
    end
    local nT = s.nStageTime - pk.nAt
    if pk.sPhase == "drive" then
      local nStep = math.min(c_nParkDist, nT * 4.0)
      local x = pk.x0 + math.sin(pk.yaw0) * nStep
      local z = pk.z0 + math.cos(pk.yaw0) * nStep
      local y = RaycastGroundY(x, z, pk.y0) or pk.y0
      V.OnPacket({nType = c_nPosePacket, nSender = 1, tData = {k = "vpose", vid = tRec.sVid, x = x, y = y, z = z,
        yaw = pk.yaw0, pitch = 0, roll = 0, spd = (nStep < c_nParkDist) and 4.0 or 0, steer = 0}})
      pk.px, pk.py, pk.pz = x, y, z
      if nT >= c_nParkDist / 4.0 + 0.3 then
        -- The driver's exit: the seat release carries the final parked transform (cm / milli-rad).
        SendSeatNonLoopback(1, 0, tRec.sVid, {px = math.floor(x * 100 + 0.5), py = math.floor(y * 100 + 0.5),
          pz = math.floor(z * 100 + 0.5), pyaw = math.floor(pk.yaw0 * 1000 + 0.5), ppitch = 0, proll = 0})
        pk.bSeatFreed = tRec.tSeats[1] == nil
        pk.sPhase, pk.nAt = "hold", s.nStageTime
      end
      return
    end
    local x, _, z = VehPose(tRec.nVehicle)
    if x ~= nil and nT >= 0.3 then
      local nErr = math.sqrt((x - pk.px) ^ 2 + (z - pk.pz) ^ 2)
      if nErr > pk.nMaxErr then
        pk.nMaxErr = nErr
        pk.nMaxErrAt = nT
        pk.nSpDistAtMax = math.sqrt((x - pk.sx) ^ 2 + (z - pk.sz) ^ 2)
      end
      pk.nEndErr = nErr
    end
    if nT >= 6.0 then
      local bOk = pk.bSeatFreed == true and pk.nMaxErr < 0.5 and (pk.nEndErr or 99) < 0.5
      Record("veh_remote_exit_parks", bOk, string.format(
        "seatFreed=%s parkedAt=(%.1f,%.1f) %.1fm from spawn: maxErr=%.2fm at t=%.1fs (spawnDist there %.1fm) endErr=%.2fm " ..
        "over 6 s (want < 0.5)", tostring(pk.bSeatFreed), pk.px or -1, pk.pz or -1,
        math.sqrt(((pk.px or 0) - pk.sx) ^ 2 + ((pk.pz or 0) - pk.sz) ^ 2), pk.nMaxErr, pk.nMaxErrAt or -1,
        pk.nSpDistAtMax or -1, pk.nEndErr or -1))
      V.OnPeerDisconnected(1)
      SetStage("vc_place")
    end
  end

  -- C5: a rotated Research Outpost placed by the other player (0x20 "p", yaw 0.7 rad) must give its vehicle a vid at the
  -- rotated VehicleSpawnPoint, and the driver's poses must reach it under the host's vid (2 cm float drift). The outpost
  -- replaces its first vehicle entity right after placement, so the record is looked up by vid every tick.
  local StepPlace = function()
    local vc = s.vc
    local V = Vehicles()
    local tWorld = api.world.GetWorldAPIs()
    -- Next free spot every 1 s until a vehicle appears (the editor refuses obstructed spots).
    local p = vc.tPlace
    if p == nil then
      p = {tKnown = {}, nAt = s.nStageTime, nSpotAt = -99, tTried = {}}
      for sVid in pairs(V.GetVehicles()) do
        p.tKnown[sVid] = true
      end
      vc.tPlace = p
    end
    if p.nDriveAt == nil and p.sCand == nil and s.nStageTime - p.nSpotAt >= 1.0 then
      local bQueued, x, y, z = PlaceOutpost(vc, 700)
      if bQueued then
        p.nSpotAt = s.nStageTime
        p.tTried[#p.tTried + 1] = {x, y, z}
        return
      end
    end
    local tRec = p.sVid ~= nil and V.GetVehicles()[p.sVid] or nil
    if p.nDriveAt == nil then
      -- A new vehicle that stays alive for 1 s (the placement preview's buggy shows up briefly, then dies).
      for sVid, t in pairs(V.GetVehicles()) do
        if not p.tKnown[sVid] and t.nVehicle ~= nil and tWorld.transform:HasTransform(t.nVehicle) == true then
          tRec = t
        end
      end
      if tRec == nil or tRec.sVid ~= p.sCand then
        p.sCand = tRec and tRec.sVid or nil
        p.nLiveAt = s.nStageTime
      end
      if tRec == nil or s.nStageTime - p.nLiveAt < 1.0 then
        if s.nStageTime - p.nAt >= 30.0 then
          Record("veh_place_rotated_outpost", false, string.format("no live outpost vehicle for 1 s within 30 s (%d spots tried)",
            #p.tTried))
          SetStage("vc_cleanup")
        end
        return
      end
      p.sVid = tRec.sVid
      -- Expected spawn point: the yaw-0 outposts' measured outpost -> spawn offset, turned by the 0.7 rad placement yaw.
      local tM = vc.tMulti
      local tRef, tPl = tM ~= nil and tM.v1 or nil, nil
      for _, t in ipairs(vc.tOutpostPlace or {}) do
        if tRef ~= nil and tRef.sx ~= nil and (tPl == nil or
          (tRef.sx - t[1]) ^ 2 + (tRef.sz - t[3]) ^ 2 < (tRef.sx - tPl[1]) ^ 2 + (tRef.sz - tPl[3]) ^ 2) then
          tPl = t
        end
      end
      p.nSpErr = -1
      if tPl ~= nil and tRec.sx ~= nil then
        local dx, dy, dz = tRef.sx - tPl[1], tRef.sy - tPl[2], tRef.sz - tPl[3]
        local c, sn = math.cos(0.7), math.sin(0.7)
        for _, t in ipairs(p.tTried) do -- the tried spot this vehicle belongs to
          local ex, ey, ez = t[1] + dx * c + dz * sn, t[2] + dy, t[3] - dx * sn + dz * c
          local nErr = math.sqrt((ex - tRec.sx) ^ 2 + (ez - tRec.sz) ^ 2)
          if p.nSpErr < 0 or nErr < p.nSpErr then
            p.nSpErr = nErr
            p.sWant = string.format("(%.2f,%.2f,%.2f)", ex, ey, ez)
          end
        end
        -- The host computes its key from its own float transform: 2 cm off on each axis.
        p.sHostVid = string.format("%d,%d,%d", math.floor(tRec.sx * 100 + 2.5), math.floor(tRec.sy * 100 - 1.5),
          math.floor(tRec.sz * 100 + 2.5))
      end
      p.x0, p.y0, p.z0, p.yaw0 = VehPose(tRec.nVehicle)
      tRec.tSeats[1] = {peer = 1, name = "P1"}
      p.nDriveAt = s.nStageTime
      return
    end
    local nT = s.nStageTime - p.nDriveAt
    if p.sHostVid ~= nil and p.x0 ~= nil then
      V.OnPacket({nType = c_nPosePacket, nSender = 1, tData = {
        k = "vpose", vid = p.sHostVid, x = p.x0 + math.min(3.0, nT * 3.0), y = p.y0, z = p.z0, yaw = p.yaw0,
        pitch = 0, roll = 0, spd = 3, steer = 0,
      }})
    end
    if nT >= 2.0 then
      local x = tRec ~= nil and VehPose(tRec.nVehicle) or nil
      local nMoved = (x ~= nil and p.x0 ~= nil) and (x - p.x0) or -1
      Record("veh_place_rotated_outpost", p.nSpErr >= 0 and p.nSpErr < 0.15 and math.abs(nMoved - 3.0) < 0.6,
        string.format("vid=%s want spawn %s err=%.3fm (want < 0.15) hostVid=%s movedByHostVidPoses=%.2fm (want 3)",
          tostring(p.sVid), tostring(p.sWant), p.nSpErr, tostring(p.sHostVid), nMoved))
      if tRec ~= nil then
        tRec.tSeats[1] = nil
        tRec.tRemotePose, tRec.tSmoothPose = nil, nil
      end
      SetStage("vc_outpost_raw")
    end
  end

  -- P1-A: a friend's outpost on the undo-free remote route (buildsync.lua Yielding_Commit asks the engine undo table,
  -- not BuildSync's proxy) must commit on the first try, with bMultipleOutposts its only fail reason; in 2-PC play it was
  -- previewed, cancelled and retried 3 times (flicker), then a repair/resync. The preview is held 1.5 s so the 1 s
  -- vehicle scan runs during it: no vid may be registered while only the preview's buggy exists.
  local StepOutpostRaw = function()
    local vc = s.vc
    local V = Vehicles()
    local r = vc.tRaw
    if r == nil then
      r = {tKnown = {}, tPreviewVids = {}, nAt = s.nStageTime}
      for sVid in pairs(V.GetVehicles()) do
        r.tKnown[sVid] = true
      end
      vc.tRaw = r
      vc.tClearSpots = vc.tClearSpots or {}
      vc.nNextSpot = (vc.nNextSpot or 0) + 1
      local t = vc.tClearSpots[vc.nNextSpot]
      if t == nil then
        Record("veh_outpost_raw_commit", false, "no clear spot left")
        SetStage("vc_cleanup")
        return
      end
      local BuildSync = require("PZ2Coop.BuildSync")
      BuildSync.QueueRemote(function()
        local Vector3 = require("Vector3")
        local TransformQ = require("TransformQ")
        local h = api.world.GetWorldAPIs().editors:CreateUndoOperationsHierarchy()
        local mo = require("Editors.Scenery.SceneryEditHelper").Yielding_CreateNewPart_Scenery(h, "FAC_Wild_ResearchOutpost")
        mo:SetTransform(TransformQ.Identity:WithPos(Vector3:new(t.x, t.y, t.z)), {})
        -- The adjust step runs once the preview stands: hold it ~1.5 s so a vehicle scan sees the preview's buggy.
        r.bCan = BuildSync.Yielding_Commit(h, function()
          r.sPhase = "preview"
          for _ = 1, 90 do coroutine.yield() end
        end)
        r.sPhase = "done"
        r.nDoneAt = s.nStageTime
      end, false, false)
      Log(string.format("vc_outpost_raw: queued at (%.1f,%.1f)", t.x, t.z))
      return
    end
    if r.sPhase == "preview" then
      for sVid in pairs(V.GetVehicles()) do
        if not r.tKnown[sVid] then
          r.tPreviewVids[sVid] = true
        end
      end
    end
    if r.sPhase == "done" and s.nStageTime - r.nDoneAt >= 3.0 or s.nStageTime - r.nAt >= 40.0 then
      local nNew, nPrev = 0, 0
      local tWorld = api.world.GetWorldAPIs()
      for sVid, t in pairs(V.GetVehicles()) do
        if not r.tKnown[sVid] and t.nVehicle ~= nil and tWorld.transform:HasTransform(t.nVehicle) == true then
          nNew = nNew + 1
        end
      end
      for _ in pairs(r.tPreviewVids) do nPrev = nPrev + 1 end
      Record("veh_outpost_raw_commit", r.bCan == true and nNew == 1,
        string.format("committed=%s liveNewVehicles=%d (want true, 1; refusal reasons in diag.log)", tostring(r.bCan), nNew))
      Record("veh_no_preview_vid", r.sPhase == "done" and nPrev == 0,
        string.format("vids registered while only the preview stood=%d (want 0) phase=%s", nPrev, tostring(r.sPhase)))
      -- VEH-10: after the outposts placed by this plan (two in vc_multi, vc_place's rotated one and this one, with
      -- outpost vehicle 1 left parked away from its outpost by vc_park), every outpost holds exactly one vehicle.
      local nSpawns, nVehs, nWorst, sDup = OutpostCensus()
      Record("veh_one_per_outpost", nSpawns >= 2 and nWorst == 1 and nVehs == nSpawns,
        string.format("spawnPoints=%d vehicles=%d mostAtOneSpawn=%d (want 1) %s", nSpawns, nVehs, nWorst,
          sDup ~= "" and ("dup: " .. sDup) or ""))
      SetStage("vc_drift_cam")
    end
  end

  -- Phase 2C (VEH-08): 2.5x speed high-speed turning/drift 3P camera bounds + 1P/3P toggle preservation.
  local StepDriftCam = function()
    local vc = s.vc
    local tWorld = api.world.GetWorldAPIs()
    local Vector3 = require("Vector3")
    local Quaternion = require("Quaternion")
    local TransformQ = require("TransformQ")
    local tPrefs = Bridge.GetPrefs()
    local dc = vc.tDriftCam
    if dc == nil then
      dc = {
        sPhase = "enter",
        nAt = s.nStageTime,
        nOldSpeed = tonumber(tPrefs.veh_speed) or 100,
        nMaxCamDist = 0,
        nMaxVelX = 0,
        nMaxVelZ = 0,
        nYaw = 0,
      }
      tPrefs.veh_speed = 250
      local x, y, z, yaw = VehPose(vc.nVeh)
      dc.x0, dc.y0, dc.z0, dc.yaw0 = x, y, z, yaw or 0
      dc.nYaw = dc.yaw0
      require("Editors.Shared.BaseUIMode").SetNewMode("DriveVehicle", {nVehicle = vc.nVeh, nSeat = 1, bThirdPersonCamera = true})
      vc.tDriftCam = dc
      return
    end
    local cmm = tWorld.CameraModeManager
    local sCamMode = cmm and cmm.GetCurrentModeName and cmm:GetCurrentModeName() or nil
    if dc.sPhase == "enter" then
      if (sCamMode == "ThirdPersonVehicle" and s.nStageTime - dc.nAt >= 0.4) or s.nStageTime - dc.nAt >= 6.0 then
        dc.sPhase = "drift"
        dc.nAt = s.nStageTime
        dc.bSpiked = false
      end
      return
    end
    if dc.sPhase == "drift" then
      local nT = s.nStageTime - dc.nAt
      local tEnt = cmm and cmm.GetMainCameraEntityData and cmm:GetMainCameraEntityData() or nil
      local tModeData = tEnt and tEnt.tModeData or nil
      -- Rotate vehicle rapidly (2.2 rad/s drift turn) and inject extreme 2.5x lateral+forward drift velocity.
      dc.nYaw = dc.yaw0 + nT * 2.2
      if dc.x0 ~= nil then
        pcall(tWorld.transform.SetTransform, tWorld.transform, vc.nVeh,
          TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(dc.nYaw, 0, 0)), Vector3:new(dc.x0, dc.y0, dc.z0)))
      end
      if tModeData ~= nil and not dc.bSpiked then
        dc.bSpiked = true
        tModeData.vVehicleVelocity = Vector3:new(-45.0, 0.0, 48.0)
      end
      if tModeData ~= nil and tModeData.vVehicleVelocity ~= nil and nT >= 0.15 then
        local vv = tModeData.vVehicleVelocity
        dc.nMaxVelX = math.max(dc.nMaxVelX, math.abs(vv:GetX()))
        dc.nMaxVelZ = math.max(dc.nMaxVelZ, math.abs(vv:GetZ()))
      end
      if cmm ~= nil and cmm.GetPosYPRZoom ~= nil and dc.x0 ~= nil and nT >= 0.15 then
        local vCam = cmm:GetPosYPRZoom()
        if vCam ~= nil then
          local d = math.sqrt((vCam:GetX() - dc.x0) ^ 2 + (vCam:GetY() - (dc.y0 + 1.75)) ^ 2 + (vCam:GetZ() - dc.z0) ^ 2)
          if d > dc.nMaxCamDist then
            dc.nMaxCamDist = d
          end
        end
      end
      if nT >= 1.2 then
        if tModeData ~= nil and type(tModeData.nVehicleYaw) == "number" then
          local trV = tWorld.transform:CalculateWorldTransform(vc.nVeh)
          local vF = trV and trV:GetF() or nil
          if vF ~= nil then
            local nTargetYaw = -math.atan(vF:X(), vF:Z())
            dc.nYawLag = math.abs(((nTargetYaw - tModeData.nVehicleYaw) + math.pi) % (2 * math.pi) - math.pi)
          end
        end
        -- Verify 1P/3P camera toggle still works cleanly.
        local st = Vehicles().GetState()
        if st.tDriveModeSelf ~= nil and st.tDriveModeSelf.SwitchCamera ~= nil then
          pcall(st.tDriveModeSelf.SwitchCamera, st.tDriveModeSelf, false)
        end
        dc.sPhase = "toggle1p"
        dc.nAt = s.nStageTime
      end
      return
    end
    if dc.sPhase == "toggle1p" then
      if sCamMode == "Vehicle" or s.nStageTime - dc.nAt >= 2.0 then
        dc.bSaw1P = (sCamMode == "Vehicle")
        local st = Vehicles().GetState()
        if st.tDriveModeSelf ~= nil and st.tDriveModeSelf.SwitchCamera ~= nil then
          pcall(st.tDriveModeSelf.SwitchCamera, st.tDriveModeSelf, true)
        end
        dc.sPhase = "toggle3p"
        dc.nAt = s.nStageTime
      end
      return
    end
    if sCamMode == "ThirdPersonVehicle" or s.nStageTime - dc.nAt >= 2.0 then
      local bSaw3P = (sCamMode == "ThirdPersonVehicle")
      tPrefs.veh_speed = dc.nOldSpeed
      local bWrapped = rawget(require("Components.Cameras.ThirdPersonVehicleCamera"), "__PZ2CoopVehOrigTPAdvance") ~= nil
      local bOk = bWrapped and dc.nMaxCamDist > 2.0 and dc.nMaxCamDist <= 7.2 and
        dc.nMaxVelX <= 12.1 and dc.nMaxVelZ <= 22.1 and
        (dc.nYawLag or 99) < 0.75 and dc.bSaw1P == true and bSaw3P == true
      Record("veh_drift_cam_bounds", bOk,
        string.format("wrapped=%s maxCamDist=%.2fm(<=7.2) maxVel=(%.1f,%.1f) yawLag=%.2frad 1P=%s 3P=%s",
          tostring(bWrapped), dc.nMaxCamDist, dc.nMaxVelX, dc.nMaxVelZ, dc.nYawLag or -1,
          tostring(dc.bSaw1P), tostring(bSaw3P)))
      SetStage("vc_rail")
    end
  end

  local StepCleanup = function()
    local vc = s.vc
    if not vc.bCleaned then
      vc.bCleaned = true
      -- What a player's bug report would carry, taken with a friend, avatars and cars in the zoo. Its text is in diag.log
      -- ("snap:", "trace @"); a part the running game refuses counts as failed.
      local SelfCheck = require("PZ2Coop.SelfCheck")
      local nParts, nFailed = SelfCheck.Snapshot("autotest")
      Record("report_snapshot", nParts >= 7 and nFailed == 0, string.format("parts=%d (want 7+) failed=%d (want 0)", nParts, nFailed))
      -- The plan itself warps cars and seats, but nothing it does may stay wrong long enough to be reported.
      Record("selfcheck_quiet", SelfCheck.CountLogged() == 0,
        string.format("self-check findings in a healthy zoo=%d (want 0; see check: in diag.log)", SelfCheck.CountLogged()))
      SetFriendSeat(nil)
      pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "Select")
      return
    end
    if s.nStageTime >= 0.5 then
      pcall(api.entity.DestroyEntity, vc.nVeh)
      SetStage("vc_speed")
    end
  end

  -- C5: a mid-session change of the host's vehicle speed multiplier reaches the guest (loopback takes the host's
  -- periodic "vspd" broadcast as a guest would) and is applied to the native speed patch within 2.5 s.
  local StepSpeed = function()
    local vc = s.vc
    local tPrefs = Bridge.GetPrefs()
    if vc.tSpd == nil then
      local nOld = tonumber(tPrefs.veh_speed) or 100
      vc.tSpd = {nOld = nOld, nWant = (nOld == 150) and 175 or 150, nAt = s.nStageTime}
      tPrefs.veh_speed = vc.tSpd.nWant
      Log("vc_speed: host veh_speed " .. tostring(nOld) .. " -> " .. tostring(vc.tSpd.nWant))
      return
    end
    local t = vc.tSpd
    local nHost = Bridge.GetHostVehSpeed and Bridge.GetHostVehSpeed() or nil
    local nApplied = Vehicles().GetState().nAppliedSpeedPct
    if t.nDone == nil and ((nHost == t.nWant and nApplied == t.nWant) or s.nStageTime - t.nAt >= 2.5) then
      Record("veh_live_speed_multiplier", nHost == t.nWant and nApplied == t.nWant,
        string.format("host pref %s -> %s: guest hostVehSpeed=%s applied=%s after %.2fs (want %s within 2.5 s)",
          tostring(t.nOld), tostring(t.nWant), tostring(nHost), tostring(nApplied), s.nStageTime - t.nAt, tostring(t.nWant)))
      tPrefs.veh_speed = t.nOld
      t.nDone = s.nStageTime
    end
    if t.nDone ~= nil and (Bridge.GetHostVehSpeed() == t.nOld or s.nStageTime - t.nDone >= 2.5) then
      -- veh_npc_guest (vc_guest) runs in its own opt-in plan vehicle_guest_npc: it needs walking park visitors.
      SetStage("cleanup")
    end
  end

  local StepGuestOnly = function()
    s.vc = s.vc or {}
    SetStage("vc_guest")
  end

  -- G3: we drive a fresh buggy from 8 m behind a walking park visitor along its walking direction (the crowd sim
  -- overrides teleports and nobody stands still), only where nothing solid lies on that run-up. Collision = the buggy slows below 70% of its entry speed in the pass
  -- window (opens c_nGuestNear before the visitor) or never passes; push = the visitor moves >= 1 m along the lane.
  local c_nGuestNear = 3.0
  local c_nGuestRun = 8.0
  local c_nGuestLead = 2.8 -- seconds from the sample to the buggy reaching the visitor
  local c_tSolidFlags = {"Flag_Building", "Flag_Scenery", "Flag_NonStaticScenery", "Flag_Prop", "Flag_HabitatBoundary",
    "Flag_Tree_trunk", "Flag_Facility", "Flag_Ride", "Flag_Car_OffTrack", "Flag_Exhibit", "Flag_StaticEnrichment",
    "Flag_Enrichment", "Flag_Animal"}
  local VisitorPos = function(_n)
    local bP, vP = pcall(function() return api.world.GetWorldAPIs().transform:CalculateWorldTransform(_n):GetPos() end)
    return bP and vP or nil
  end
  local StepGuest = function()
    local tWorld = api.world.GetWorldAPIs()
    local Vector3 = require("Vector3")
    local Quaternion = require("Quaternion")
    local TransformQ = require("TransformQ")
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    local vc = s.vc
    vc.g = vc.g or {sPhase = "sample", nAt = s.nStageTime, tPos0 = {}}
    local g = vc.g
    local nT = s.nStageTime - g.nAt
    if g.sPhase == "sample" then
      if next(g.tPos0) == nil then
        for _, n in ipairs(require("PZ2Coop.VisitorSync").ListVisitors()) do
          g.tPos0[n] = VisitorPos(n)
        end
        if next(g.tPos0) == nil and nT >= 15.0 then -- report it instead of waiting out the runner's timeout
          Record("veh_npc_guest", false, "no park visitors listed within 15 s")
          SetStage("cleanup")
        end
        return
      end
      if g.tPos1 == nil then
        if nT >= 1.0 then
          g.tPos1 = {}
          for n in pairs(g.tPos0) do g.tPos1[n] = VisitorPos(n) end
        end
        return
      end
      if nT < 2.0 then
        return
      end
      local ph = api.physics
      local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
      local nSolid = 0
      for _, k in ipairs(c_tSolidFlags) do nSolid = nSolid | (ph[k] or 0) end
      local nStill, tMoves = 0, {}
      for n, v0 in pairs(g.tPos0) do
        local vM, v1 = g.tPos1[n], VisitorPos(n)
        if v0 ~= nil and v1 ~= nil then tMoves[#tMoves + 1] = (v1 - v0):WithY(0):Length() end
        if g.nGuest == nil and v0 ~= nil and vM ~= nil and v1 ~= nil then
          -- Straight walkers only: both 1 s steps 0.4..1.6 m with headings within ~10 degrees.
          local ax, az, bx, bz = vM:GetX() - v0:GetX(), vM:GetZ() - v0:GetZ(), v1:GetX() - vM:GetX(), v1:GetZ() - vM:GetZ()
          local la, lb = math.sqrt(ax * ax + az * az), math.sqrt(bx * bx + bz * bz)
          if la >= 0.4 and la <= 1.6 and lb >= 0.4 and lb <= 1.6 and (ax * bx + az * bz) / (la * lb) >= 0.985 then
            nStill = nStill + 1
            local dx, dz = bx / lb, bz / lb
            -- Where the visitor will be when the buggy (spawn 0.5 s + enter 0.8 s + ~1.5 s run) reaches it.
            local px, pz = v1:GetX() + bx * c_nGuestLead, v1:GetZ() + bz * c_nGuestLead
            local py = RaycastGroundY(px, pz, nil)
            local x0, z0 = px - dx * c_nGuestRun, pz - dz * c_nGuestRun
            local y0 = RaycastGroundY(x0, z0, nil)
            local yM = RaycastGroundY(px - dx * c_nGuestRun * 0.5, pz - dz * c_nGuestRun * 0.5, nil)
            if py ~= nil and y0 ~= nil and yM ~= nil and math.abs(y0 - py) < 0.4 and math.abs(yM - py) < 0.4 then
              local bS, tH = pcall(ph.SphereSweep, nPhys, Vector3:new(x0 - dx * 3, y0 + 0.9, z0 - dz * 3),
                Vector3:new(px + dx * 4, py + 0.9, pz + dz * 4), 1.5, nSolid, 4)
              -- Path railings get their colliders only while someone drives (Vehicles rail capsules): none near the run-up.
              local bRail = false
              local Presence = require("PZ2Coop.Presence")
              local bR, tRail = pcall(Presence.GetClosedRailingPieces, (x0 + px) * 0.5, py, (z0 + pz) * 0.5, 12.0, {})
              for _, r in pairs(bR and type(tRail) == "table" and tRail or {}) do
                local t = math.max(-3, math.min(c_nGuestRun + 4, (r.x - x0) * dx + (r.z - z0) * dz))
                local ex, ez = r.x - (x0 + dx * t), r.z - (z0 + dz * t)
                if ex * ex + ez * ez < 2.0 * 2.0 then bRail = true end
              end
              if bS and (type(tH) ~= "table" or tH[1] == nil) and not bRail then
                g.nGuest, g.dx, g.dz, g.x, g.y, g.z = n, dx, dz, x0, y0, z0
                g.yaw = math.atan(dx, dz)
              end
            end
          end
        end
      end
      if g.nGuest == nil then
        table.sort(tMoves)
        Record("veh_npc_guest", false, string.format("no walking visitor with a clear 8 m run-up (walkers=%d visitors=%d slowest=%.2f,%.2f,%.2f m in 2 s)",
          nStill, #tMoves, tMoves[1] or -1, tMoves[2] or -1, tMoves[3] or -1))
        SetStage("cleanup")
        return
      end
      local bOk, nV = pcall(api.entity.InstantiatePrefab, "VEH_Staff_Buggy", "AutotestGuestBuggy", nil,
        TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(g.yaw, 0, 0)), Vector3:new(g.x, g.y + 0.25, g.z)),
        api.entity.NullEntityID, true, {})
      g.nVeh = bOk and nV or nil
      g.sPhase, g.nAt = "spawn", s.nStageTime
      Log(string.format("vc_guest: visitor %s walking, buggy %s at (%.1f,%.1f,%.1f) dir=(%.2f,%.2f) walkers=%d",
        tostring(g.nGuest), tostring(g.nVeh), g.x, g.y, g.z, g.dx, g.dz, nStill))
      return
    end
    if g.sPhase == "spawn" then
      if g.nVeh ~= nil and tWorld.transform:HasTransform(g.nVeh) and nT >= 0.5 then
        BaseUIMode.SetNewMode("DriveVehicle", {nVehicle = g.nVeh, bThirdPersonCamera = true})
        g.sPhase, g.nAt = "enter", s.nStageTime
      elseif nT >= 10.0 then
        Record("veh_npc_guest", false, "buggy never got a transform")
        SetStage("cleanup")
      end
      return
    end
    if g.sPhase == "enter" then
      if nT >= 0.8 then
        -- Warm-up press (the first synthetic W after a focus change can be lost), then hold W.
        Bridge.SendCommand("autotest_drive", {on = "1"})
        Bridge.SendCommand("autotest_drive", {on = "0"})
        Bridge.SendCommand("autotest_drive", {on = "1"})
        g.sPhase, g.nAt = "drive", s.nStageTime
      end
      return
    end
    local trV = tWorld.transform:CalculateWorldTransform(g.nVeh)
    local vG = VisitorPos(g.nGuest)
    if trV ~= nil and vG ~= nil and not g.bPassed then
      local vx, vz = trV:GetPos():GetX(), trV:GetPos():GetZ()
      local spd = tWorld.vehicles:GetVehicleSpeed(g.nVeh) or 0
      local nAlong = (vG:GetX() - vx) * g.dx + (vG:GetZ() - vz) * g.dz
      if g.vG0 == nil and nAlong <= c_nGuestNear then
        g.vG0, g.nSpd0, g.nMinSpd, g.nPush = vG, spd, spd, 0
      end
      if g.vG0 ~= nil then
        g.nMinSpd = math.min(g.nMinSpd, spd)
        g.nPush = math.max(g.nPush, (vG:GetX() - g.vG0:GetX()) * g.dx + (vG:GetZ() - g.vG0:GetZ()) * g.dz)
        if nAlong < -1.0 then
          g.bPassed = true
          g.nLat = math.abs((vG:GetX() - vx) * g.dz - (vG:GetZ() - vz) * g.dx)
        end
      end
      if s.nStageTime >= (g.nNextLog or 0) then
        g.nNextLog = s.nStageTime + 0.1
        Log(string.format("vc_guest car=(%.2f,%.2f) spd=%.2f visitor=(%.2f,%.2f) along=%.2f", vx, vz, spd, vG:GetX(),
          vG:GetZ(), nAlong))
      end
    end
    if g.nExitAt ~= nil then
      -- Destroy the buggy only after drive mode has really closed (it restores the chassis collision pairs on exit);
      -- destroying it in the same tick as SetNewMode crashed the game (access violation) in a busy zoo.
      if s.nStageTime - g.nExitAt >= 0.5 then
        pcall(api.entity.DestroyEntity, g.nVeh)
        SetStage("cleanup")
      end
      return
    end
    if nT >= 4.0 then
      Bridge.SendCommand("autotest_drive", {on = "0"})
      local bLane = g.bPassed == true and (g.nLat or 99) <= 1.0
      local bNoHit = g.nSpd0 ~= nil and g.nSpd0 > 1.0 and g.nMinSpd >= 0.7 * g.nSpd0
      local bNoPush = (g.nPush or 99) < 1.0
      Record("veh_npc_guest", bLane and bNoHit and bNoPush,
        string.format("visitor=%s passed=%s lat=%.2f spdIn=%.2f minSpd=%.2f push=%.2fm", tostring(g.nGuest),
          tostring(g.bPassed == true), g.nLat or -1, g.nSpd0 or -1, g.nMinSpd or -1, g.nPush or -1))
      pcall(BaseUIMode.SetNewMode, "Select")
      g.nExitAt = s.nStageTime
    end
  end

  local StepRail = function()
    local tWorld = api.world.GetWorldAPIs()
    local Vector3 = require("Vector3")
    local Quaternion = require("Quaternion")
    local TransformQ = require("TransformQ")
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    local Vehicles = require("PZ2Coop.Vehicles")
    local Presence = require("PZ2Coop.Presence")
    local vc = s.vc
    vc.rl = vc.rl or {sPhase = "spawn", nAt = s.nStageTime}
    local rl = vc.rl
    local nT = s.nStageTime - rl.nAt
    if rl.sPhase == "spawn" then
      if rl.nVeh == nil then
        local ph = api.physics
        local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
        local nSolid = 0
        for _, k in ipairs(c_tSolidFlags) do nSolid = nSolid | (ph[k] or 0) end
        -- The test zoo is the user's own and changes (2026-12-11 it became a Career_Zoo_02_01 park with no railing at
        -- the old spot): fall back to railings around the camera, then the park entrance.
        local tP = Presence.GetClosedRailingPieces(-471.0, 24.38, -4.0, 20.0, {})
        if next(tP or {}) == nil then
          local tCentres = {}
          local bC, vCam = pcall(function() return tWorld.CameraModeManager:GetPosYPRZoom() end)
          if bC and vCam ~= nil then
            local nGy = RaycastGroundY(vCam:GetX(), vCam:GetZ(), vCam:GetY())
            tCentres[#tCentres + 1] = {vCam:GetX(), nGy or vCam:GetY(), vCam:GetZ()}
          end
          local vE = Presence.GetEntranceSpawnPose ~= nil and Presence.GetEntranceSpawnPose() or nil
          if vE ~= nil then
            tCentres[#tCentres + 1] = {vE:GetX(), vE:GetY() - 1.7, vE:GetZ()}
          end
          for _, c in ipairs(tCentres) do
            tP = Presence.GetClosedRailingPieces(c[1], c[2], c[3], 40.0, {})
            if next(tP or {}) ~= nil then
              break
            end
          end
        end
        -- The pieces come in random order, so each run tested another spot. Always the run-up with the most room to other
        -- railings (they have no collision until a car is driven, so the sweep below cannot see them).
        local RoomOf = function(_sx, _sz, _dx, _dz)
          local nMin = math.huge
          for _, q in pairs(tP) do
            for u = -2.5, 4.0, 0.5 do
              local nD = math.sqrt((q.x - _sx - _dx * u) ^ 2 + (q.z - _sz - _dz * u) ^ 2)
              if nD < nMin then nMin = nD end
            end
          end
          return nMin
        end
        -- The sweep below does not report what it starts in: the car was spawned inside a wall and thrown out sideways
        -- (traced 2026-12-21). Its whole length must be free first.
        local StartFree = function(_sx, _sy, _sz, _dx, _dz)
          for _, u in ipairs({-2.0, 0, 2.0}) do
            local bI, tI = pcall(ph.IntersectSphere, nPhys, Vector3:new(_sx + _dx * u, _sy + 0.9, _sz + _dz * u), 1.4, nSolid)
            if not bI or type(tI) == "table" and tI[1] ~= nil then
              return false
            end
          end
          return true
        end
        local best = nil
        local nPieces, nSweepHit, sHit = 0, 0, ""
        for _, p in pairs(tP or {}) do
          nPieces = nPieces + 1
          -- Try both normals perpendicular to the railing segment (yaw = atan(dx, dz), so normal = (cos(yaw), -sin(yaw)))
          local nx0, nz0 = math.cos(p.yaw), -math.sin(p.yaw)
          for _, sign in ipairs({1, -1}) do
            local dx, dz = nx0 * sign, nz0 * sign -- travel direction TOWARD the railing
            local sx, sz = p.x - dx * 7.0, p.z - dz * 7.0
            local sy = RaycastGroundY(sx, sz, p.y)
            local my = RaycastGroundY(p.x - dx * 3.5, p.z - dz * 3.5, p.y)
            -- Run-up on the path deck: the case under test is a car on the path driving into its own railing.
            if sy ~= nil and my ~= nil and math.abs(sy - p.y) < 0.5 and math.abs(my - p.y) < 0.5 and
              Presence.IsPathDeckAt(sx, sy, sz) and Presence.IsPathDeckAt(p.x - dx * 3.5, my, p.z - dz * 3.5) then
              local bS, tH = pcall(ph.SphereSweep, nPhys, Vector3:new(sx, sy + 0.9, sz),
                Vector3:new(p.x - dx * 0.5, p.y + 0.9, p.z - dz * 0.5), 1.3, nSolid, 4)
              if not (bS and (type(tH) ~= "table" or tH[1] == nil)) then
                nSweepHit = nSweepHit + 1
                local h = bS and type(tH) == "table" and tH[1] or nil
                local nE = type(h) == "table" and (h.nEntityID or h.entityID) or h
                if sHit == "" and nE ~= nil then
                  local bN, sN = pcall(function()
                    return tWorld.placement:GetPartResourceName(tWorld.scenery_puppets:EntityIDToPlacementID(nE))
                  end)
                  sHit = tostring(nE) .. ":" .. tostring(bN and sN or "?")
                end
              end
              if bS and (type(tH) ~= "table" or tH[1] == nil) and StartFree(sx, sy, sz, dx, dz) then
                local nRoom = RoomOf(sx, sz, dx, dz)
                if best == nil or nRoom > best.nRoom or nRoom == best.nRoom and (sx < best.sx or sx == best.sx and sz < best.sz) then
                  best = {sx = sx, sy = sy, sz = sz, rx = p.x, ry = p.y, rz = p.z, dx = dx, dz = dz, yaw = math.atan(dx, dz),
                    nRoom = nRoom}
                end
              end
            end
          end
        end
        if best == nil then
          Record("veh_path_railing", false, string.format(
            "no railing piece with clear 7 m run-up (pieces=%d sweepHits=%d firstHit=%s)", nPieces, nSweepHit, sHit))
          SetStage("vc_cleanup")
          return
        end
        rl.best = best
        local bOk, nV = pcall(api.entity.InstantiatePrefab, "VEH_Staff_Buggy", "AutotestRailBuggy", nil,
          TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(best.yaw, 0, 0)), Vector3:new(best.sx, best.sy + 0.25, best.sz)),
          api.entity.NullEntityID, true, {})
        rl.nVeh = bOk and nV or nil
        Log(string.format("vc_rail: spawned buggy=%s at (%.1f,%.2f,%.1f) -> rail (%.1f,%.2f,%.1f) dir=(%.2f,%.2f) room=%.1f",
          tostring(rl.nVeh), best.sx, best.sy, best.sz, best.rx, best.ry, best.rz, best.dx, best.dz, best.nRoom))
        return
      end
      if tWorld.transform:HasTransform(rl.nVeh) and nT >= 0.5 then
        BaseUIMode.SetNewMode("DriveVehicle", {nVehicle = rl.nVeh, bThirdPersonCamera = true})
        rl.sPhase, rl.nAt = "enter", s.nStageTime
      elseif nT >= 10.0 then
        Record("veh_path_railing", false, "buggy never got a transform")
        SetStage("vc_cleanup")
      end
      return
    end
    if rl.sPhase == "enter" then
      if nT >= 0.8 then
        local vst = Vehicles.GetState()
        local nBodies = 0
        for _ in pairs(vst.tRailBodies or {}) do nBodies = nBodies + 1 end
        rl.nBodies0 = nBodies
        Log(string.format("vc_rail: entering drive seat=%s veh=%s railBodies=%d ghost=%s",
          tostring(vst.nLocalSeat), tostring(vst.nVehicle), nBodies, tostring(vst.bVehPortalGhost)))
        Bridge.SendCommand("autotest_drive", {on = "1"})
        Bridge.SendCommand("autotest_drive", {on = "0"})
        Bridge.SendCommand("autotest_drive", {on = "1"})
        rl.sPhase, rl.nAt, rl.maxAlong, rl.maxSpd, rl.bGhost = "drive", s.nStageTime, -999, 0, false
      end
      return
    end
    if rl.sPhase == "drive" then
      local tr = tWorld.transform:CalculateWorldTransform(rl.nVeh)
      local vst = Vehicles.GetState()
      local b = rl.best
      if tr ~= nil then
        local p = tr:GetPos()
        -- Signed distance past the railing plane along travel direction (starts at -7.0, rail is at 0.0)
        local nAlong = (p:GetX() - b.rx) * b.dx + (p:GetZ() - b.rz) * b.dz
        local spd = tWorld.vehicles:GetVehicleSpeed(rl.nVeh) or 0
        if nAlong > rl.maxAlong then rl.maxAlong = nAlong end
        rl.sEnd = string.format("(%.1f,%.2f,%.1f)", p:GetX(), p:GetY(), p:GetZ())
        if spd > rl.maxSpd then rl.maxSpd = spd end
        if vst.bVehPortalGhost then rl.bGhost = true end
      end
      if nT >= 3.0 then
        Bridge.SendCommand("autotest_drive", {on = "0"})
        local nBodies = 0
        for _ in pairs(vst.tRailBodies or {}) do nBodies = nBodies + 1 end
        if rl.maxSpd <= 1.0 then
          pcall(function()
            local p, ph, tNames = tWorld.transform:CalculateWorldTransform(rl.nVeh):GetPos(), api.physics, {}
            local nAll = (ph.Flag_Guest or 0) | (ph.Flag_Staff or 0) | (ph.Flag_Path or 0)
            for _, k in ipairs(c_tSolidFlags) do nAll = nAll | (ph[k] or 0) end
            for _, h in ipairs(ph.IntersectSphere(api.entity.FindEntityByName("MainPhysicsWorld"), p, 2.0, nAll) or {}) do
              local nE = type(h) == "table" and (h.nEntityID or h.entityID) or h
              tNames[#tNames + 1] = tostring(nE) .. ":" .. tostring(api.entity.GetName and api.entity.GetName(nE) or "?")
            end
            Log("vc_rail: car " .. tostring(rl.nVeh) .. " did not move, touching: " .. table.concat(tNames, " "))
          end)
        end
        local bReached = rl.maxAlong >= -3.5
        local bStopped = rl.maxAlong <= 0.2
        Record("veh_path_railing", rl.maxSpd > 1.0 and bReached and bStopped,
          string.format("bodies0=%d bodies=%d maxAlong=%.2f (rail=0.0, start=-7.0) maxSpd=%.2f ghost=%s end=%s",
            rl.nBodies0 or 0, nBodies, rl.maxAlong, rl.maxSpd, tostring(rl.bGhost), tostring(rl.sEnd)))
        pcall(BaseUIMode.SetNewMode, "Select")
        rl.sPhase, rl.nAt = "exit", s.nStageTime
      end
      return
    end
    if nT >= 0.5 then
      if rl.nVeh ~= nil then pcall(api.entity.DestroyEntity, rl.nVeh) end
      SetStage("vc_cleanup")
    end
  end

  return {
    vc_setup = StepSetup,
    vc_driver = StepDriver,
    vc_seated = StepSeated,
    vc_many = StepMany,
    vc_lights = StepLights,
    vc_camera = StepCamera,
    vc_exit = StepExit,
    vc_multi = StepMulti,
    vc_solo_dup = StepSoloDup,
    vc_park = StepPark,
    vc_place = StepPlace,
    vc_outpost_raw = StepOutpostRaw,
    vc_drift_cam = StepDriftCam,
    vc_cleanup = StepCleanup,
    vc_speed = StepSpeed,
    vc_guest = StepGuest,
    vc_guest_only = StepGuestOnly,
    vc_rail = StepRail,
  }
end
