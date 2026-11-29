-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): friend avatar hat + name label regression (batch 6,
-- AVA-01 / AVA-02). Loopback mirrors our own avatar as the "friend"; the hat is injected through the same 0x12
-- avatar packet path the network uses, the friend's driving is fed as 0x13 "vpose" packets (as at_vehicle_coop).
local global = _G
local api = global.api
local string = global.string
local math = global.math
local pcall = global.pcall
local pairs = global.pairs
local ipairs = global.ipairs
local table = global.table
local tostring = global.tostring
local type = global.type
local require = global.require
local coroutine = global.coroutine
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  local RaycastGroundY = H.RaycastGroundY

  local c_nAvatarPacket = 0x12
  local c_nPosePacket = 0x13
  local c_nFeedSpeed = 5.0

  local Presence = function()
    return require("PZ2Coop.Presence")
  end
  local Vehicles = function()
    return require("PZ2Coop.Vehicles")
  end

  local WorldPos = function(_nId)
    if _nId == nil then
      return nil
    end
    local bOk, x, y, z = pcall(function()
      local v = api.world.GetWorldAPIs().transform:CalculateWorldTransform(_nId):GetPos()
      return v:GetX(), v:GetY(), v:GetZ()
    end)
    if bOk and type(x) == "number" then
      return {x = x, y = y, z = z}
    end
    return nil
  end

  local Fmt = function(_t)
    return _t and string.format("(%.2f,%.2f,%.2f)", _t.x, _t.y, _t.z) or "nil"
  end

  -- Which of these components an entity provides (api.entity.IsFeatureProvidedByEntity, as orbitcamera.lua:53).
  local Features = function(_nId)
    if _nId == nil then
      return "nil"
    end
    local tHas = {}
    for _, sF in ipairs({"animationproxy", "attachpoint", "model", "modelskeleton", "rendergroupmember", "rendergroup",
      "assetpackageprovider", "bakedanimation", "animationcontrol"}) do
      local bOk, bHas = pcall(function()
        return api.entity.IsFeatureProvidedByEntity(_nId, api.componentmanager.LookupFeatureID(sF))
      end)
      if bOk and bHas then
        tHas[#tHas + 1] = sF
      end
    end
    return table.concat(tHas, ",")
  end

  local BodyReady = function()
    local tB = Presence().GetFriendBody()
    return tB ~= nil and tB.nAvatar ~= nil and tB.tAnim ~= nil and tB.co ~= nil and coroutine.status(tB.co) == "dead"
  end

  local FirstHatPrefab = function(_sGroup)
    local cPS = api.database.GetPreparedStatementInstance("Inventory", "GetHatsForAvatars")
    if cPS == nil then
      return nil
    end
    api.database.BindComplete(cPS)
    api.database.Step(cPS)
    local tHats = api.database.GetAllResults(cPS, false) or {}
    local sAge, sGender = string.sub(_sGroup or "AM", 1, 1), string.sub(_sGroup or "AM", 2, 2)
    for _, tHat in pairs(tHats) do
      if type(tHat) == "table" and type(tHat[2]) == "string" then
        return tHat[2] .. sAge .. sGender, #tHats
      end
    end
    return nil, #tHats
  end

  -- On foot in explore so the loopback friend is drawn as an avatar (pose m >= 1).
  local StepWalk = function()
    if s.au == nil then
      s.au = {}
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {vStartingPos = vCam})
      return
    end
    if BodyReady() and s.nStageTime >= 2.0 then
      SetStage("au_hat_inject")
    elseif s.nStageTime >= 25.0 then
      Record("ava_friend_body", false, "friend avatar never built")
      SetStage("au_cleanup")
    end
  end

  local StepHatInject = function()
    local tData = Presence().GetFriendAvatarData()
    local sHat, nHats = FirstHatPrefab(tData and tData.group)
    if tData == nil or sHat == nil then
      Record("ava_hat_reaches_skeleton", false, "no friend avatar data or hat list (hats=" .. tostring(nHats) .. ")")
      SetStage("au_label_setup")
      return
    end
    local tAvatar = {}
    for k, v in pairs(tData) do
      tAvatar[k] = v
    end
    tAvatar.items = {Hats = {prefab = sHat}}
    Presence().OnPacket({nType = c_nAvatarPacket, tData = tAvatar})
    s.au.sHat = sHat
    Log("au_hat_inject: friend avatar re-sent with hat " .. sHat .. " (hats in db=" .. tostring(nHats) .. ")")
    SetStage("au_hat_check")
  end

  -- AVA-01: the hat root carries no components of its own (features probe: hat{}); its parts reach the animated
  -- skeleton by relative path from the hat's parent, exactly as vanilla Hat -> Head -> animated root
  -- (startscreenavatar.lua:442). So its grandparent must be our animated root, not the HeadRig RenderGroup.
  -- (Its own transform is only the inherited head-rig transform, so world positions cannot show the bug.)
  local StepHatCheck = function()
    local au = s.au
    if not BodyReady() or s.nStageTime < 2.0 then
      if s.nStageTime >= 25.0 then
        Record("ava_hat_reaches_skeleton", false, "friend avatar with hat never rebuilt")
        SetStage("au_label_setup")
      end
      return
    end
    local tB = Presence().GetFriendBody()
    local tr = api.world.GetWorldAPIs().transform
    local nRig = tB.tAnim.nHeadRig
    local nHead = nRig and api.entity.FindEntityByName("Head", nRig) or api.entity.FindEntityByName("Head", tB.nAvatar)
    local nHat = (nRig and api.entity.FindEntityByName("Hat", nRig)) or (nHead and api.entity.FindEntityByName("Hat", nHead))
    local nParent = nHat and tr:GetParent(nHat) or nil
    local nGrand = nParent and tr:GetParent(nParent) or nil
    local sFeat = Features(nGrand)
    Log(string.format("au_hat_check: rig=%s head=%s hat=%s parent=%s grandparent=%s features: avatar{%s} head{%s} hat{%s}",
      tostring(nRig), tostring(nHead), tostring(nHat), tostring(nParent), tostring(nGrand), Features(tB.nAvatar),
      Features(nHead), Features(nHat)))
    local bOk = nHat ~= nil and nGrand == tB.nAvatar and string.find(sFeat, "bakedanimation", 1, true) ~= nil
    Record("ava_hat_reaches_skeleton", bOk, string.format("hat=%s id=%s parent=%s(%s) grandparent=%s{%s} avatarRoot=%s",
      tostring(au.sHat), tostring(nHat), tostring(nParent), nParent == nRig and "HeadRig" or (nParent == nHead and "Head" or "?"),
      tostring(nGrand), sFeat, tostring(tB.nAvatar)))
    SetStage("au_label_setup")
  end

  local VehPose = function(_nVeh)
    local tr = api.world.GetWorldAPIs().transform:CalculateWorldTransform(_nVeh)
    if tr == nil then
      return nil
    end
    local vP = tr:GetPos()
    return vP:GetX(), vP:GetY(), vP:GetZ(), tr:GetOr():ToYawPitchRoll():GetX()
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

  -- AVA-02: friend rides in a moving buggy; local player is the front passenger (as vc_setup).
  local StepLabelSetup = function()
    local tWorld = api.world.GetWorldAPIs()
    local au = s.au
    if au.nVeh == nil then
      local Vector3 = require("Vector3")
      local Quaternion = require("Quaternion")
      local TransformQ = require("TransformQ")
      local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
      local gx, gz = vCam:GetX() + 6, vCam:GetZ() + 6
      local gy = RaycastGroundY(gx, gz, vCam:GetY() - 10)
      local bOk, nV = pcall(api.entity.InstantiatePrefab, "VEH_Staff_Buggy", "AutotestAvatarBuggy", nil,
        TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(gx, gy + 0.25, gz)),
        api.entity.NullEntityID, true, {})
      if not bOk or nV == nil then
        Record("ava_label_follows_avatar", false, "VEH_Staff_Buggy spawn failed: " .. tostring(nV))
        SetStage("au_cleanup")
        return
      end
      au.nVeh = nV
      return
    end
    if not tWorld.transform:HasTransform(au.nVeh) or s.nStageTime < 1.0 then
      if s.nStageTime >= 15.0 then
        Record("ava_label_follows_avatar", false, "buggy never got a transform")
        SetStage("au_cleanup")
      end
      return
    end
    require("Editors.Shared.BaseUIMode").SetNewMode("DriveVehicle", {nVehicle = au.nVeh, nSeat = 2, bThirdPersonCamera = true})
    SetStage("au_label_seated")
  end

  local SampleLabel = function(_nTarget, _sKey)
    local au = s.au
    local tLabel = Presence().GetLabelPos()
    local tAv = WorldPos(_nTarget)
    if tLabel ~= nil and tAv ~= nil then
      local nHoriz = math.sqrt((tLabel.x - tAv.x) ^ 2 + (tLabel.z - tAv.z) ^ 2)
      au[_sKey] = math.max(au[_sKey] or 0, nHoriz)
      au[_sKey .. "N"] = (au[_sKey .. "N"] or 0) + 1
      au[_sKey .. "S"] = string.format("label=%s avatar=%s veh=%s", Fmt(tLabel), Fmt(tAv), Fmt(WorldPos(au.nVeh)))
    end
  end

  -- Friend drives the buggy (fed 0x13 poses, drawn by the driver rig) while we ride as front passenger: the name
  -- label must stay over the friend's visible avatar while the buggy moves at 5 m/s.
  local StepLabelSeated = function()
    local au = s.au
    local st = Vehicles().GetState()
    if au.tFeed == nil then
      if s.nStageTime < 1.5 then
        return
      end
      SetFriendSeat(1)
      local x, y, z, yaw = VehPose(au.nVeh)
      au.tFeed = {x = x, y = y, z = z, yaw = yaw, fx = math.sin(yaw), fz = math.cos(yaw), t = 0}
      return
    end
    local nDt = 1 / 30
    pcall(function() nDt = api.time.GetDeltaTimeUnscaled() end)
    local f = au.tFeed
    f.t = f.t + nDt
    local nSpd = f.t >= 1.5 and c_nFeedSpeed or 0
    f.x = f.x + f.fx * nSpd * nDt
    f.z = f.z + f.fz * nSpd * nDt
    f.y = RaycastGroundY(f.x, f.z, f.y) + 0.25
    Vehicles().OnPacket({nType = c_nPosePacket,
      tData = {k = "vpose", x = f.x, y = f.y, z = f.z, yaw = f.yaw, pitch = 0, roll = 0, spd = nSpd, steer = 0}})
    local tFD = st.tFriendDriver
    local nRig = tFD ~= nil and tFD.co == nil and tFD.nAvatar or nil
    if nRig ~= nil and f.t >= 0.5 and f.t < 1.5 then
      SampleLabel(nRig, "nStill")
    elseif nRig ~= nil and f.t >= 2.5 then
      SampleLabel(nRig, "nMoving")
    end
    if f.t >= 5.0 then
      local bOk = (au.nStillN or 0) > 0 and (au.nMovingN or 0) > 0 and au.nStill < 0.15 and au.nMoving < 0.15
      Record("ava_label_follows_avatar", bOk, string.format(
        "driver rig: still n=%d maxHoriz=%.2fm | moving 5m/s n=%d maxHoriz=%.2fm | last %s",
        au.nStillN or 0, au.nStill or -1, au.nMovingN or 0, au.nMoving or -1, tostring(au.nMovingS or au.nStillS)))
      SetStage("au_cleanup")
    end
  end

  local StepCleanup = function()
    local au = s.au or {}
    if not au.bCleaned then
      au.bCleaned = true
      if au.nVeh ~= nil then
        SetFriendSeat(nil)
      end
      pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "Select")
      return
    end
    if s.nStageTime >= 0.5 then
      if au.nVeh ~= nil then
        pcall(api.entity.DestroyEntity, au.nVeh)
      end
      SetStage("cleanup")
    end
  end

  return {
    au_walk = StepWalk,
    au_hat_inject = StepHatInject,
    au_hat_check = StepHatCheck,
    au_label_setup = StepLabelSetup,
    au_label_seated = StepLabelSeated,
    au_cleanup = StepCleanup,
  }
end
