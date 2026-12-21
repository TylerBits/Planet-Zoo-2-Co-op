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
local tonumber = global.tonumber
local type = global.type
local next = global.next
local require = global.require
local coroutine = global.coroutine
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Log, Record = ctx.s, ctx.Log, ctx.Record
  s.au = nil -- per-run state (Register runs once per Autotest.Start)
  -- --case <name>: run only that group of stages, then clean up.
  local c_tCaseStart = {door = "au_door", fac_door = "au_fac_door", vine = "au_vine", step = "au_step", jump = "au_jump", hat = "au_hat_inject",
    label = "au_label_setup", label_mux = "au_label_mux", hover_exit = "au_hover_exit", holdr = "au_holdr", holdr_clear = "au_holdr_clear", holdr_open = "au_holdr_open", props = "au_props", emote = "au_emote"}
  local c_tStageCase = {au_door = "door", au_fac_door = "fac_door", au_vine = "vine", au_step = "step", au_jump = "jump", au_hat_inject = "hat",
    au_hat_check = "hat", au_label_setup = "label", au_label_seated = "label", au_label_mux = "label_mux",
    au_hover_exit = "hover_exit", au_holdr = "holdr", au_holdr_clear = "holdr_clear", au_holdr_open = "holdr_open", au_props = "props", au_emote = "emote"}
  local SetStage = function(_sStage)
    local sCase = c_tStageCase[_sStage]
    if s.sCase ~= nil and sCase ~= nil then
      s.au = s.au or {}
      if not s.au.bCaseStarted then
        s.au.bCaseStarted = true
        if c_tCaseStart[s.sCase] == nil then
          Record("case_filter", false, "avatar_ui has no case named " .. s.sCase)
        end
        _sStage = c_tCaseStart[s.sCase] or "au_cleanup"
      elseif sCase ~= s.sCase then
        _sStage = "au_cleanup"
      end
    end
    return ctx.SetStage(_sStage)
  end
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
      SetStage("au_door")
    elseif s.nStageTime >= 25.0 then
      Record("ava_friend_body", false, "friend avatar never built")
      SetStage("au_cleanup")
    end
  end

  -- Scenery door swing (DOOR-01): a parented part (PL_Door_01) must swing ~90 deg about its hinge and come back,
  -- never be thrown away (world pose written as local) or hidden. Placed by the remote place-part job, sent nowhere.
  local c_sDoorPart = "PL_Door_01"
  local Yaw = function(_nId)
    local bOk, n = pcall(function()
      return api.world.GetWorldAPIs().transform:CalculateWorldTransform(_nId):GetOr():ToYawPitchRoll():GetX()
    end)
    return bOk and type(n) == "number" and n or nil
  end
  local YawDelta = function(_a, _b)
    local d = (_a - _b) % (2 * math.pi)
    if d > math.pi then
      d = d - 2 * math.pi
    end
    return math.abs(d)
  end
  local FindDoor = function(_x, _y, _z)
    local tWorld = api.world.GetWorldAPIs()
    local sp, puppets, placement = tWorld.spatial, tWorld.scenery_puppets, tWorld.placement
    local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0)
    local tHits = sp:SphereQuery(require("Vector3"):new(_x, _y + 0.8, _z), 1.5, nFlags, 0, 32) or {}
    for _, nEnt in ipairs(tHits) do
      local bOk, sName = pcall(function()
        return placement:GetPartResourceName(puppets:EntityIDToPlacementID(nEnt))
      end)
      if bOk and type(sName) == "string" and string.lower(sName) == string.lower(c_sDoorPart) then
        return nEnt
      end
    end
    return nil
  end
  local DoorDiff = function(_d)
    local p = WorldPos(_d.nId)
    local nYaw = Yaw(_d.nId)
    if p == nil or nYaw == nil then
      return nil
    end
    local dx, dz = p.x - _d.p0.x, p.z - _d.p0.z
    return math.sqrt(dx * dx + dz * dz), math.abs(p.y - _d.p0.y), math.deg(YawDelta(nYaw, _d.nYaw0)), p
  end
  local DoorHidden = function(_d)
    local tRec = require("PZ2Coop.Actions").GetDoorRecord(_d.nId)
    return tRec ~= nil and tRec.bHiddenFallback == true
  end
  local ToggleDoor = function(_d)
    return require("PZ2Coop.Actions").TriggerInteraction({kind = "door", nEntityID = _d.nId,
      x = _d.p0.x, y = _d.p0.y, z = _d.p0.z, yaw = _d.nYaw0, sStyle = "swing",
      nHalfW = 0.75, nHalfDepth = 0.65, nMaxY = 2.45, nHingeOffset = 0.52})
  end
  local RemoveDoor = function(_d)
    require("PZ2Coop.BuildSync").OnPacket({nType = 0x21, tData = {k = "p", n = c_sDoorPart, h = 0, r = 250,
      x = math.floor(_d.x * 100 + 0.5), y = math.floor(_d.y * 100 + 0.5), z = math.floor(_d.z * 100 + 0.5)}})
  end

  local StepDoor = function()
    s.au = s.au or {}
    local d = s.au.door
    if d == nil then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local x, z = vCam:GetX() + 3.0, vCam:GetZ()
      local y = RaycastGroundY(x, z, vCam:GetY())
      d = {x = x, y = y, z = z, sPhase = "placing", t = 0}
      s.au.door = d
      require("PZ2Coop.BuildSync").OnPacket({nType = 0x20, tData = {k = "p", n = c_sDoorPart,
        x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5), z = math.floor(z * 100 + 0.5), yaw = 0}})
      return
    end
    if d.sPhase == "placing" then
      d.nId = FindDoor(d.x, d.y, d.z)
      if d.nId ~= nil then
        d.p0, d.nYaw0 = WorldPos(d.nId), Yaw(d.nId)
        d.bToggled = ToggleDoor(d)
        d.sPhase, d.t = "opening", s.nStageTime
      elseif s.nStageTime >= 15.0 then
        Record("door_open_pose", false, c_sDoorPart .. " never placed at " .. Fmt(d))
        d.sPhase = "done"
      end
      return
    end
    if d.sPhase == "opening" and s.nStageTime - d.t >= 1.2 then
      local nMove, nDy, nDeg, p = DoorDiff(d)
      local bOk = d.bToggled == true and nMove ~= nil and nMove <= 1.0 and nDy <= 0.05 and math.abs(nDeg - 90) <= 15 and
        not DoorHidden(d)
      Record("door_open_pose", bOk, string.format("toggled=%s move=%s dy=%s yawDelta=%s hidden=%s p0=%s now=%s",
        tostring(d.bToggled), tostring(nMove), tostring(nDy), tostring(nDeg), tostring(DoorHidden(d)), Fmt(d.p0), Fmt(p)))
      d.bToggled = ToggleDoor(d)
      d.sPhase, d.t = "closing", s.nStageTime
      return
    end
    if d.sPhase == "closing" and s.nStageTime - d.t >= 1.2 then
      local nMove, nDy, nDeg, p = DoorDiff(d)
      local bOk = d.bToggled == true and nMove ~= nil and nMove <= 0.02 and nDy <= 0.02 and nDeg <= 1.0 and
        not DoorHidden(d)
      Record("door_close_pose", bOk, string.format("toggled=%s move=%s dy=%s yawDelta=%s hidden=%s p0=%s now=%s",
        tostring(d.bToggled), tostring(nMove), tostring(nDy), tostring(nDeg), tostring(DoorHidden(d)), Fmt(d.p0), Fmt(p)))
      d.sPhase = "done"
      return
    end
    if d.sPhase == "done" then
      RemoveDoor(d)
      SetStage("au_fac_door")
    end
  end

  -- Facility door (Staff Room "Door" part): opens on its hinge through motion graph GateState, has no physics
  -- collider, so the mod's closed-door slab must stop a walking sweep until it is opened.
  local c_sFacPart = "FAC_Staff_StaffCentre_Small"
  local FacGate = function(_n, _sStream)
    local bOk, v = pcall(function()
      local mg = api.world.GetWorldAPIs().motiongraph
      return mg:GetDataStreamValue(_n, _sStream, "Gate")
    end)
    return bOk and v or nil
  end
  -- Walks the eye-height sweep from 1.2 m in front of the door to 1.2 m behind it; returns how far past the door
  -- plane it got (negative = stopped on the start side).
  local SweepThroughDoor = function(_d)
    local V = require("Vector3")
    local fx, fz = -_d.rz, _d.rx
    local nY = _d.gy + 1.55
    local p = api.physics
    local nFlags = (p.Flag_Building or 0) | (p.Flag_Scenery or 0) | (p.Flag_FirstPersonObstruction or 0) |
      (p.Flag_Landscape or 0)
    local bOk, vRes = pcall(require("Components.Cameras.WalkingCamera").SweepAndSlide,
      api.entity.FindEntityByName("MainPhysicsWorld"), V:new(_d.gx + fx * 1.2, nY, _d.gz + fz * 1.2),
      V:new(_d.gx - fx * 1.2, nY, _d.gz - fz * 1.2), nFlags, 0.15, 4)
    if not bOk or vRes == nil then
      return nil
    end
    return -((vRes:GetX() - _d.gx) * fx + (vRes:GetZ() - _d.gz) * fz)
  end
  local FacRemove = function(_f)
    require("PZ2Coop.BuildSync").OnPacket({nType = 0x21, tData = {k = "p", n = c_sFacPart, h = 0, r = 600,
      x = math.floor(_f.x * 100 + 0.5), y = math.floor(_f.y * 100 + 0.5), z = math.floor(_f.z * 100 + 0.5)}})
  end
  local FacToggle = function(_f)
    return require("PZ2Coop.Actions").TriggerInteraction({kind = "door", sStyle = "facility", nEntityID = _f.d.nEntityID,
      x = _f.d.gx, y = _f.d.gy, z = _f.d.gz})
  end

  -- Nearest level ground to (x, z) with no facility, building, scenery or habitat boundary within 6 m (the building is about 7 m deep).
  local ClearSpot = function(_x, _z, _nFallbackY)
    local sp = api.world.GetWorldAPIs().spatial
    local V = require("Vector3")
    local nFlags = 0
    for _, sFlag in ipairs({"Flag_Facility", "Flag_Building", "Flag_Scenery", "Flag_NonStaticScenery", "Flag_HabitatBoundary"}) do
      nFlags = nFlags | (sp[sFlag] or 0)
    end
    for nRing = 0, 40 do
      for i = 0, nRing == 0 and 0 or 31 do
        local a = i * math.pi / 16
        local x, z = _x + math.cos(a) * nRing * 4, _z + math.sin(a) * nRing * 4
        local y = RaycastGroundY(x, z, _nFallbackY)
        local tHits = sp:SphereQuery(V:new(x, y + 1.0, z), 6.0, nFlags, 0, 1) or {}
        local bLevel = true
        for j = 0, 7 do
          local nY = RaycastGroundY(x + math.cos(j * math.pi / 4) * 5, z + math.sin(j * math.pi / 4) * 5, -1000)
          bLevel = bLevel and math.abs(nY - y) < 0.5
        end
        if #tHits == 0 and bLevel then
          return x, z
        end
      end
    end
    return nil
  end
  local c_nDoorWaitS = 3.0 -- live: GateOpen turns 1 between 1.50 and 1.75 s after the toggle

  local StepFacDoor = function()
    local f = s.au.fac
    if f == nil then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local x, z = ClearSpot(vCam:GetX() - 10.0, vCam:GetZ(), vCam:GetY())
      if x == nil then
        Record("fac_door_open", false, "no clear level ground for " .. c_sFacPart .. " within 160 m of the camera")
        SetStage("au_vine")
        return
      end
      local y = RaycastGroundY(x, z, vCam:GetY()) + 1.98 -- facility origin sits 1.98 m above its door / floor
      f = {x = x, y = y, z = z, sPhase = "placing"}
      s.au.fac = f
      require("PZ2Coop.BuildSync").OnPacket({nType = 0x20, tData = {k = "p", n = c_sFacPart,
        x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5), z = math.floor(z * 100 + 0.5), yaw = 0}})
      return
    end
    if f.sPhase == "placing" then
      if s.nStageTime >= 2.0 then
        local tNear = require("PZ2Coop.Actions").FacilityDoorsNear(f.x, f.y - 1.98, f.z, 6.0)
        f.d = tNear[1]
        if f.d ~= nil then
          f.nClosedPast = SweepThroughDoor(f.d)
          f.bToggled = FacToggle(f)
          f.sPhase, f.t = "opening", s.nStageTime
        elseif s.nStageTime >= 15.0 then
          Record("fac_door_open", false, c_sFacPart .. " door never indexed near " .. Fmt(f))
          f.sPhase = "done"
        end
      end
      return
    end
    if f.sPhase == "opening" then
      local nOpen, nPast = FacGate(f.d.nEntityID, "GateOpen"), SweepThroughDoor(f.d)
      if not (nOpen == 1 and nPast ~= nil and nPast > 0.5) and s.nStageTime - f.t < c_nDoorWaitS then
        return
      end
      Record("fac_door_closed_blocks", f.nClosedPast ~= nil and f.nClosedPast < 0,
        string.format("closed sweep past door plane=%s m (want < 0) door=%s", tostring(f.nClosedPast), Fmt({x = f.d.gx, y = f.d.gy, z = f.d.gz})))
      Record("fac_door_open", f.bToggled == true and nOpen == 1 and nPast ~= nil and nPast > 0.5,
        string.format("toggled=%s GateOpen=%s open sweep past door plane=%s m (want > 0.5) t=%.2fs", tostring(f.bToggled), tostring(nOpen), tostring(nPast), s.nStageTime - f.t))
      f.bToggled = FacToggle(f)
      f.sPhase, f.t = "closing", s.nStageTime
      return
    end
    if f.sPhase == "closing" then
      local nClosed, nPast = FacGate(f.d.nEntityID, "GateClosed"), SweepThroughDoor(f.d)
      if not (nClosed == 1 and nPast ~= nil and nPast < 0) and s.nStageTime - f.t < c_nDoorWaitS then
        return
      end
      Record("fac_door_close", f.bToggled == true and nClosed == 1 and nPast ~= nil and nPast < 0,
        string.format("toggled=%s GateClosed=%s sweep past door plane=%s m (want < 0) t=%.2fs", tostring(f.bToggled), tostring(nClosed), tostring(nPast), s.nStageTime - f.t))
      f.sPhase = "done"
      return
    end
    if f.sPhase == "done" then
      FacRemove(f)
      SetStage("au_vine")
    end
  end

  -- Ivy and vines (Tree_trunk / Tree_branch bodies in the vanilla walking flags) must not stop the walking sweep.
  local c_tVineParts = {"Climber_Ivy_Common_Bush_2x2m", "Climber_Liana_8m_01"}
  local VinePacket = function(_nType, _v, _bRemove)
    require("PZ2Coop.BuildSync").OnPacket({nType = _nType, tData = {k = "p", n = _v.n, yaw = 0, h = _bRemove and 0 or nil,
      r = _bRemove and 250 or nil, x = math.floor(_v.x * 100 + 0.5), y = math.floor(_v.y * 100 + 0.5),
      z = math.floor(_v.z * 100 + 0.5)}})
  end
  -- Returns (lines whose raw physics sweep hits the vine, how many of those the walking sweep does not cross).
  local ScanVine = function(_v)
    local V = require("Vector3")
    local WalkingCamera = require("Components.Cameras.WalkingCamera")
    local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
    local nFlags = WalkingCamera.GetCollisionFlags(true)
    local tWorld = api.world.GetWorldAPIs()
    local nHit, nStopped = 0, 0
    for _, d in ipairs({{1, 0}, {0, 1}}) do
      for i = -4, 4 do
        local ox, oz = _v.x + d[2] * i * 0.3, _v.z + d[1] * i * 0.3
        local bVine = false
        for _, nUp in ipairs({1.55, 1.05, 0.65, 0.30}) do
          for _, tRes in ipairs(api.physics.SphereSweep(nPhys, V:new(ox - d[1] * 2.5, _v.y + nUp, oz - d[2] * 2.5),
            V:new(ox + d[1] * 2.5, _v.y + nUp, oz + d[2] * 2.5), 0.16, nFlags, 8) or {}) do
            local bOk, sName = pcall(function()
              return tWorld.placement:GetPartResourceName(tWorld.scenery_puppets:EntityIDToPlacementID(tRes.nEntityID))
            end)
            bVine = bVine or (bOk and type(sName) == "string" and string.lower(sName) == string.lower(_v.n))
          end
        end
        if bVine then
          nHit = nHit + 1
          local vRes = WalkingCamera.SweepAndSlide(nPhys, V:new(ox - d[1] * 2.5, _v.y + 1.55, oz - d[2] * 2.5),
            V:new(ox + d[1] * 2.5, _v.y + 1.55, oz + d[2] * 2.5), nFlags, 0.15, 4)
          local nPast = (vRes:GetX() - ox) * d[1] + (vRes:GetZ() - oz) * d[2]
          if nPast < 2.45 then
            nStopped = nStopped + 1
          end
        end
      end
    end
    return nHit, nStopped
  end

  local StepVine = function()
    if s.au.vines == nil then
      s.au.vines = {}
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      for i, sName in ipairs(c_tVineParts) do
        -- 30 m up, so nothing but the vine can stop the sweep
        local v = {n = sName, x = vCam:GetX() + 6.0 + i * 8.0, y = vCam:GetY() + 30.0, z = vCam:GetZ()}
        s.au.vines[i] = v
        VinePacket(0x20, v)
      end
      return
    end
    if s.nStageTime < 3.0 then
      return
    end
    local bAllHit = true
    for _, v in ipairs(s.au.vines) do
      v.nHit, v.nStopped = ScanVine(v)
      bAllHit = bAllHit and v.nHit > 0
    end
    if not bAllHit and s.nStageTime < 15.0 then
      return
    end
    for _, v in ipairs(s.au.vines) do
      Record("vine_walk_through", v.nHit > 0 and v.nStopped == 0, string.format(
        "%s lines touching it=%d (want > 0) stopped=%d (want 0) at %s", v.n, v.nHit, v.nStopped, Fmt(v)))
      VinePacket(0x21, v, true)
    end
    SetStage("au_step")
  end

  -- FEAT-01: PL_Primitive_Cube_50 (0.95 m) sunk into the terrain to 0.45 / 0.65 / 0.85 m ledges. Walk the live
  -- wrapped SweepAndSlide onto each as vanilla AdvanceWalkingWASD feeds it: step height 0.32 m must stop at the
  -- face, 1.00 m must climb on top.
  local c_sStepPart = "PL_Primitive_Cube_50"
  local GroundY = function(_x, _z, _nFrom)
    local V = require("Vector3")
    local tWorld = api.world.GetWorldAPIs()
    local v = require("Components.Cameras.CameraUtils").FocusRaycast(tWorld, tWorld.CameraModeManager:GetVoxelTerrainID(),
      V:new(_x, _nFrom, _z), V:new(0, -1, 0), true, true, true)
    return v and v:GetY() or nil
  end
  -- Nearest x, z to the wanted one with a bare, level run-up (3 m before to 1 m past the obstacle), 5 m clear of the
  -- spots in _tUsed (it is added there). The test zoo differs per PC; a slope there changes the obstacle's height.
  local LevelSpot = function(_x, _z, _tUsed)
    local IsLevel = function(_nX, _nZ)
      local nLow, nHigh = math.huge, -math.huge
      for i = 0, 8 do
        local x = _nX - 3.0 + i * 0.5
        local nTerrain = RaycastGroundY(x, _nZ)
        local g = GroundY(x, _nZ, nTerrain + 2.0)
        if g == nil or math.abs(g - nTerrain) > 0.02 then
          return false
        end
        nLow, nHigh = math.min(nLow, g), math.max(nHigh, g)
        if nHigh - nLow > 0.03 then
          return false
        end
      end
      return true
    end
    for r = 0, 40 do
      for i = -r, r do
        for k = -r, r, (math.abs(i) == r or r == 0) and 1 or 2 * r do
          local x, z = _x + i * 3.0, _z + k * 3.0
          local bFree = true
          for _, u in ipairs(_tUsed) do
            bFree = bFree and (math.abs(u.x - x) >= 5.0 or math.abs(u.z - z) >= 5.0)
          end
          if bFree and IsLevel(x, z) then
            _tUsed[#_tUsed + 1] = {x = x, z = z}
            return x, z
          end
        end
      end
    end
    Log("no level ground for an obstacle within 120 m")
    _tUsed[#_tUsed + 1] = {x = _x, z = _z}
    return _x, _z
  end
  -- Highest climb (m above the start ground) reached walking 2 m/s at 60 fps for 2 s along +X from 1.5 m before c.
  local WalkOnto = function(_c, _nStepM)
    local V = require("Vector3")
    local WalkingCamera = require("Components.Cameras.WalkingCamera")
    local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
    local nFlags = WalkingCamera.GetCollisionFlags(true)
    local nWalkH = WalkingCamera.GetDefaultWalkingHeight()
    local P = Presence()
    local fnOrig = P.MaxStepUpM
    P.MaxStepUpM = function()
      return _nStepM
    end
    local x, y, z = _c.x - 1.5, _c.nLow + nWalkH, _c.z
    local nMax = 0
    local bOk, sErr = pcall(function()
      for _ = 1, 60 do
        local nx = x + 2.0 / 60.0
        local g = GroundY(nx, z, y - nWalkH + 1.55)
        local ty = (g ~= nil and math.abs(g - (y - nWalkH)) < 2.4) and (g + nWalkH) or y
        local vR = WalkingCamera.SweepAndSlide(nPhys, V:new(x, y, z), V:new(nx, ty, z), nFlags, 0.15, 4)
        x, y, z = vR:GetX(), vR:GetY(), vR:GetZ()
        nMax = math.max(nMax, y - nWalkH - _c.nLow)
      end
    end)
    P.MaxStepUpM = fnOrig
    return nMax, bOk and "" or (" err=" .. tostring(sErr))
  end

  -- Issue #24: walks 1.5 m before to 1.5 m past the middle of the zoo's rounded, railed path corners, out of and onto the
  -- deck. The body must reach the drawn (rounded) railing and never come closer than half a body to it.
  local CheckCurvedRail = function()
    local V = require("Vector3")
    local WalkingCamera = require("Components.Cameras.WalkingCamera")
    local tWorld, P = api.world.GetWorldAPIs(), Presence()
    local sp, vol = tWorld.spatial, tWorld.volumes
    local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
    local tHits = sp:CylinderQuery(V:new(vCam:GetX(), -500, vCam:GetZ()), V:new(vCam:GetX(), 1500, vCam:GetZ()), 1500,
      sp.Flag_Path, 0, 4000)
    local nPhys, nFlags = api.entity.FindEntityByName("MainPhysicsWorld"), WalkingCamera.GetCollisionFlags(true)
    local nWalkH = WalkingCamera.GetDefaultWalkingHeight()
    local tSeen, nTried, nGood, sBad, sGood = {}, 0, 0, "", ""
    -- Walks along (ux, uz) through the arc's middle; returns the nearest the body came to the arc (points _nA.._nB).
    local Walk = function(_tPts, _nA, _nB, mx, y, mz, ux, uz)
      local x, z = mx - ux * 1.5, mz - uz * 1.5
      local nMin = math.huge
      for _ = 1, 60 do
        local v = WalkingCamera.SweepAndSlide(nPhys, V:new(x, y + nWalkH, z), V:new(x + ux * 0.05, y + nWalkH, z + uz * 0.05),
          nFlags, 0.15, 4)
        x, z = v:GetX(), v:GetZ()
        for k = _nA, _nB - 1 do
          local a, b = _tPts[k], _tPts[k + 1]
          local dx, dz = b[1] - a[1], b[3] - a[3]
          local u = math.max(0, math.min(1, ((x - a[1]) * dx + (z - a[3]) * dz) / math.max(dx * dx + dz * dz, 1e-9)))
          nMin = math.min(nMin, math.sqrt((x - a[1] - dx * u) ^ 2 + (z - a[3] - dz * u) ^ 2))
        end
      end
      return nMin
    end
    for _, nEnt in ipairs(tHits) do
      local nVol = vol:GetVolumeIDFromEntityID(nEnt)
      if nVol ~= nil and not tSeen[nVol] and nTried < 60 then
        tSeen[nVol] = true
        local tOut = vol:GetVolumeOutline(nVol) or {}
        local tPts = P.RailEdgePoints(tOut)
        for i, p in ipairs(tOut) do
          local r = p.nRadius or 0
          if r >= 2.0 and nTried < 60 then
            -- The arc's middle point: the polyline point nearest the corner.
            local cx, cy, cz = p.vPos:GetX(), p.vPos:GetY(), p.vPos:GetZ()
            local tM, nBest = nil, math.huge
            for k, q in ipairs(tPts) do
              local d = (q[1] - cx) ^ 2 + (q[3] - cz) ^ 2
              if q[5] ~= nil and d < nBest then
                tM, nBest = {k = k, q = q}, d
              end
            end
            local q = tM ~= nil and tM.q or nil
            local nOff = math.sqrt(nBest)
            local bRail = q ~= nil and type(q[4]) == "string" and q[4] ~= "" and q[4] ~= "DUMMY"
            local nA, nB = tM ~= nil and tM.k or 1, tM ~= nil and tM.k or 1
            if bRail then
              while nA > 1 and tPts[nA - 1][5] ~= nil do nA = nA - 1 end
              while tPts[nB][5] ~= nil and tPts[nB + 1] ~= nil do nB = nB + 1 end
              -- Both legs need a closed railing: where one is a join to the next path chunk, walking through is right.
              for k = nA, nB - 1 do
                local sR = tPts[k][4]
                bRail = bRail and type(sR) == "string" and sR ~= "" and sR ~= "DUMMY" and
                  not P.IsRailingOpenAt({[8] = tPts[k][5]}, 0, 0, 0, 0, 0)
              end
            end
            if bRail and nOff > 0.6 and nOff < 3.0 then
              nTried = nTried + 1
              local ux, uz = (cx - q[1]) / nOff, (cz - q[3]) / nOff
              local nOut = Walk(tPts, nA, nB, q[1], q[2], q[3], ux, uz)
              local nIn = Walk(tPts, nA, nB, q[1], q[2], q[3], -ux, -uz)
              local sAt = string.format("(%.1f,%.1f,%.1f) corner->arc=%.2f nearest walking to the corner=%.2f from it=%.2f",
                q[1], q[2], q[3], nOff, nOut, nIn)
              if nOut < 0.30 or nIn < 0.30 then
                sBad = sBad == "" and sAt or sBad -- through (or into) the drawn railing
              elseif nOut < 0.45 and nIn < 0.45 then
                nGood = nGood + 1
                sGood = sGood == "" and sAt or sGood
              end -- else: something else on the way stopped the body first; proves nothing
            end
          end
        end
      end
    end
    if nTried == 0 then
      Log("curved_railing_blocks not checked: this zoo has no closed railing on a rounded path corner")
      return
    end
    Record("curved_railing_blocks", sBad == "" and nGood >= 1, string.format(
      "corners=%d stopped at the drawn railing from both sides=%d, first %s | first walked through: %s", nTried, nGood, sGood,
      sBad == "" and "none" or sBad))
  end
  local StepStep = function()
    if s.au.steps == nil then
      s.au.steps = {}
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local tUsed = {}
      for i, nTall in ipairs({0.45, 0.65, 0.85}) do
        local c = {n = c_sStepPart, nTall = nTall}
        c.x, c.z = LevelSpot(vCam:GetX() + 2.0 + i * 6.0, vCam:GetZ() + 6.0, tUsed)
        c.nLow = RaycastGroundY(c.x - 1.5, c.z, vCam:GetY())
        c.y = c.nLow - (0.95 - nTall)
        s.au.steps[i] = c
        VinePacket(0x20, c)
      end
      return
    end
    if s.nStageTime < 3.0 then
      return
    end
    local bAll = true
    for _, c in ipairs(s.au.steps) do
      c.nRise = (GroundY(c.x, c.z, c.nLow + 2.0) or c.nLow) - c.nLow
      bAll = bAll and c.nRise > 0.30
    end
    if not bAll and s.nStageTime < 15.0 then
      return
    end
    for _, c in ipairs(s.au.steps) do
      local nLo, sE1 = WalkOnto(c, 0.32)
      local nHi, sE2 = WalkOnto(c, 1.00)
      Record("step_height_climbs_ledge", c.nRise > 0.40 and nLo < 0.05 and math.abs(nHi - c.nRise) < 0.05, string.format(
        "ledge=%.2f m climbed at 0.32 m=%.2f (want 0) at 1.00 m=%.2f (want %.2f) at %s%s%s", c.nRise, nLo, nHi, c.nRise,
        Fmt(c), sE1, sE2))
      VinePacket(0x21, c, true)
    end
    CheckCurvedRail()
    SetStage("au_jump")
  end

  -- FEAT-03: jump on foot. A standing jump (height, airtime, clip, friend's copy), then the real vanilla walking code
  -- is driven with the forward key held: onto a 0.65 m ledge, at a 0.92 m one (higher than the jump: must block), and
  -- at a 2.5 m habitat wall with 25 % gravity (jump about 3 m high: the wall must still block).
  local HoldForward = function(_bOn)
    local inp = api.world.GetWorldAPIs().InputManager
    local j = s.au.jump
    if _bOn and j.fnKeyDown == nil then
      local fnOld = inp.GetKeyDown
      j.fnKeyDown = fnOld
      inp.GetKeyDown = function(self, _sKey, ...)
        if _sKey == "GameCamera_Forward" then
          return true
        end
        return fnOld(self, _sKey, ...)
      end
    elseif not _bOn and j.fnKeyDown ~= nil then
      inp.GetKeyDown = j.fnKeyDown
      j.fnKeyDown = nil
    end
  end
  local StepJump = function()
    s.au = s.au or {}
    local j, P = s.au.jump, Presence()
    local tPose, tOwn = P.GetOwnPose(), P.GetOwnBody()
    local nOff = P.GetJumpOffset()
    if j == nil then
      if s.nStageTime < 3.0 then
        return -- the ledges of the step case before this one are still being removed and would count as ground
      end
      local v = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local x, z = v:GetX() + 8.0, v:GetZ() + 6.0
      j = {sPhase = "build", t = s.nStageTime, nPeak = 0, nFriend = 0}
      -- The tester's own saved settings must not decide the result (a 1.00 m step height walks up both ledges).
      local Bridge = require("PZ2Coop.Bridge")
      local tPrefs = Bridge.GetPrefs()
      j.nStep0, j.nGrav0 = tPrefs.step_height, tPrefs.jump_gravity
      tPrefs.step_height, tPrefs.jump_gravity = 32, 100
      -- Obstacle heights count from the highest ground on the run-up (the walking camera's own probe).
      local RunUpY = function(_x, _z)
        local nMax = -math.huge
        for i = 0, 8 do
          nMax = math.max(nMax, GroundY(_x - 2.5 + i * 0.25, _z, v:GetY()) or -math.huge)
        end
        return nMax > -math.huge and nMax or v:GetY() - 1.55
      end
      s.au.jump = j
      -- Kept free: the 6 m fence and the run with nothing built.
      local tUsed = {{x = x, z = z + 13.0}, {x = x, z = z + 16.0}, {x = x, z = z + 19.0}, {x = x, z = z - 7.0}}
      for i, nTall in ipairs({0.65, 0.92}) do
        local c = {n = c_sStepPart, nTall = nTall}
        c.x, c.z = LevelSpot(x, z + (i - 1) * 7.0, tUsed)
        c.nLow = RunUpY(c.x, c.z)
        c.y = c.nLow - (0.95 - nTall)
        j[i] = c
        VinePacket(0x20, c)
      end
      local f = {x = x, z = z + 16.0}
      f.nLow = RunUpY(f.x, f.z)
      local p1 = H.MakePost(f.x, RaycastGroundY(f.x, f.z - 3, v:GetY()), f.z - 3, 0, 1, "Brick_Red", 2.5)
      local p2 = H.MakePost(f.x, RaycastGroundY(f.x, f.z + 3, v:GetY()), f.z + 3, 0, 1, "Brick_Red", 2.5)
      f.tBox = {x0 = math.floor((f.x - 2) * 100), y0 = math.floor((f.nLow - 5) * 100), z0 = math.floor((f.z - 5) * 100),
        x1 = math.floor((f.x + 2) * 100), y1 = math.floor((f.nLow + 8) * 100), z1 = math.floor((f.z + 5) * 100)}
      local t = {k = "fence", mode = "pieces", n = 3, posts = H.Arr(p1, p2), panels = H.Arr(H.MakePanel(1, 2, p1, p2, "Brick_Red"))}
      for k, n in pairs(f.tBox) do
        t[k] = n
      end
      require("PZ2Coop.RegionSync").OnPacket({nType = 0x22, tData = t})
      j[3] = f
      j[4] = {x = x, z = z - 7.0, nLow = RunUpY(x, z - 7.0)} -- nothing built: jump and land while running
      return
    end
    local nT = s.nStageTime - j.t
    local Phase = function(_sPhase)
      j.sPhase, j.t = _sPhase, s.nStageTime
    end
    local Finish = function()
      HoldForward(false)
      local Bridge = require("PZ2Coop.Bridge")
      local tPrefs = Bridge.GetPrefs()
      tPrefs.step_height, tPrefs.jump_gravity = j.nStep0, j.nGrav0
      for i = 1, 2 do
        VinePacket(0x21, j[i], true)
      end
      local t = {k = "fence", n = 0}
      for k, n in pairs(j[3].tBox) do
        t[k] = n
      end
      require("PZ2Coop.RegionSync").OnPacket({nType = 0x22, tData = t})
      SetStage("au_hat_inject")
    end
    if tPose == nil then
      if nT > 15.0 then
        Record("jump_rises_and_lands", false, "no own pose in phase " .. j.sPhase)
        Finish()
      end
      return
    end
    if j.sPhase == "build" then
      if nT >= 5.0 and tOwn ~= nil and tOwn.nAvatar ~= nil then
        P.TeleportToPoint(j[1].x - 2.5, j[1].nLow, j[1].z, math.pi / 2)
        Phase("stand")
      elseif nT > 20.0 then
        Record("jump_rises_and_lands", false, "own avatar never built")
        Finish()
      end
    elseif j.sPhase == "stand" and nT >= 2.0 then
      j.nFeet = tPose.y
      local _, nNeck, _, bLive = require("PZ2Coop.Avatar").GetLocalNeckPivot(tOwn.tAnim, tOwn.nAvatar)
      j.nNeck0, j.bNeckLive = nNeck, bLive
      j.nLandDrop, j.nSnap, j.tTrace = 0, 0, {}
      j.nFrames = 0
      P.RequestJump()
      Phase("air")
    elseif j.sPhase == "air" then
      j.nPeak = math.max(j.nPeak, nOff)
      -- Neck height over the avatar root: the only live reading of the drawn pose. The largest change in one frame shows
      -- a blend that snaps.
      local _, nNeck = require("PZ2Coop.Avatar").GetLocalNeckPivot(tOwn.tAnim, tOwn.nAvatar)
      local nDrop = j.nNeck0 - nNeck
      if j.nPrevDrop ~= nil and nT < 1.3 then
        j.nSnap = math.max(j.nSnap, math.abs(nDrop - j.nPrevDrop))
      end
      j.nPrevDrop = nDrop
      if nT - (j.nTraceAt or -1) >= 0.045 and nT < 1.35 then
        j.nTraceAt = nT
        j.tTrace[#j.tTrace + 1] = string.format("%.2f:%.2f", nT, nDrop)
      end
      if j.nAirFrom == nil and nOff == 0 then
        j.nFrames = j.nFrames + 1 -- frames without lift since the request (this stage may run before the camera)
      elseif j.nAirFrom ~= nil and nOff == 0 then
        j.nTouch = j.nTouch or nT
        if nDrop > j.nLandDrop then
          j.nLandDrop = nDrop
        end
        if nDrop >= 0.05 then
          j.nBendAt = j.nBendAt or (nT - j.nTouch)
        end
        if j.nUpAt ~= nil then
          j.nAgain = math.max(j.nAgain or 0, nDrop)
        elseif nT - j.nTouch > 0.12 and nDrop < 0.04 then
          j.nUpAt = nT - j.nTouch
        end
      end
      local tF = P.GetFriendPose()
      local tFB = P.GetFriendBody()
      if tFB ~= nil and tFB.tAnim ~= nil and tFB.tAnim.sJumpPose == "crouch" then
        j.sFriendClip = tFB.tAnim.sClip
        j.bFriendLand = j.bFriendLand or (j.nTouch ~= nil)
      end
      j.nFriend = math.max(j.nFriend, tF ~= nil and tF.j or 0)
      if nOff > 0 then
        j.nAirFrom = j.nAirFrom or s.nStageTime
        j.nAirTo = s.nStageTime
        if nOff > 0.5 then
          local vB = WorldPos(tOwn.nAvatar)
          j.nBody = math.max(j.nBody or 0, vB ~= nil and vB.y - tPose.y or 0)
          j.sClip = tOwn.tAnim.sClip
          local bOk, bPlay = pcall(api.animationcontrol.IsRequestedBaseAnimationPlayingNow, tOwn.nAvatar)
          j.bPlaying = j.bPlaying or (bOk and bPlay == true)
        end
      end
      if nT >= 1.5 then
        local nAir = (j.nAirTo or 0) - (j.nAirFrom or 0)
        Record("jump_rises_and_lands", j.nPeak > 0.70 and j.nPeak < 0.80 and nAir > 0.48 and nAir < 0.64 and nOff == 0 and
          (j.nBody or 0) > 0.6 and j.nFriend > 0.4 and math.abs(tPose.y - j.nFeet) < 0.05, string.format(
          "peak=%.2f m (want 0.78) air=%.2f s (want 0.56) body=%.2f friend=%.2f m landed=%s feet %.2f -> %.2f",
          j.nPeak, nAir, j.nBody or 0, j.nFriend, tostring(nOff == 0), j.nFeet, tPose.y))
        Record("jump_clip_plays", j.sClip ~= nil and string.find(j.sClip, "$PZ2CoopJump", 1, true) ~= nil and
          j.bPlaying == true and tOwn.tAnim.sOverrideSuffix == nil, string.format("clip=%s playing=%s after landing=%s",
          tostring(j.sClip), tostring(j.bPlaying), tostring(tOwn.tAnim.sClip)))
        Record("jump_takeoff_instant", j.nAirFrom ~= nil and j.nFrames <= 1, string.format(
          "%d frame(s) without lift after the request (want <= 1)", j.nFrames))
        Record("jump_land_reacts", j.bNeckLive == true and j.nLandDrop >= 0.15 and (j.nBendAt or 9) <= 0.08 and j.nUpAt ~= nil and j.nUpAt <= 0.6 and (j.nAgain or 0) < 0.08 and j.nSnap <= 0.15 and
          j.bFriendLand == true, string.format(
          "neck drop=%.2f m (want >= 0.15) from %.2f s (want <= 0.08) second dip=%.2f m (want < 0.08) standing again after %s s (want <= 0.6) biggest change in one frame=%.2f m (want <= 0.15) friend=%s",
          j.nLandDrop, j.nBendAt or -1, j.nAgain or 0, j.nUpAt and string.format("%.2f", j.nUpAt) or "never", j.nSnap, tostring(j.bFriendLand == true)))
        Log("jump neck drop trace (s:m) " .. table.concat(j.tTrace, " "))
        j.i = 0
        Phase("next")
      end
    elseif j.sPhase == "next" then
      j.i = j.i + 1
      local c = j[j.i]
      if c == nil then
        return Finish()
      end
      require("PZ2Coop.Bridge").GetPrefs().jump_gravity = j.i == 3 and 25 or 100
      c.nEdge = c.x - (j.i == 3 and 0 or 0.475)
      c.nTop, c.nFar, c.nPeak = 0, -99, 0
      P.TeleportToPoint(c.x - 2.5, c.nLow, c.z, math.pi / 2)
      Phase("settle")
    elseif j.sPhase == "settle" and nT >= 2.0 then
      local c = j[j.i]
      c.nRise = (GroundY(c.x, c.z, c.nLow + 2.0) or c.nLow) - c.nLow
      local bOk, sErr = pcall(HoldForward, true)
      c.sKeyErr = not bOk and tostring(sErr) or nil
      Phase("run")
    elseif j.sPhase == "run" then
      local c = j[j.i]
      if not c.bJumped and tPose.x >= c.nEdge - 0.80 then
        c.bJumped, c.nTakeoff = true, tPose.y - c.nLow
        P.RequestJump()
      end
      c.nTop, c.nFar = math.max(c.nTop, tPose.y - c.nLow), math.max(c.nFar, tPose.x - c.nEdge)
      c.nPeak = math.max(c.nPeak, nOff)
      if j.i == 4 then
        -- Running on after the landing: the body must not crouch, neither at touchdown nor late (a rubberband).
        local _, nNeck = require("PZ2Coop.Avatar").GetLocalNeckPivot(tOwn.tAnim, tOwn.nAvatar)
        if not c.bJumped and nT > 0.4 then
          c.nNeckLow = math.min(c.nNeckLow or nNeck, nNeck)
        elseif c.nPeak > 0.3 and nOff == 0 then
          c.nTouch = c.nTouch or nT
          if c.nBackAt == nil and tOwn.tAnim.sOverrideSuffix == nil then
            c.nBackAt, c.sBackClip = nT - c.nTouch, tOwn.tAnim.sClip
          end
          if nT - c.nTouch <= 0.6 and (c.nNeckLow or 0) - nNeck > (c.nDip or -9) then
            c.nDip, c.nDipAt = (c.nNeckLow or 0) - nNeck, nT - c.nTouch
          elseif nT - c.nTouch > 0.6 then
            HoldForward(false)
          end
        end
      end
      -- The step onto the obstacle: ground before and after it, and the jump height just before it.
      local nFeet = tPose.y - c.nLow
      if c.nPrevFeet ~= nil and nFeet - c.nPrevFeet > (c.nClimb or 0.15) then
        c.nClimb, c.nClimbFrom, c.nClimbOff = nFeet - c.nPrevFeet, c.nPrevFeet, c.nPrevOff
      end
      c.nPrevFeet, c.nPrevOff = nFeet, nOff
      if j.i ~= 4 and tPose.x >= c.x + (j.i == 3 and 1.0 or 0) then
        HoldForward(false) -- on top (or through the wall)
      end
      if nT >= 5.0 then
        HoldForward(false)
        local sD = string.format("start %.2f m before the edge, jumped=%s peak=%.2f m, got %.2f m past the edge, feet rose %.2f m " ..
          "(obstacle %.2f m, takeoff ground %.2f m)%s", 2.5 - (c.x - c.nEdge), tostring(c.bJumped == true), c.nPeak, c.nFar, c.nTop, c.nRise, c.nTakeoff or 0,
          c.sKeyErr and (" key: " .. c.sKeyErr) or "")
        if c.nClimb ~= nil then
          sD = sD .. string.format(" climbed %.2f m in one frame from %.2f m at jump height %.2f m", c.nClimb, c.nClimbFrom, c.nClimbOff)
        end
        if j.i == 1 then
          Record("jump_lands_on_ledge", c.nRise > 0.5 and c.bJumped == true and (c.nTakeoff or 1) < 0.05 and
            math.abs(c.nTop - c.nRise) < 0.06 and c.nFar > 0.2, sD)
        elseif j.i == 2 then
          Record("jump_too_tall_blocks", c.nRise > 0.85 and c.bJumped == true and c.nPeak > 0.7 and c.nTop < 0.10 and c.nFar < 0, sD)
        elseif j.i == 4 then
          local sBack = c.sBackClip or "none"
          Record("jump_land_moving", c.nNeckLow ~= nil and c.nDip ~= nil and c.nDip <= 0.08 and c.nBackAt ~= nil and
            c.nBackAt <= 0.05 and (string.find(sBack, "Walk") or string.find(sBack, "Jog") or string.find(sBack, "Run")) ~= nil,
            string.format("lowest neck under the walk=%.2f m (want <= 0.08) at %.2f s after touchdown, back to %s after %s s (want <= 0.05)",
            c.nDip or -1, c.nDipAt or -1, sBack, c.nBackAt and string.format("%.2f", c.nBackAt) or "never"))
        else
          local nPosts, nPanels = H.CountFenceInBox(c.x, c.nLow, c.z, 5)
          Record("jump_blocked_by_fence", nPanels >= 1 and c.bJumped == true and c.nPeak > 2.5 and c.nFar < 0 and c.nFar > -0.8,
            sD .. string.format(" posts=%d panels=%d", nPosts, nPanels))
        end
        Phase("next")
      end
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
      if st.tSeats[i] ~= nil and st.tSeats[i].peer == 0 then
        st.tSeats[i] = nil
      end
    end
    if _nSeat ~= nil then
      st.tSeats[_nSeat] = {peer = 0, name = "Mirror"}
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
      SetStage("au_label_mux")
    end
  end

  -- BUG-06: mock vanilla WidgetType_WidgetLabel entries (as paths/barriers push) while Presence.Update runs
  -- in both name_tags="always" and name_tags="onfoot" (in Select mode). Vanilla slots 1..V must stay intact
  -- without raw ClearBillboardWidgetData wiping them, while co-op slots append at V+1..V+C.
  local StepLabelMux = function()
    s.au = s.au or {}
    local m = s.au.mux
    local Bridge = require("PZ2Coop.Bridge")
    local tPrefs = Bridge.GetPrefs and Bridge.GetPrefs() or {}
    if m == nil then
      if s.au.nVeh ~= nil then
        SetFriendSeat(nil)
      end
      pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "Select")
      local worldScript = api.world.GetScript(api.world.GetActive())
      local manager = worldScript.tEnvironment:RequireInterface("Interfaces.IUIBillboardWidgetsManager")
      local nType = api.world.GetWorldAPIs().billboardwidgets.WidgetType_WidgetLabel
      local V = require("Vector3")
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local tMock = {
        {sLabel = "[STRING_LITERAL:Value=|12.5m|]", vPos = V:new(vCam:GetX() + 2, vCam:GetY(), vCam:GetZ()), nOpacity = 0.8},
        {sLabel = "[STRING_LITERAL:Value=|45deg|]", vPos = V:new(vCam:GetX() + 4, vCam:GetY(), vCam:GetZ()), nOpacity = 0.8},
      }
      m = {
        sPhase = "wait_select",
        t = s.nStageTime,
        sOrigMode = tPrefs.name_tags,
        manager = manager,
        nType = nType,
        tMock = tMock,
        nClearsDuringAlways = 0,
        nClearsDuringOnfoot = 0,
        nClearsAfterVanillaClear = 0,
        bAlwaysOk = true,
        bOnfootOk = true,
      }
      s.au.mux = m
      return
    end
    if m.sPhase == "wait_select" then
      if s.nStageTime - m.t < 0.5 then
        return
      end
      tPrefs.name_tags = "always"
      local mux = m.manager.__pz2CoopLabelMux
      if mux ~= nil and m.fnSavedOrigClear == nil then
        m.fnSavedOrigClear = mux.fnOrigClear
        mux.fnOrigClear = function(self, _nt, _bRec)
          if m.sPhase == "always" then
            m.nClearsDuringAlways = m.nClearsDuringAlways + 1
          elseif m.sPhase == "onfoot" then
            m.nClearsDuringOnfoot = m.nClearsDuringOnfoot + 1
          elseif m.sPhase == "cleared" then
            m.nClearsAfterVanillaClear = m.nClearsAfterVanillaClear + 1
          end
          return m.fnSavedOrigClear(self, _nt, _bRec)
        end
      end
      for i, tItem in ipairs(m.tMock) do
        m.manager:SetBillboardWidgetUIInfo(m.nType, i, tItem)
      end
      m.manager:SetBillboardWidgetData(m.nType, m.tMock)
      m.sPhase, m.t = "always", s.nStageTime
      return
    end
    if m.sPhase == "always" then
      local st = Presence().GetLabelMuxState()
      local w = m.manager.tActiveWidgetObjects and m.manager.tActiveWidgetObjects[m.nType]
      if st == nil or st.nVanilla ~= 2 or st.nLastV ~= 2 or (w ~= nil and (w.nLabelCount or 0) < 2) then
        m.bAlwaysOk = false
      end
      if s.nStageTime - m.t >= 0.6 then
        m.stAlways = st
        m.nLabelCountAlways = w and w.nLabelCount or -1
        -- P1-C: vanilla fills the whole 64-label atlas; the friend's tag must keep its slot.
        local V = require("Vector3")
        local tBig = {}
        for i = 1, 64 do
          tBig[i] = {sLabel = "[STRING_LITERAL:Value=|v" .. i .. "|]", vPos = V:new(i, 0, 0), nOpacity = 0.8}
          m.manager:SetBillboardWidgetUIInfo(m.nType, i, tBig[i])
        end
        m.manager:SetBillboardWidgetData(m.nType, tBig)
        m.sPhase, m.t = "atlas", s.nStageTime
      end
      return
    end
    if m.sPhase == "atlas" then
      if s.nStageTime - m.t >= 0.4 then
        local st = Presence().GetLabelMuxState()
        local bFriend = Presence().GetLabelPos(0) ~= nil
        Record("label_atlas_keeps_player_tag", bFriend and st ~= nil and st.nLastC >= 1 and st.nLastV + st.nLastC <= 64,
          string.format("friend=%s V=%s C=%s", tostring(bFriend), tostring(st and st.nLastV), tostring(st and st.nLastC)))
        for i, tItem in ipairs(m.tMock) do
          m.manager:SetBillboardWidgetUIInfo(m.nType, i, tItem)
        end
        m.manager:SetBillboardWidgetData(m.nType, m.tMock)
        -- P2-2: the host's "hide name tags for everyone" switch (the looped-back flag stands in for the guest's).
        tPrefs.host_hide_tags = true
        m.sPhase, m.t = "hosthide", s.nStageTime
      end
      return
    end
    if m.sPhase == "hosthide" or m.sPhase == "hostshow" then
      if s.nStageTime - m.t >= 1.5 then
        local B = require("PZ2Coop.Bridge")
        local st = Presence().GetLabelMuxState()
        local bFlag = B.GetHostHideTags ~= nil and B.GetHostHideTags() == true
        local sGot = string.format("C=%s flag=%s", tostring(st and st.nLastC), tostring(bFlag))
        if m.sPhase == "hosthide" then
          m.sHide, m.bHideOk = sGot, st ~= nil and st.nLastC == 0 and bFlag
          tPrefs.host_hide_tags = false
          m.sPhase, m.t = "hostshow", s.nStageTime
        else
          Record("label_host_hide_all", m.bHideOk and st ~= nil and st.nLastC >= 1 and not bFlag,
            "local name_tags=always; host hide(" .. m.sHide .. ") host show(" .. sGot .. ")")
          -- P2-3: the host's walk speed reaches the (looped-back) guest and drives its on-foot speed.
          m.nWalk0 = tPrefs.walk_speed
          tPrefs.walk_speed = 200
          m.sPhase, m.t = "wspd", s.nStageTime
        end
      end
      return
    end
    if m.sPhase == "wspd" then
      if s.nStageTime - m.t >= 1.5 then
        local B = require("PZ2Coop.Bridge")
        local nHost = B.GetHostWalkSpeed ~= nil and B.GetHostWalkSpeed() or nil
        local nUsed = Presence().WalkSpeedPct ~= nil and Presence().WalkSpeedPct() or nil
        Record("walk_speed_from_host", nHost == 200 and nUsed == 200,
          "host walk_speed=200 received=" .. tostring(nHost) .. " applied=" .. tostring(nUsed))
        tPrefs.walk_speed = m.nWalk0
        tPrefs.name_tags = "onfoot"
        m.sPhase, m.t = "onfoot", s.nStageTime
      end
      return
    end
    if m.sPhase == "onfoot" then
      if s.nStageTime - m.t >= 0.2 then
        local st = Presence().GetLabelMuxState()
        local w = m.manager.tActiveWidgetObjects and m.manager.tActiveWidgetObjects[m.nType]
        if st == nil or st.nVanilla ~= 2 or st.nLastV ~= 2 or st.nCoop ~= 0 or not st.bActive or
          (w ~= nil and (w.nLabelCount or 0) < 2) then
          m.bOnfootOk = false
        end
        if s.nStageTime - m.t >= 0.6 then
          m.stOnfoot = st
          m.nLabelCountOnfoot = w and w.nLabelCount or -1
          m.sPhase = "cleared"
          m.manager:ClearBillboardWidgetData(m.nType, true)
          local stAfter = Presence().GetLabelMuxState()
          local mux = m.manager.__pz2CoopLabelMux
          if mux ~= nil and m.fnSavedOrigClear ~= nil then
            mux.fnOrigClear = m.fnSavedOrigClear
          end
          tPrefs.name_tags = m.sOrigMode
          local bOk = m.bAlwaysOk and m.bOnfootOk and m.nClearsDuringAlways == 0 and m.nClearsDuringOnfoot == 0 and
            m.nClearsAfterVanillaClear == 1 and stAfter ~= nil and stAfter.nVanilla == 0 and stAfter.nCoop == 0 and
            not stAfter.bActive
          Record("widget_label_mux_no_flicker", bOk, string.format(
            "always(ok=%s V=%s C=%s clears=%d nLbl=%d) onfoot(ok=%s V=%s C=%s clears=%d nLbl=%d) afterClear(V=%s C=%s active=%s clears=%d)",
            tostring(m.bAlwaysOk), tostring(m.stAlways and m.stAlways.nLastV), tostring(m.stAlways and m.stAlways.nLastC),
            m.nClearsDuringAlways, m.nLabelCountAlways or -1,
            tostring(m.bOnfootOk), tostring(m.stOnfoot and m.stOnfoot.nLastV), tostring(m.stOnfoot and m.stOnfoot.nLastC),
            m.nClearsDuringOnfoot, m.nLabelCountOnfoot or -1,
            tostring(stAfter and stAfter.nVanilla), tostring(stAfter and stAfter.nCoop),
            tostring(stAfter and stAfter.bActive), m.nClearsAfterVanillaClear))
          SetStage("au_hover_exit")
        end
      end
    end
  end

  -- Hover tooltip cleanup on WalkingCamera -> Select (free cam) exit: standing at a door in third-person explore
  -- shows the [E] Open/Close Door helper tooltip; exiting to Select must hide it and must never re-show it during
  -- TransitionOut / FirstPersonInteraction.Cleanup or afterward.
  local StepHoverExit = function()
    s.au = s.au or {}
    local h = s.au.hoverExit
    local CurMode = function()
      local bOk, sM = pcall(function()
        local BaseUIMode = require("Editors.Shared.BaseUIMode")
        return api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity())
      end)
      return bOk and sM or "?"
    end
    local RestoreHud = function(_h)
      require("PZ2Coop.Actions").SetSceneryDoorsEnabled(false)
      if _h ~= nil and _h.hud ~= nil then
        if _h.fnOrigShow ~= nil then
          _h.hud.ShowHelperTooltip = _h.fnOrigShow
          _h.fnOrigShow = nil
        end
        if _h.fnOrigHide ~= nil then
          _h.hud.HideHelperTooltip = _h.fnOrigHide
          _h.fnOrigHide = nil
        end
      end
    end
    if h == nil then
      local tw = api.world.GetWorldAPIs()
      local vCam = tw.CameraModeManager:GetPosYPRZoom()
      if CurMode() ~= "WalkingCamera" then
        if not s.au.bHoverWalkReq then
          s.au.bHoverWalkReq = true
          pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "WalkingCamera", {vStartingPos = vCam})
        end
        return
      end
      pcall(function() Presence().SetThirdPerson(true) end)
      local tOwn = Presence().GetOwnBody()
      local bx = tOwn and tOwn.x or vCam:GetX()
      local by = tOwn and tOwn.y or vCam:GetY()
      local bz = tOwn and tOwn.z or vCam:GetZ()
      local nCam = tw.camera:GetMainCameraID()
      local vF = tw.transform:CalculateWorldTransform(nCam):GetF()
      local fx, fz = vF:GetX(), vF:GetZ()
      local nLen = math.sqrt(fx * fx + fz * fz)
      if nLen > 0.01 then fx, fz = fx / nLen, fz / nLen else fx, fz = 0, 1 end
      -- Place a door 0.9m in front of the player's body so Actions' proximity scanner hovers it.
      -- Placeable doors are switched off for players (FEAT-02); this stage only needs a hover target.
      require("PZ2Coop.Actions").SetSceneryDoorsEnabled(true)
      local x, z = bx + fx * 0.9, bz + fz * 0.9
      local y = RaycastGroundY(x, z, by + 1.0)
      local worldScript = api.world.GetScript(api.world.GetActive())
      local mainHUD = worldScript and worldScript.GetHUD and worldScript:GetHUD()
      local hud = mainHUD and (mainHUD.HideHelperTooltip ~= nil and mainHUD or mainHUD.gamefaceUIHUD) or nil
      h = {
        x = x, y = y, z = z, hud = hud, sPhase = "wait_show", t = s.nStageTime,
        bSawShow = false, bExitRequested = false, nShowsAfterExit = 0, nHidesAfterExit = 0,
        sLastEvent = "none", tTrace = {},
      }
      if hud ~= nil and hud.ShowHelperTooltip ~= nil and hud.HideHelperTooltip ~= nil then
        h.fnOrigShow = hud.ShowHelperTooltip
        h.fnOrigHide = hud.HideHelperTooltip
        hud.ShowHelperTooltip = function(self, _tData, ...)
          local sVal = type(_tData) == "table" and tostring(_tData.value or "") or ""
          h.sLastEvent = "show"
          if not h.bExitRequested then
            if string.find(sVal, "Door", 1, true) ~= nil then
              h.bSawShow = true
            end
          else
            if CurMode() ~= "WalkingCamera" then
              h.nShowsAfterExit = h.nShowsAfterExit + 1
            end
            if #h.tTrace < 12 then
              table.insert(h.tTrace, "show(" .. CurMode() .. "," .. sVal .. ")")
            end
          end
          return h.fnOrigShow(self, _tData, ...)
        end
        hud.HideHelperTooltip = function(self, ...)
          h.sLastEvent = "hide"
          if h.bExitRequested then
            h.nHidesAfterExit = h.nHidesAfterExit + 1
            if #h.tTrace < 12 then
              table.insert(h.tTrace, "hide(" .. CurMode() .. ")")
            end
          end
          return h.fnOrigHide(self, ...)
        end
      end
      s.au.hoverExit = h
      require("PZ2Coop.BuildSync").OnPacket({nType = 0x20, tData = {k = "p", n = c_sDoorPart,
        x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5), z = math.floor(z * 100 + 0.5), yaw = 0}})
      return
    end
    if h.sPhase == "wait_show" then
      if h.bSawShow then
        h.bExitRequested = true
        h.sPhase, h.t = "wait_exit", s.nStageTime
        pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "Select")
        return
      end
      if s.nStageTime - h.t >= 10.0 then
        RestoreHud(h)
        RemoveDoor(h)
        Record("hover_tooltip_cleared_on_exit", false, "door hover tooltip never appeared in WalkingCamera (mode=" ..
          CurMode() .. ")")
        SetStage("au_cleanup")
      end
      return
    end
    if h.sPhase == "wait_exit" and s.nStageTime - h.t >= 0.8 then
      RestoreHud(h)
      RemoveDoor(h)
      local sMode = CurMode()
      local bOk = h.bSawShow and sMode == "Select" and h.nShowsAfterExit == 0 and h.sLastEvent == "hide"
      Record("hover_tooltip_cleared_on_exit", bOk, string.format(
        "mode=%s sawShow=%s showsAfter=%d hidesAfter=%d last=%s trace=%s",
        sMode, tostring(h.bSawShow), h.nShowsAfterExit, h.nHidesAfterExit, h.sLastEvent,
        table.concat(h.tTrace, ",")))
      SetStage("au_holdr")
    end
  end

  -- Deck profile at feet (x, y, z): for 8 axes 22.5 deg apart, the distance to the first non-deck point each way
  -- (0.1 m steps, up to 6 m). The narrowest axis crosses the path: returns nEdge (nearer side), nOff (from the
  -- middle), nWidth and that axis angle.
  local DeckProfile = function(_x, _y, _z)
    local P = Presence()
    local Reach = function(_dx, _dz)
      for i = 1, 60 do
        if not P.IsPathDeckAt(_x + _dx * i * 0.1, _y, _z + _dz * i * 0.1) then
          return (i - 1) * 0.1
        end
      end
      return 6.0
    end
    local t = {nWidth = math.huge}
    for i = 0, 7 do
      local a = i * math.pi / 8
      local nA, nB = Reach(math.cos(a), math.sin(a)), Reach(-math.cos(a), -math.sin(a))
      if nA + nB < t.nWidth then
        t.nWidth, t.nEdge, t.nOff, t.nAxis = nA + nB, math.min(nA, nB), math.abs(nA - nB) * 0.5, a
      end
    end
    return t
  end

  -- #5: holding R in Explore puts the player back onto the nearest path deck; a short tap does nothing.
  local StepHoldR = function()
    s.au = s.au or {}
    local h = s.au.holdr
    local P = Presence()
    local Eye = function()
      local v = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      return v:GetX(), v:GetY(), v:GetZ()
    end
    if h == nil then
      if P.FindNearestPathPoint == nil or P.SimulateHoldR == nil or P.IsPathDeckAt == nil then
        Record("explore_hold_r_to_path", false, "Presence has no hold-R path return")
        return SetStage("au_props")
      end
      -- Start beside the plan's first door spot (the saved park camera), not wherever later stages left the camera:
      -- a start beside the 8 m plaza at (292,-131) lands on a Tier 2 spot and made explore_hold_r_centered flaky.
      local x, y, z = Eye()
      if s.au.door ~= nil then
        x, y, z = s.au.door.x, s.au.door.y + 2.0, s.au.door.z
      end
      local px, py, pz = P.FindNearestPathPoint(x, RaycastGroundY(x, z, y) or y, z)
      if px == nil then
        Record("explore_hold_r_to_path", false, string.format("no path within 128 m of (%.1f,%.1f)", x, z))
        return SetStage("au_props")
      end
      -- An off-path spot 14 m from that path: the test player stands there in Explore.
      for i = 0, 7 do
        local a = i * math.pi / 4
        local gx, gz = px + math.cos(a) * 14, pz + math.sin(a) * 14
        local gy = RaycastGroundY(gx, gz, py + 10)
        if gy ~= nil and math.abs(gy - py) < 6 and not P.IsPathDeckAt(gx, gy, gz) then
          -- Another path nearer than the 5 m the check needs would make the hold-R move too short to measure.
          local qx, _, qz = P.FindNearestPathPoint(gx, gy, gz)
          if qx == nil or (qx - gx) ^ 2 + (qz - gz) ^ 2 > 36 then
            h = {sPhase = "settle", t = s.nStageTime, gx = gx, gy = gy, gz = gz}
            break
          end
        end
      end
      if h == nil then
        Record("explore_hold_r_to_path", false, "no off-path ground within 14 m of the path")
        return SetStage("au_props")
      end
      s.au.holdr = h
      P.TeleportToPoint(h.gx, h.gy, h.gz, 0)
      return
    end
    local nT = s.nStageTime - h.t
    -- The native Explore controls bar must list the hold-R prompt once: take our entry out, let the vanilla button
    -- prompts manager rebuild its HUD list, put it back and rebuild again; the list must grow by exactly one entry
    -- bound to Vehicle_Respawn, and that logical button must resolve to the keyboard keycap R.
    local PromptMgr = function()
      local ws = api.world.GetScript(api.world.GetActive())
      return ws.tEnvironment:RequireInterface("Interfaces.IButtonPromptsManager")
    end
    local WalkingMouseList = function()
      local t = require("Database.GameDatabase").GetButtonPromptData("Empty")
      return type(t) == "table" and type(t.WalkingCamera) == "table" and t.WalkingCamera.tMouse or nil
    end
    if h.sPhase == "settle" and nT >= 3.0 then
      local bOk, sErr = pcall(function()
        local tList, mgr = WalkingMouseList(), PromptMgr()
        h.nEntries = 0
        for i, tE in ipairs(tList or {}) do
          if tE.sLogicalControl == "Vehicle_Respawn" then
            h.nEntries, h.nIdx, h.tEntry = h.nEntries + 1, i, tE
          end
        end
        if h.nIdx ~= nil then
          table.remove(tList, h.nIdx)
        end
        mgr.bUpdatePrompts = true
      end)
      h.sPromptErr = not bOk and tostring(sErr) or nil
      h.sPhase, h.t = "prompt_off", s.nStageTime
    elseif h.sPhase == "prompt_off" and nT >= 0.5 then
      pcall(function()
        local mgr = PromptMgr()
        h.n0 = mgr.nNumDSPrompts
        if h.tEntry ~= nil then
          table.insert(WalkingMouseList(), h.nIdx, h.tEntry)
        end
        mgr.bUpdatePrompts = true
      end)
      h.sPhase, h.t = "prompt_on", s.nStageTime
    elseif h.sPhase == "prompt_on" and nT >= 0.5 then
      local nDs, sLabel, sKey, bGamepad, sMode, n1 = 0, nil, nil, nil, nil, nil
      pcall(function()
        local mgr = PromptMgr()
        n1, bGamepad, sMode = mgr.nNumDSPrompts, mgr.bGamepad, mgr.sUIMode
        for i = 1, tonumber(n1) or 0 do
          local c = api.ui2.GetDataStoreContext("HUD", "buttonPrompts", "list", "buttonPrompt_" .. i)
          if api.ui2.GetDataStoreElement(c, "inputName") == "Vehicle_Respawn" then
            nDs, sLabel = nDs + 1, api.ui2.GetDataStoreElement(c, "label")
          end
        end
      end)
      -- The HUD's InputIcon.toHTML resolves a keyboard keycap with this exact loc tag.
      pcall(function()
        sKey = api.localisation.Translate("[SINGLE_INPUT_ICON:InputName=#LogicalButton.Vehicle_Respawn:device=keyboard#]")
      end)
      local bKey = type(sKey) == "string" and string.find(sKey, "^key%(R%)") ~= nil
      Record("explore_hold_r_prompt", h.sPromptErr == nil and h.nEntries == 1 and tonumber(n1) ~= nil and
        tonumber(h.n0) ~= nil and n1 == h.n0 + 1 and nDs == 1 and type(sLabel) == "string" and
        string.find(sLabel, "Nearest Path", 1, true) ~= nil and bKey,
        string.format("entries=%s prompts %s -> %s inHud=%d label=%s key=%s gamepad=%s uiMode=%s err=%s",
          tostring(h.nEntries), tostring(h.n0), tostring(n1), nDs, tostring(sLabel), tostring(sKey), tostring(bGamepad),
          tostring(sMode), tostring(h.sPromptErr)))
      h.x0, h.y0, h.z0 = Eye()
      P.SimulateHoldR(true)
      h.sPhase, h.t = "tap", s.nStageTime
    elseif h.sPhase == "tap" and nT >= 0.3 then
      P.SimulateHoldR(false)
      h.sPhase, h.t = "tapwait", s.nStageTime
    elseif h.sPhase == "tapwait" and nT >= 1.0 then
      local x, _, z = Eye()
      h.nTapMoved = math.sqrt((x - h.x0) ^ 2 + (z - h.z0) ^ 2)
      P.SimulateHoldR(true)
      h.sPhase, h.t = "hold", s.nStageTime
    elseif h.sPhase == "hold" and nT >= 1.0 then
      P.SimulateHoldR(false)
      h.sPhase, h.t = "holdwait", s.nStageTime
    elseif h.sPhase == "holdwait" and nT >= 2.0 then
      local x, y, z = Eye()
      local gy = RaycastGroundY(x, z, y)
      local bDeck = gy ~= nil and P.IsPathDeckAt(x, gy, z)
      local nMoved = math.sqrt((x - h.x0) ^ 2 + (z - h.z0) ^ 2)
      local sMode = nil
      pcall(function()
        local BaseUIMode = require("Editors.Shared.BaseUIMode")
        sMode = api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity())
      end)
      Record("explore_tap_r_ignored", h.nTapMoved < 0.5, string.format("moved %.2f m after a 0.3 s tap", h.nTapMoved))
      Record("explore_hold_r_to_path", bDeck and nMoved > 5 and sMode == "WalkingCamera" and P.GetHoldRResult() == "path",
        string.format("start=(%.1f,%.1f,%.1f) now=(%.1f,%.1f,%.1f) moved=%.1f m onDeck=%s mode=%s result=%s",
          h.x0, h.y0, h.z0, x, y, z, nMoved, tostring(bDeck), tostring(sMode), tostring(P.GetHoldRResult())))
      -- Centred: the landing sits near the path middle, clearly past the old 0.75 m edge offset (needs a deck at
      -- least 2.6 m wide to tell the two apart).
      local d = bDeck and DeckProfile(x, gy, z) or {nWidth = 0, nEdge = 0, nOff = 99}
      Record("explore_hold_r_centered", d.nWidth >= 2.6 and d.nEdge >= 1.2 and d.nOff <= 0.5,
        string.format("width=%.2f m edge=%.2f m offCentre=%.2f m (old edge offset 0.75 m) onDeck=%s",
          d.nWidth, d.nEdge, d.nOff, tostring(bDeck)))
      SetStage("au_holdr_clear")
    end
  end

  -- Hold R must skip a path spot taken by a solid body: a picnic table (placed by the remote place-part job, sent
  -- nowhere) stands on the nearest deck spot P; hold R from 14 m away must land on a clear deck spot >= 1 m from P,
  -- never inside the table and never at the entrance. Also logs which physics flags the deck and the table answer.
  local c_sBlockPart = "SO_PicnicTable"
  local c_tProbeFlags = {"Flag_Building", "Flag_Scenery", "Flag_NonStaticScenery", "Flag_Prop", "Flag_Landscape",
    "Flag_FirstPersonObstruction", "Flag_HabitatBoundary", "Flag_Animal", "Flag_Tree_trunk", "Flag_Tree_branch",
    "Flag_Car_OffTrack", "Flag_Path"}
  local ProbeFlags = function(_x, _y, _z, _r)
    local tOut = {}
    pcall(function()
      local p = api.physics
      local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
      for _, k in ipairs(c_tProbeFlags) do
        local tHits = type(p[k]) == "number" and p.IntersectSphere(nPhys, require("Vector3"):new(_x, _y, _z), _r, p[k])
        if type(tHits) == "table" and next(tHits) ~= nil then
          tOut[#tOut + 1] = string.sub(k, 6)
        end
      end
    end)
    return #tOut > 0 and table.concat(tOut, "|") or "none"
  end
  local SendBlock = function(_c, _nType)
    local tData = {k = "p", n = c_sBlockPart, x = math.floor((_c.bx or _c.px) * 100 + 0.5),
      y = math.floor(_c.py * 100 + 0.5), z = math.floor((_c.bz or _c.pz) * 100 + 0.5)}
    if _nType == 0x20 then
      tData.yaw = 0
    else
      tData.h, tData.r = 0, 1000 -- mm: the editor settles the table up to ~0.3 m from the asked spot
    end
    require("PZ2Coop.BuildSync").OnPacket({nType = _nType, tData = tData})
  end
  local OpenAt = function(_x, _y, _z, _sx, _sz)
    local bOk, sWhy = pcall(function()
      local p, V = api.physics, require("Vector3")
      local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
      local nF = require("Components.Cameras.WalkingCamera").GetCollisionFlags(true) | (p.Flag_HabitatBoundary or 0)
      local tr = api.world.GetWorldAPIs().transform
      for _, nH in ipairs({0.7, 1.5}) do
        for _, h in ipairs(p.IntersectSphere(nPhys, V:new(_x, _y + nH, _z), 1.2, nF) or {}) do
          local nEnt = type(h) == "table" and (h.nEntityID or h.entityID) or h
          local bP, v = pcall(function() return tr:CalculateWorldTransform(nEnt):GetPos() end)
          if not (_sx ~= nil and bP and v ~= nil and (v:GetX() - _sx) ^ 2 + (v:GetZ() - _sz) ^ 2 < 1.0) then
            return "body"
          end
        end
      end
      local t = p.RayCast(nPhys, V:new(_x, _y + 0.5, _z), V:new(_x, _y + 40, _z), p.Flag_Building, 1)
      return type(t) == "table" and t[1] ~= nil and "roof" or "open"
    end)
    return bOk and sWhy or ("err " .. tostring(sWhy))
  end
  -- A Hold R test stand: the path spot P picked from the eye (or, when that one is not open, e.g. a leftover test
  -- building, from 40 / 80 m away in 8 directions) with OpenAt(P) == "open", plus off-path ground 14 m from P.
  -- Returns {gx, gy, gz} or nil, reason.
  local PickStand = function(_x, _y, _z)
    local P, sWhy = Presence(), "no open path spot within 80 m"
    for i = 0, 16 do
      local nR, a = i == 0 and 0 or (i <= 8 and 40 or 80), (i % 8) * math.pi / 4
      local sx, sz = _x + math.cos(a) * nR, _z + math.sin(a) * nR
      local px, py, pz = P.FindNearestPathPoint(sx, RaycastGroundY(sx, sz, _y + 20) or _y, sz)
      if px ~= nil and OpenAt(px, py, pz) == "open" then
        for j = 0, 7 do
          local b = j * math.pi / 4
          local gx, gz = px + math.cos(b) * 14, pz + math.sin(b) * 14
          local gy = RaycastGroundY(gx, gz, py + 10)
          if gy ~= nil and math.abs(gy - py) < 6 and not P.IsPathDeckAt(gx, gy, gz) then
            return {gx = gx, gy = gy, gz = gz}
          end
        end
        sWhy = "no off-path ground within 14 m of an open path spot"
      end
    end
    return nil, sWhy
  end
  local StepHoldRClear = function()
    s.au = s.au or {}
    local c = s.au.holdr_clear
    local P = Presence()
    local Eye = function()
      local v = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      return v:GetX(), v:GetY(), v:GetZ()
    end
    local Done = function(_bOk, _sDetail)
      Record("explore_hold_r_clear", _bOk, _sDetail)
      if c ~= nil and c.bPlaced then
        SendBlock(c, 0x21)
      end
      SetStage("au_holdr_open")
    end
    if c == nil then
      if P.FindNearestPathPoint == nil or P.SimulateHoldR == nil then
        return Done(false, "Presence has no hold-R path return")
      end
      local x, y, z = Eye()
      local sWhy
      c, sWhy = PickStand(x, y, z)
      if c == nil then
        return Done(false, sWhy)
      end
      c.sPhase, c.t = "aim", s.nStageTime
      s.au.holdr_clear = c
      P.TeleportToPoint(c.gx, c.gy, c.gz, 0)
      return
    end
    local nT = s.nStageTime - c.t
    if c.sPhase == "aim" and nT >= 2.0 then
      -- P = the spot hold R picks from here on an unblocked path.
      c.px, c.py, c.pz = P.FindNearestPathPoint(c.gx, c.gy, c.gz)
      if c.px == nil then
        return Done(false, "no path spot from the test stand")
      end
      c.bClearP = P.IsSpotClear == nil and "n/a" or tostring(P.IsSpotClear(c.px, c.py, c.pz))
      c.sDeckFlags = ProbeFlags(c.px, c.py + 0.1, c.pz, 0.3)
      SendBlock(c, 0x20)
      c.bPlaced = true
      c.sPhase, c.t = "placed", s.nStageTime
    elseif c.sPhase == "placed" and nT >= 2.0 then
      c.sBodyFlags = ProbeFlags(c.px, c.py + 0.7, c.pz, 0.4)
      c.bBlockedP = P.IsSpotClear == nil and "n/a" or tostring(not P.IsSpotClear(c.px, c.py, c.pz))
      P.SimulateHoldR(true)
      c.sPhase, c.t = "hold", s.nStageTime
    elseif c.sPhase == "hold" and nT >= 1.0 then
      P.SimulateHoldR(false)
      c.sPhase, c.t = "holdwait", s.nStageTime
    elseif c.sPhase == "holdwait" and nT >= 2.0 then
      local x, y, z = Eye()
      local gy = RaycastGroundY(x, z, y)
      local bDeck = gy ~= nil and P.IsPathDeckAt(x, gy, z)
      local nFromP = math.sqrt((x - c.px) ^ 2 + (z - c.pz) ^ 2)
      local bClearNow = P.IsSpotClear ~= nil and gy ~= nil and P.IsSpotClear(x, gy, z, x, z)
      local sRes = tostring(P.GetHoldRResult())
      Done(c.bClearP == "true" and c.bBlockedP == "true" and bDeck and nFromP >= 1.0 and bClearNow and sRes == "path",
        string.format("P=(%.1f,%.1f,%.1f) clearBefore=%s blockedAfter=%s deckFlags=%s bodyFlags=%s " ..
          "landed=(%.1f,%.1f,%.1f) fromP=%.2f m onDeck=%s clearThere=%s result=%s",
          c.px, c.py, c.pz, c.bClearP, tostring(c.bBlockedP), c.sDeckFlags, tostring(c.sBodyFlags), x, y, z, nFromP,
          tostring(bDeck), tostring(bClearNow), sRes))
    end
  end

  -- Hold R prefers an open main-path spot over a nearer walled one: a picnic table 2 m along the path from the picked
  -- spot P (its body reaches 0.8-1.6 m toward P; probed 2026-12-06) leaves P standable (0.4 m clear) but walled (a
  -- body within 1.2 m); hold R from 14 m away must land
  -- on an open deck spot >= 1 m from P, at most 16 m farther than P. Open = this test's own check: no on-foot body
  -- (vanilla WalkingCamera.GetCollisionFlags(true) | Flag_HabitatBoundary) in 1.2 m spheres at feet +0.7 / +1.5 m and no
  -- Flag_Building hit on an api.physics.RayCast from feet +0.5 m to +40 m.
  local StepHoldROpen = function()
    s.au = s.au or {}
    local c = s.au.holdr_open
    local P = Presence()
    local Eye = function()
      local v = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      return v:GetX(), v:GetY(), v:GetZ()
    end
    local Done = function(_bOk, _sDetail)
      Record("explore_hold_r_open", _bOk, _sDetail)
      if c ~= nil and c.bPlaced then
        SendBlock(c, 0x21)
      end
      SetStage("au_props")
    end
    if c == nil then
      local x, y, z = Eye()
      local sWhy
      c, sWhy = PickStand(x, y, z)
      if c == nil then
        return Done(false, sWhy)
      end
      c.sPhase, c.t = "aim", s.nStageTime
      s.au.holdr_open = c
      P.TeleportToPoint(c.gx, c.gy, c.gz, 0)
      return
    end
    local nT = s.nStageTime - c.t
    if c.sPhase == "aim" and nT >= 2.0 then
      c.px, c.py, c.pz = P.FindNearestPathPoint(c.gx, c.gy, c.gz)
      if c.px == nil then
        return Done(false, "no path spot from the test stand")
      end
      c.sOpenBefore = OpenAt(c.px, c.py, c.pz)
      local d = DeckProfile(c.px, c.py, c.pz)
      c.nAlong, c.nDelta, c.nWidthP = (d.nAxis or 0) + math.pi / 2, 2.0, d.nWidth
      -- The remote delete misses the explore_hold_r_clear table (diag: "remote delete found no part"); a leftover there
      -- makes the editor refuse this one (bObstructed), so put this table on P's side away from it.
      local o = s.au.holdr_clear
      if o ~= nil and o.px ~= nil and (c.px + math.cos(c.nAlong) * 2 - o.px) ^ 2 + (c.pz + math.sin(c.nAlong) * 2 - o.pz) ^ 2 <
        (c.px - math.cos(c.nAlong) * 2 - o.px) ^ 2 + (c.pz - math.sin(c.nAlong) * 2 - o.pz) ^ 2 then
        c.nAlong = c.nAlong + math.pi
      end
      c.bx, c.bz = c.px + math.cos(c.nAlong) * c.nDelta, c.pz + math.sin(c.nAlong) * c.nDelta
      SendBlock(c, 0x20)
      c.bPlaced = true
      c.sPhase, c.t = "placed", s.nStageTime
    elseif c.sPhase == "placed" and nT >= 2.0 then
      c.sTableFlags = ProbeFlags(c.bx, c.py + 0.5, c.bz, 0.3)
      if c.sTableFlags == "none" and nT < 10.0 then
        return -- the first remote place job of a cold run streams the asset in
      end
      c.bClearP = P.IsSpotClear ~= nil and P.IsSpotClear(c.px, c.py, c.pz)
      c.sOpenAfter = OpenAt(c.px, c.py, c.pz)
      P.SimulateHoldR(true)
      c.sPhase, c.t = "hold", s.nStageTime
    elseif c.sPhase == "hold" and nT >= 1.0 then
      P.SimulateHoldR(false)
      c.sPhase, c.t = "holdwait", s.nStageTime
    elseif c.sPhase == "holdwait" and nT >= 2.0 then
      local x, y, z = Eye()
      local gy = RaycastGroundY(x, z, y)
      local bDeck = gy ~= nil and P.IsPathDeckAt(x, gy, z)
      local nFromP = math.sqrt((x - c.px) ^ 2 + (z - c.pz) ^ 2)
      local nExtra = math.sqrt((x - c.gx) ^ 2 + (z - c.gz) ^ 2) - math.sqrt((c.px - c.gx) ^ 2 + (c.pz - c.gz) ^ 2)
      local sOpenL = gy ~= nil and OpenAt(x, gy, z, x, z) or "no ground"
      local sRes = tostring(P.GetHoldRResult())
      local nBuild = api.physics ~= nil and api.physics.Flag_Building or nil
      Done(c.sOpenBefore == "open" and c.bClearP == true and c.sOpenAfter == "body" and bDeck and nFromP >= 1.0 and
        sOpenL == "open" and nExtra <= 16 and sRes == "path",
        string.format("P=(%.1f,%.1f,%.1f) width=%.2f table=%.2f m(%s) openBefore=%s clear0.4=%s openAfter=%s " ..
          "landed=(%.1f,%.1f,%.1f) " ..
          "fromP=%.2f m extra=%.1f m open=%s onDeck=%s result=%s skyFlag=Flag_Building(%s)",
          c.px, c.py, c.pz, c.nWidthP or 0, c.nDelta or 0, tostring(c.sTableFlags), c.sOpenBefore, tostring(c.bClearP), c.sOpenAfter, x, y, z, nFromP, nExtra,
          sOpenL, tostring(bDeck), sRes, tostring(nBuild)))
    end
  end

  local StepProps = function()
    s.au = s.au or {}
    local p = s.au.props
    local tWorld = api.world.GetWorldAPIs()
    local trApi = tWorld and tWorld.transform
    local baked = tWorld and tWorld.bakedanimation
    local ac = api.animationcontrol
    local Actions = require("PZ2Coop.Actions")
    local RelPos = function(_nId, _nAv)
      if _nId == nil or _nAv == nil or trApi == nil then return nil end
      local trA = trApi:CalculateWorldTransform(_nAv)
      local trB = trApi:CalculateWorldTransform(_nId)
      if trA == nil or trB == nil then return nil end
      local pa, pb = trA:GetPos(), trB:GetPos()
      return {x = pb:GetX() - pa:GetX(), y = pb:GetY() - pa:GetY(), z = pb:GetZ() - pa:GetZ()}
    end
    local Dist3 = function(_a, _b)
      if _a == nil or _b == nil then return 0 end
      local dx, dy, dz = _a.x - _b.x, _a.y - _b.y, _a.z - _b.z
      return math.sqrt(dx * dx + dy * dy + dz * dz)
    end
    local CleanProps = function(_p)
      if _p == nil then return end
      if _p.pts ~= nil then
        for _, id in pairs(_p.pts) do pcall(api.entity.DestroyEntity, id) end
        _p.pts = nil
      end
      pcall(Actions.PlayEmote, "prop_clear")
    end
    local c_tCheckProps = {
      {id = "prop_umbrella", bone = "def_r_attach_joint"},
      {id = "prop_coffee",   bone = "def_l_attach_joint"},
      {id = "prop_burger",   bone = "def_r_attach_joint"},
      {id = "prop_icecream", bone = "def_l_attach_joint"},
      {id = "prop_slushie",  bone = "def_l_attach_joint"},
      {id = "prop_balloon",  bone = "def_l_attach_joint"},
      {id = "prop_bag",      bone = "def_r_attach_joint"},
    }
    if p == nil then
      if Actions.IsPropsEnabled ~= nil and not Actions.IsPropsEnabled() then
        local bEquipBlocked = Actions.PlayEmote("prop_umbrella") == false and Actions.GetWheelState().activeProp == nil
        local kVm = Actions.ClassifyResourceName("fac_guest_gulpeesoda_machine")
        local kShop = Actions.ClassifyResourceName("fac_guest_perkypanda")
        local kBin = Actions.ClassifyResourceName("EA_Bin_01")
        local kTree = Actions.ClassifyResourceName("FO_Tree_UmbrellaThorn_01")
        local bAllOff = bEquipBlocked and kVm == nil and kShop == nil and kBin == nil and kTree == nil
        Record("prop_disabled_clean", bAllOff, string.format(
          "equipBlocked=%s vm=%s shop=%s bin=%s tree=%s",
          tostring(bEquipBlocked), tostring(kVm), tostring(kShop), tostring(kBin), tostring(kTree)))
        SetStage("au_emote")
        return
      end
      p = {sPhase = "wait_body", t = s.nStageTime, idx = 1, results = {}, okCount = 0}
      s.au.props = p
      -- Re-enter WalkingCamera if an earlier stage (e.g. au_hover_exit) switched back to Select mode.
      pcall(function()
        local BaseUIMode = require("Editors.Shared.BaseUIMode")
        local sMode = tWorld and tWorld.ModeHelperComponent and
          tWorld.ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity())
        if sMode ~= "WalkingCamera" and tWorld and tWorld.CameraModeManager ~= nil then
          local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
          BaseUIMode.SetNewMode("WalkingCamera", {vStartingPos = vCam})
        end
      end)
      return
    end
    local tBody = Presence().GetOwnBody()
    if p.sPhase == "wait_body" then
      if tBody ~= nil and tBody.nAvatar ~= nil and tBody.tAnim ~= nil and tBody.tAnim.bAnimated then
        p.nAv = tBody.nAvatar
        p.sG = tBody.tAnim.sGroup or "AM"
        p.pts = {}
        local tok = api.entity.CreateRequestCompletionToken()
        for _, b in ipairs({"def_l_attach_joint", "def_r_attach_joint"}) do
          local ok, id = pcall(api.entity.InstantiatePrefab, "AttachPoint", "PZ2PropProbe_" .. b, tok, nil, p.nAv, true, {AttachBone = b})
          if ok and id then p.pts[b] = id end
        end
        p.sPhase = "baseline"
        p.t = s.nStageTime
      elseif s.nStageTime - p.t >= 8.0 then
        Record("prop_hold_all", false, "own avatar not ready")
        SetStage("au_cleanup")
      end
      return
    end
    if baked and baked.RequestAllBonesForCalculate then
      pcall(baked.RequestAllBonesForCalculate, baked, p.nAv)
    end
    if p.sPhase == "baseline" then
      if s.nStageTime - p.t >= 0.45 then
        p.baseL = RelPos(p.pts.def_l_attach_joint, p.nAv)
        p.baseR = RelPos(p.pts.def_r_attach_joint, p.nAv)
        Actions.PlayEmote(c_tCheckProps[1].id)
        p.idx = 1
        p.sPhase = "check_prop"
        p.t = s.nStageTime
      end
    elseif p.sPhase == "check_prop" then
      if s.nStageTime - p.t >= 0.45 then
        local spec = c_tCheckProps[p.idx]
        local cur = RelPos(p.pts[spec.bone], p.nAv)
        local base = (spec.bone == "def_l_attach_joint") and p.baseL or p.baseR
        local d3 = Dist3(cur, base)
        local bPlaying = false
        pcall(function() bPlaying = ac.IsOneShotPlayingNow(p.nAv) == true end)
        local bPropOk = bPlaying and d3 >= 0.04 and tBody ~= nil and tBody.tAnim ~= nil and tBody.tAnim.tProp ~= nil
        if bPropOk then p.okCount = p.okCount + 1 end
        table.insert(p.results, string.format("%s(play=%s,d=%.2f)", spec.id, tostring(bPlaying), d3))
        p.idx = p.idx + 1
        if p.idx <= #c_tCheckProps then
          Actions.PlayEmote(c_tCheckProps[p.idx].id)
          p.t = s.nStageTime
        else
          Record("prop_hold_all", p.okCount == #c_tCheckProps,
            string.format("%d/%d g=%s %s", p.okCount, #c_tCheckProps, p.sG, table.concat(p.results, " ")))
          -- Next: test vending machine grab (fac_guest_gulpeesoda_machine -> prop_soda)
          Actions.PlayEmote("prop_clear")
          local sKind, sGrant = Actions.ClassifyResourceName("fac_guest_gulpeesoda_machine")
          p.vmKind, p.vmGrant = sKind, sGrant
          local avPos = trApi:CalculateWorldTransform(p.nAv):GetPos()
          p.vmTrig = Actions.TriggerInteraction({kind = sKind, grantProp = sGrant, x = avPos:GetX(), y = avPos:GetY(), z = avPos:GetZ() + 1.0})
          p.sPhase = "check_vm_grab"
          p.t = s.nStageTime
        end
      end
    elseif p.sPhase == "check_vm_grab" then
      local dt = s.nStageTime - p.t
      if dt >= 0.15 and p.vmAnimChecked == nil then
        p.vmAnimChecked = true
        pcall(function() p.vmAnimPlaying = ac.IsOneShotPlayingNow(p.nAv) == true end)
      end
      if dt >= 0.85 then
        local st = Actions.GetWheelState()
        local bVmOk = p.vmKind == "vending" and p.vmGrant == "prop_soda" and p.vmTrig == true and
          p.vmAnimPlaying == true and st.activeProp == "prop_soda" and
          tBody ~= nil and tBody.tAnim ~= nil and tBody.tAnim.tProp ~= nil
        Record("prop_vending_grab", bVmOk, string.format(
          "kind=%s grant=%s trig=%s anim=%s active=%s attached=%s",
          tostring(p.vmKind), tostring(p.vmGrant), tostring(p.vmTrig), tostring(p.vmAnimPlaying),
          tostring(st.activeProp), tostring(tBody and tBody.tAnim and tBody.tAnim.tProp ~= nil)))
        -- Next: test smooth trash-bin toss of the held prop_soda
        local sBinKind = Actions.ClassifyResourceName("EA_Bin_01")
        local avPos = trApi:CalculateWorldTransform(p.nAv):GetPos()
        p.binKind = sBinKind
        p.binTrig = Actions.TriggerInteraction({kind = sBinKind, x = avPos:GetX() + 0.8, y = avPos:GetY(), z = avPos:GetZ()})
        p.sPhase = "check_bin_toss"
        p.t = s.nStageTime
      end
    elseif p.sPhase == "check_bin_toss" then
      local dt = s.nStageTime - p.t
      if dt >= 0.15 and p.binMidChecked == nil then
        p.binMidChecked = true
        pcall(function() p.binAnimPlaying = ac.IsOneShotPlayingNow(p.nAv) == true end)
        p.binHeldMidSwing = Actions.GetWheelState().activeProp
      end
      if dt >= 0.75 then
        local stAfter = Actions.GetWheelState()
        local bDetached = stAfter.activeProp == nil and (tBody == nil or tBody.tAnim == nil or tBody.tAnim.tProp == nil)
        local bBinOk = p.binKind == "bin" and p.binTrig == true and p.binAnimPlaying == true and
          p.binHeldMidSwing == "prop_soda" and bDetached
        Record("prop_trash_toss", bBinOk, string.format(
          "kind=%s trig=%s anim=%s midHeld=%s afterProp=%s detached=%s",
          tostring(p.binKind), tostring(p.binTrig), tostring(p.binAnimPlaying),
          tostring(p.binHeldMidSwing), tostring(stAfter.activeProp), tostring(bDetached)))
        CleanProps(p)
        SetStage("au_emote")
      end
    end
  end

  -- Emote move-cancel: an emote still playing past 2.8 s must stop as soon as the body moves. The movement is one
  -- UpdateAnimation frame with walking speed (the same call Presence makes from the position delta).
  local StepEmote = function()
    s.au = s.au or {}
    local e = s.au.emote
    local c_tIds = {"cheer", "phone", "calm", "sick", "taunt", "photo"}
    if e == nil then
      e = {idx = 0, t = s.nStageTime, tSeen = {}}
      s.au.emote = e
      pcall(function()
        local BaseUIMode = require("Editors.Shared.BaseUIMode")
        local tWorld = api.world.GetWorldAPIs()
        if tWorld.ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity()) ~= "WalkingCamera" then
          BaseUIMode.SetNewMode("WalkingCamera", {vStartingPos = tWorld.CameraModeManager:GetPosYPRZoom()})
        end
      end)
      return
    end
    local tBody = Presence().GetOwnBody()
    if tBody == nil or tBody.nAvatar == nil or tBody.tAnim == nil or not tBody.tAnim.bAnimated then
      if s.nStageTime - e.t >= 10.0 then
        Record("emote_move_cancel", false, "own avatar not ready")
        SetStage("au_cleanup")
      end
      return
    end
    local Playing = function()
      local bOk, b = pcall(api.animationcontrol.IsOneShotPlayingNow, tBody.nAvatar)
      return bOk and b == true
    end
    if e.nMovedAt ~= nil then
      if s.nStageTime - e.nMovedAt >= 0.5 then
        local bStill = Playing()
        Record("emote_move_cancel", not bStill, string.format("%s playingAfterMove=%s %s",
          c_tIds[e.idx], tostring(bStill), table.concat(e.tSeen, " ")))
        SetStage("au_cleanup")
      end
      return
    end
    local nAge = s.nStageTime - e.t
    if e.idx > 0 and nAge < 2.8 then
      return
    end
    if e.idx > 0 then
      local bPlaying = Playing()
      table.insert(e.tSeen, string.format("%s(playingAt2.8=%s,flag=%s)", c_tIds[e.idx], tostring(bPlaying),
        tostring(tBody.tAnim.bOneShotActive)))
      if bPlaying then
        require("PZ2Coop.Avatar").UpdateAnimation(tBody.tAnim, tBody.nAvatar, 2.0, 0.05, false, "clear")
        e.nMovedAt = s.nStageTime
        return
      end
    elseif nAge < 2.0 then
      return
    end
    e.idx = e.idx + 1
    if e.idx > #c_tIds then
      Record("emote_move_cancel", false, "no emote clip outlasted 2.8 s: " .. table.concat(e.tSeen, " "))
      SetStage("au_cleanup")
      return
    end
    require("PZ2Coop.Actions").PlayEmote(c_tIds[e.idx])
    e.t = s.nStageTime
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
    au_door = StepDoor,
    au_fac_door = StepFacDoor,
    au_vine = StepVine,
    au_step = StepStep,
    au_jump = StepJump,
    au_hat_inject = StepHatInject,
    au_hat_check = StepHatCheck,
    au_label_setup = StepLabelSetup,
    au_label_seated = StepLabelSeated,
    au_label_mux = StepLabelMux,
    au_hover_exit = StepHoverExit,
    au_holdr = StepHoldR,
    au_holdr_clear = StepHoldRClear,
    au_holdr_open = StepHoldROpen,
    au_props = StepProps,
    au_emote = StepEmote,
    au_cleanup = StepCleanup,
  }
end
