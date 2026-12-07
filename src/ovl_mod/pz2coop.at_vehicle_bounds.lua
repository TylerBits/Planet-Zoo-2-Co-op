-- Autotest plan module (loaded lazily by pz2coop.autotest.lua).
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local rawget = global.rawget
local rawset = global.rawset
local setmetatable = global.setmetatable
local next = global.next
local coroutine = global.coroutine
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Log, Record, SetStage, Finish = ctx.s, ctx.Log, ctx.Record, ctx.SetStage, ctx.Finish
  local RaycastGroundY, CountFenceInBox, Arr, MakePost, MakePanel = H.RaycastGroundY, H.CountFenceInBox, H.Arr, H.MakePost, H.MakePanel
  local SampleBoneRange, RangeSpan = H.SampleBoneRange, H.RangeSpan

local StepVBSetup = function()
  local tWorld = api.world.GetWorldAPIs()
  local Vector3 = require("Vector3")
  local Quaternion = require("Quaternion")
  local TransformQ = require("TransformQ")
  local RegionSync = require("PZ2Coop.RegionSync")
  if s.vb == nil then
    -- Ensure simulation is unpaused so vehicle physics ticks.
    local worldScript = api.world.GetScript(api.world.GetActive())
    local hud = worldScript and worldScript:GetHUD()
    if hud and hud.FullScreenUIPause then pcall(hud.FullScreenUIPause, hud, false) end
    if hud and hud.ChangeSimulationSpeedSettings then pcall(hud.ChangeSimulationSpeedSettings, hud, false, 1) end
    if api.time and api.time.Unpause then pcall(api.time.Unpause, "World") end

    local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
    local cx, cz = vCam:GetX(), vCam:GetZ()
    local gx, gy, gz = cx, RaycastGroundY(cx, cz, 0), cz
    local gt = tWorld.gameterrain
    for _, tOff in ipairs({{0, 0}, {40, 0}, {-40, 0}, {0, 40}, {0, -40}, {60, 40}, {-60, 40}, {0, 80}}) do
      local tx, tz = cx + tOff[1], cz + tOff[2]
      local ty = RaycastGroundY(tx, tz, nil)
      local tyW = RaycastGroundY(tx, tz + 10, nil)
      if ty ~= nil and tyW ~= nil and math.abs(ty - tyW) < 0.4 then
        local np, nl = CountFenceInBox(tx, ty, tz + 8, 18)
        local tLakes = (gt and gt:FindLakesWithSphereCheck(Vector3:new(tx, ty, tz + 8), 22)) or {}
        if np == 0 and nl == 0 and #tLakes == 0 then
          gx, gy, gz = tx, ty, tz
          break
        end
      end
    end

    -- Build a closed 16x10 Brick_Red habitat enclosure with 8 m panels (vanilla max panel length).
    -- Front-left 8 m panel [gx-8..gx] stays solid (Phases 1 & 2); front-right 8 m panel [gx..gx+8] gets GuestGate (Phases 3 & 4).
    local wz0, wz1 = gz + 10, gz + 20
    local wx0, wxm, wx1 = gx - 8, gx, gx + 8
    local y1 = RaycastGroundY(wx0, wz0, gy)
    local ym1 = RaycastGroundY(wxm, wz0, gy)
    local y2 = RaycastGroundY(wx1, wz0, gy)
    local y3 = RaycastGroundY(wx1, wz1, gy)
    local ym2 = RaycastGroundY(wxm, wz1, gy)
    local y4 = RaycastGroundY(wx0, wz1, gy)
    local p1 = MakePost(wx0 - 50, y1, wz0, 1, 0, "Brick_Red", 2.5)
    local p2 = MakePost(wxm - 50, ym1, wz0, 1, 0, "Brick_Red", 2.5)
    local p3 = MakePost(wx1 - 50, y2, wz0, 0, 1, "Brick_Red", 2.5)
    local p4 = MakePost(wx1 - 50, y3, wz1, -1, 0, "Brick_Red", 2.5)
    local p5 = MakePost(wxm - 50, ym2, wz1, -1, 0, "Brick_Red", 2.5)
    local p6 = MakePost(wx0 - 50, y4, wz1, 0, -1, "Brick_Red", 2.5)
    local pan1 = MakePanel(1, 2, p1, p2, "Brick_Red")
    local pan2 = MakePanel(2, 3, p2, p3, "Brick_Red")
    local pan3 = MakePanel(3, 4, p3, p4, "Brick_Red")
    local pan4 = MakePanel(4, 5, p4, p5, "Brick_Red")
    local pan5 = MakePanel(5, 6, p5, p6, "Brick_Red")
    local pan6 = MakePanel(6, 1, p6, p1, "Brick_Red")
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", mode = "pieces", n = 12, ox = 5000,
        x0 = math.floor((wx0 - 52) * 100), y0 = math.floor((gy - 4) * 100), z0 = math.floor((wz0 - 2) * 100),
        x1 = math.floor((wx1 - 48) * 100), y1 = math.floor((gy + 6) * 100), z1 = math.floor((wz1 + 2) * 100),
        posts = Arr(p1, p2, p3, p4, p5, p6), panels = Arr(pan1, pan2, pan3, pan4, pan5, pan6),
      },
    })

    s.vb = {
      gx = gx, gy = gy, gz = gz, wallZ = wz0,
      solidX = gx - 4, guestX = gx + 4,
      bGatesQueued = false, bGatesReady = false, bGuestCommitted = false,
      bOutpostSpawned = false, nOutpost = nil, nVehicle = nil,
    }
    Log(string.format("vb_setup: origin=(%.1f,%.1f,%.1f) wallZ=%.1f solidX=%.1f guestX=%.1f",
      gx, gy, gz, wz0, gx - 4, gx + 4))
    return
  end

  local vb = s.vb
  -- Once all 6 panels commit and undo is idle, place far habitatgate and front-right guestgate asynchronously.
  local nPosts, nPanels = CountFenceInBox(vb.gx, vb.gy, vb.wallZ + 5, 20)
  if nPanels >= 6 and not vb.bGatesQueued and not api.undo.IsBusy() and s.nStageTime >= 1.5 then
    vb.bGatesQueued = true
    local BuildSync = require("PZ2Coop.BuildSync")
    local PlaceGateJob = function(_sProp, _px, _pz, _fx, _fz, _fnDone)
      BuildSync.QueueJob(function()
        local undo = api.undo
        while undo.IsBusy() do coroutine.yield() end
        local tw = api.world.GetWorldAPIs()
        local api_hb = tw.habitatboundary
        local h = tw.editors:CreateUndoOperationsHierarchy()
        pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
        h:SetPerformTerrainModificationsModifyVolumes(false)
        local op = h:GetTerrainEditOperation()
        tw.gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
          tw.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
        tw.gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
        local cl = h:GetHabitatBoundaryChangeList()
        h:BeginVolumeModificationsBlock()
        local vGate = Vector3:new(_px, RaycastGroundY(_px, _pz, vb.gy), _pz)
        local tEditData = {
          oHabitatBoundaryChangeList = cl,
          vPlacePoint = vGate,
          vFacingDirection = Vector3:new(_fx, 0, _fz),
          vRayStart = Vector3:new(_px, vb.gy + 20, _pz),
          vRayDir = Vector3:new(0, -1, 0),
          nSmoothness = 0, nPanelMode = 0,
          nHeightAngleStart = 0, nHeightAngleEnd = 0,
          nWindowCutDistFromBase = 0, nWindowCutDistFromTop = 0,
          nBoundaryExtraFlags = 0,
          nTopRelativeHeight = 2.5, nTopWorldHeight = vGate:GetY() + 2.5,
          bTopHeightWorldRelative = false, bBottomHeightWorldRelative = false,
          bUseHeightDeadZones = false, nDeadZoneRange = 0.25,
          bAlignMultiSelectHeights = false,
          sBoundaryType = "Brick_Red", sHabitatType = "Standard",
        }
        local bOk, sRes = pcall(function() return api_hb:PlaceAttachableProp(_sProp, tEditData) end)
        cl:RefreshAdjacentPosts()
        h:EndVolumeModificationsBlock()
        api_hb:AddCashDeltaOperation(cl, false)
        local bt, pt = undo.PreviewChangeList(h:GetFullUndoChangeList())
        while bt ~= nil and not undo.IsOperationComplete(bt) do coroutine.yield() end
        h:BeginVolumeModificationsBlock()
        h:SetPerformTerrainModificationsModifyVolumes(true)
        h:EndVolumeModificationsBlock()
        local bCan = pt ~= nil and undo.CanCommitPreview(pt) or false
        if pt ~= nil then
          bCan = undo.CanCommitPreview(pt)
          while bCan == nil do coroutine.yield() bCan = undo.CanCommitPreview(pt) end
        end
        if bCan then
          local ct = undo.CommitPreview(pt)
          while ct ~= nil and not undo.IsOperationComplete(ct) do coroutine.yield() end
          undo.Checkpoint({sMode = "AutotestVB"})
        elseif pt ~= nil then
          local ct = undo.CancelPreview(pt)
          while ct ~= nil and not undo.IsOperationComplete(ct) do coroutine.yield() end
        end
        Log("vb_setup: placed " .. _sProp .. " ok=" .. tostring(bOk) .. " res=" .. tostring(sRes) .. " committed=" .. tostring(bCan))
        if _fnDone then _fnDone(bCan == true) end
      end)
    end
    PlaceGateJob("habitatgate", vb.gx - 4, vb.wallZ + 10, 0, 1, function()
      PlaceGateJob("guestgate", vb.guestX, vb.wallZ, 0, -1, function(_bCommitted)
        vb.bGuestCommitted = _bCommitted
        vb.bGatesReady = true
      end)
    end)
  end

  -- Spawn a stationary buggy 10 m in front of the SOLID left half of the front wall once gates are ready.
  if vb.bGatesReady and vb.nVehicle == nil then
    if not vb.bDirectBuggy then
      vb.bDirectBuggy = true
      local bOk, nV = pcall(api.entity.InstantiatePrefab, "VEH_Staff_Buggy", "AutotestBuggy", nil,
        TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)),
          Vector3:new(vb.solidX, vb.gy + 0.25, vb.gz)),
        api.entity.NullEntityID, true, {})
      Log("vb_setup: direct VEH_Staff_Buggy ok=" .. tostring(bOk) .. " id=" .. tostring(nV))
      if bOk and nV ~= nil then
        vb.nDirectBuggy = nV
      end
    end
    if vb.nDirectBuggy ~= nil and tWorld.transform:HasTransform(vb.nDirectBuggy) then
      vb.nVehicle = vb.nDirectBuggy
    end
  end

  if vb.nVehicle ~= nil and vb.bGatesReady and nPanels >= 4 then
    -- Warm-up press: the first synthetic W after boot often never reaches the game (window not yet foreground), which
    -- left phase 1's buggy parked. Pressed and released here in Select mode, before any drive is measured.
    Bridge.SendCommand("autotest_drive", {on = "1"})
    Bridge.SendCommand("autotest_drive", {on = "0"})
    vb.bEntered = false
    vb.phase = 1
    vb.bPhaseStarted = false
    vb.maxZ = vb.gz
    vb.prevZ = vb.gz
    vb.maxSpeed = 0
    vb.bCrossedWall = false
    vb.bTeleportedBack = false
    vb.nDriveStart = 0
    Record("vb_setup", vb.bGuestCommitted,
      string.format("veh=%s panels=%d guestCommitted=%s", tostring(vb.nVehicle), nPanels, tostring(vb.bGuestCommitted)))
    SetStage("vb_drive")
  elseif s.nStageTime >= 25.0 then
    Record("vb_setup", false, string.format("veh=%s panels=%d gatesReady=%s",
      tostring(vb.nVehicle), nPanels, tostring(vb.bGatesReady)))
    SetStage("cleanup")
  end
end

-- G3 checks (phases 9 and 10 of vb_drive).
local c_nBorderStartIn = 25.0 -- metres inside the park border; 4 s of throttle covers ~45 m (terrain ends ~11 m past it)
local c_nLaneDZ = 2.0         -- habitat lane off the front wall: clear of the buggies phases 4..6 parked at guestX
local c_nNpcNear = 3.0        -- metres ahead of the buggy centre (front bumper ~2 m) where an NPC pass window opens

-- Phase 10: a zebra (Flag_Animal body on its visual entity) 4 m ahead of the buggy in the test habitat. Phase 11: a
-- hired keeper (crowd agent with a "Character" body, like guests) 7.5 m ahead on open ground.
local SpawnLaneNpc = function(_vb, _nx, _nz)
  local tWorld = api.world.GetWorldAPIs()
  local Vector3 = require("Vector3")
  local Quaternion = require("Quaternion")
  local TransformQ = require("TransformQ")
  local v = Vector3:new(_nx, RaycastGroundY(_nx, _nz, _vb.gy), _nz)
  _vb.tNpc = nil
  if _vb.phase == 10 then
    local bOk, tRes = pcall(function()
      local nHab = tWorld.habitat:GetHabitatContainingPoint(v, true, 3.0)
      return tWorld.facilities:CreateAnimalInHabitatAtTransform(nHab, 0, 1, "Zebra_Plains",
        TransformQ.FromOrPos(Quaternion.Identity, v))
    end)
    _vb.nZebra = bOk and type(tRes) == "table" and (tRes.animalEntityID or tRes.nEntityID or tRes.entityID) or nil
    Log("vb_npc: zebra ok=" .. tostring(bOk) .. " id=" .. tostring(_vb.nZebra) .. (bOk and "" or (" " .. tostring(tRes))))
  else
    _vb.vKeeper = v
    _vb.keeperToken = api.entity.CreateRequestCompletionToken()
    _vb.nKeeper = api.entity.InstantiatePrefab("Keeper", nil, _vb.keeperToken, TransformQ.Identity:WithPos(v),
      nil, nil, {CompletionToken = _vb.keeperToken, IsPreview = true, Suspended = true})
  end
end

-- Zebra: waits for its visual. Keeper: hired the way StaffPlacementMode does (at_animal_staff.lua), 1 s to start walking.
local LaneNpcReady = function(_vb)
  local tWorld = api.world.GetWorldAPIs()
  if _vb.phase == 10 then
    if _vb.nZebraVis == nil and _vb.nZebra ~= nil then
      local bV, nV = pcall(function() return tWorld.animals:GetAnimalVisual(_vb.nZebra) end)
      if bV and nV ~= nil and tWorld.transform:HasTransform(nV) then _vb.nZebraVis = nV end
    end
    if _vb.nZebraVis ~= nil then
      _vb.tNpc = {{sTag = "animal", nEnt = _vb.nZebraVis}}
      return true
    end
  else
    if not _vb.bKeeperPlaced and _vb.nKeeper ~= nil and api.entity.HaveRequestsCompleted(_vb.keeperToken) then
      _vb.bKeeperPlaced = true
      tWorld.transform:SetPosition(_vb.nKeeper, _vb.vKeeper)
      tWorld.staff:SetStaffMemberSuspended(_vb.nKeeper, false)
      _vb.nKeeperAt = s.nStageTime
    end
    if _vb.bKeeperPlaced and (s.nStageTime - _vb.nKeeperAt) >= 1.0 then
      _vb.tNpc = {{sTag = "staff", nEnt = _vb.nKeeper, vPin = _vb.vKeeper}}
      return true
    end
  end
  return (s.nStageTime - (_vb.nEnterAt or 0)) >= 10.0
end

-- Per frame, along the lane direction _vb.nLaneDir (+1 = +X): each NPC's pass window opens when the buggy centre is
-- c_nNpcNear behind it and closes once the centre is 1 m past it. A walking NPC is put back on the lane until then.
-- Collision = the buggy slows down in the window or never passes; push = the NPC moves on ahead of the buggy.
local TrackLaneNpcs = function(_vb, _vx, _vz, _spd)
  local tWorld = api.world.GetWorldAPIs()
  local d = _vb.nLaneDir
  for _, n in ipairs(_vb.tNpc or {}) do
    local bP, vP = pcall(function() return tWorld.transform:CalculateWorldTransform(n.nEnt):GetPos() end)
    if bP and vP ~= nil and not n.bPassed then
      local nx, nz = vP:GetX(), vP:GetZ()
      if n.nX0 == nil and n.vPin ~= nil and d * (n.vPin:GetX() - _vx) > c_nNpcNear then
        tWorld.transform:SetPosition(n.nEnt, n.vPin)
        nx, nz = n.vPin:GetX(), n.vPin:GetZ()
      end
      if n.nX0 == nil and d * (nx - _vx) <= c_nNpcNear then
        n.nX0, n.nZ0, n.nSpd0, n.nMinSpd, n.nPush = nx, nz, _spd, _spd, 0
      end
      if n.nX0 ~= nil then
        n.nMinSpd = math.min(n.nMinSpd, _spd)
        n.nPush = math.max(n.nPush, d * (nx - n.nX0))
        if d * (_vx - nx) > 1.0 then
          n.bPassed, n.nLat = true, math.abs(nz - _vz)
        end
      end
      if _vb.nNextNpcLog == nil or s.nStageTime >= _vb.nNextNpcLog then
        Log(string.format("vb_npc %s car=(%.2f,%.2f) spd=%.2f npc=(%.2f,%.2f)", n.sTag, _vx, _vz, _spd, nx, nz))
      end
    end
  end
  if _vb.nNextNpcLog == nil or s.nStageTime >= _vb.nNextNpcLog then
    _vb.nNextNpcLog = s.nStageTime + 0.1
  end
end

-- In the lane when passed, no braking (min speed >= 70% of the window's entry speed), pushed < 1 m ahead.
local RecordLaneNpc = function(_vb, _sTag)
  local n = (_vb.tNpc or {})[1]
  if n == nil then
    Record("vb_npc_" .. _sTag, false, string.format("not ready: zebra=%s vis=%s keeper=%s placed=%s", tostring(_vb.nZebra),
      tostring(_vb.nZebraVis), tostring(_vb.nKeeper), tostring(_vb.bKeeperPlaced)))
    return
  end
  local bLane = n.bPassed == true and (n.nLat or 99) <= 1.0
  local bNoHit = n.nSpd0 ~= nil and n.nSpd0 > 1.0 and n.nMinSpd >= 0.7 * n.nSpd0
  local bNoPush = (n.nPush or 99) < 1.0
  Record("vb_npc_" .. _sTag, bLane and bNoHit and bNoPush,
    string.format("ent=%s passed=%s lat=%.2f spdIn=%.2f minSpd=%.2f push=%.2fm", tostring(n.nEnt),
      tostring(n.bPassed == true), n.nLat or -1, n.nSpd0 or -1, n.nMinSpd or -1, n.nPush or -1))
end

local StepVBDrive = function()
  local tWorld = api.world.GetWorldAPIs()
  local BaseUIMode = require("Editors.Shared.BaseUIMode")
  local Vector3 = require("Vector3")
  local Quaternion = require("Quaternion")
  local TransformQ = require("TransformQ")
  local vb = s.vb
  if not vb.bEntered then
    vb.bEntered = true
    BaseUIMode.SetNewMode("DriveVehicle", {nVehicle = vb.nVehicle, bThirdPersonCamera = true})
    return
  end
  if not vb.bPhaseStarted then
    if vb.phase == 1 and s.nStageTime < 2.2 then
      return
    end
    if vb.phase >= 4 and s.nStageTime < (vb.nPhaseReadyAt or 0) then
      return
    end
    -- Spawn a fresh stationary buggy for phases 3..10 at the exact test pose.
    if vb.phase >= 3 and vb.nSpawnedPhase ~= vb.phase then
      if vb.nPendingVeh == nil then
        local px, pz, pyaw = vb.guestX - 5.0, vb.wallZ - 2.5, math.pi * 0.5
        if vb.phase == 4 then
          px, pz, pyaw = vb.guestX, vb.wallZ - 6.0, 0
        elseif vb.phase == 5 then
          -- Repro manual driving: start from rest close to the guest door (aligned with 2 m opening)
          px, pz, pyaw = vb.guestX + 0.25, vb.wallZ - 3.2, 0
        elseif vb.phase == 6 then
          -- Repro slow/wait bug: sit right in front of the open guest door for 12.0 s before driving in
          px, pz, pyaw = vb.guestX, vb.wallZ - 2.8, 0
        elseif vb.phase == 7 or vb.phase == 8 then
          -- Open-ground drive facing -Z (away from the habitat enclosure) in separate lanes so Phase 8
          -- never hits Phase 7's parked buggy (Phase 7 = 100% baseline, Phase 8 = 200% boosted).
          px, pz, pyaw = (vb.phase == 7) and (vb.gx - 4.0) or (vb.gx + 4.0), vb.gz - 2.0, math.pi
        elseif vb.phase == 9 then
          -- G3 world border: c_nBorderStartIn metres inside the park border edge nearest the test origin, facing out.
          local vC, vH = tWorld.park:GetParkBoundary()
          local tEdges = {
            {"x", 1, vC:GetX() + vH:GetX()}, {"x", -1, vC:GetX() - vH:GetX()},
            {"z", 1, vC:GetZ() + vH:GetZ()}, {"z", -1, vC:GetZ() - vH:GetZ()},
          }
          local tBest, nBest = nil, math.huge
          for _, e in ipairs(tEdges) do
            local nD = math.abs(e[3] - ((e[1] == "x") and vb.gx or vb.gz))
            if nD < nBest then tBest, nBest = e, nD end
          end
          vb.sBorderAxis, vb.nBorderSign, vb.nBorder = tBest[1], tBest[2], tBest[3]
          local nStart = vb.nBorder - vb.nBorderSign * c_nBorderStartIn
          if vb.sBorderAxis == "x" then
            px, pz, pyaw = nStart, vb.gz - 6.0, vb.nBorderSign * math.pi * 0.5
          else
            px, pz, pyaw = vb.gx, nStart, (vb.nBorderSign > 0) and 0 or math.pi
          end
          vb.nBorderY = RaycastGroundY(px, pz, vb.gy)
          Log(string.format("vb_drive: border edge %s%s at %.1f (%.1f m from origin), start (%.1f,%.1f)",
            vb.nBorderSign > 0 and "+" or "-", vb.sBorderAxis, vb.nBorder, nBest, px, pz))
        elseif vb.phase == 10 then
          -- G3 animal: inside the test habitat, driving +X along a lane through a zebra.
          px, pz, pyaw = vb.gx - 5.5, vb.wallZ + c_nLaneDZ, math.pi * 0.5
          vb.nLaneDir = 1
          SpawnLaneNpc(vb, vb.gx - 1.5, pz)
        elseif vb.phase == 11 then
          -- G3 staff: open ground south-west of the habitat, driving -X through a keeper, nothing solid within reach.
          px, pz, pyaw = vb.gx - 12.0, vb.gz - 6.0, -math.pi * 0.5
          vb.nLaneDir = -1
          SpawnLaneNpc(vb, px - 7.5, pz)
        end
        local py = (vb.phase == 9) and vb.nBorderY or vb.gy
        pcall(BaseUIMode.SetNewMode, "Select")
        local bOk, nV = pcall(api.entity.InstantiatePrefab, "VEH_Staff_Buggy", "AutotestBuggyP" .. tostring(vb.phase), nil,
          TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(pyaw, 0, 0)), Vector3:new(px, py + 0.25, pz)),
          api.entity.NullEntityID, true, {})
        if bOk and nV ~= nil then
          vb.nPendingVeh = nV
          vb.nPendingAt = s.nStageTime
        end
        return
      end
      if not tWorld.transform:HasTransform(vb.nPendingVeh) or (s.nStageTime - (vb.nPendingAt or 0)) < 0.4 then
        return
      end
      vb.nVehicle = vb.nPendingVeh
      vb.nPendingVeh = nil
      vb.tOldVeh = vb.tOldVeh or {}; vb.tOldVeh[vb.phase] = vb.nVehicle -- TEMP probe
      vb.nSpawnedPhase = vb.phase
      BaseUIMode.SetNewMode("DriveVehicle", {nVehicle = vb.nVehicle, bThirdPersonCamera = true})
      vb.nEnterAt = s.nStageTime
      return
    end
    local nEnterWait = (vb.phase == 6) and 12.0 or 0.6
    if vb.phase >= 3 and (s.nStageTime - (vb.nEnterAt or 0)) < nEnterWait then
      return
    end
    if vb.phase >= 10 and not LaneNpcReady(vb) then
      return
    end
    vb.bPhaseStarted = true
    vb.nDriveStart = s.nStageTime
    vb.nNextLog = 0
    vb.maxZ = (vb.phase == 4) and (vb.wallZ - 6.0) or ((vb.phase == 5) and (vb.wallZ - 3.2) or ((vb.phase == 6) and (vb.wallZ - 2.8) or vb.gz))
    vb.prevZ = vb.maxZ
    vb.minZ = vb.gz - 2.0
    vb.prevSpeedZ = vb.gz - 2.0
    vb.nJitterBackSteps = 0
    vb.maxSpeed = 0
    vb.bCrossedWall = false
    vb.bTeleportedBack = false
    Bridge.SendCommand("veh_bounds", {remove = (vb.phase >= 2) and "1" or "0"})
    Bridge.SendCommand("veh_speed", {pct = (vb.phase == 8) and "200" or "100"})
    Bridge.SendCommand("autotest_drive", {on = "1"})
    Log("vb_drive: phase " .. tostring(vb.phase) .. " started (remove=" .. ((vb.phase >= 2) and "1" or "0") .. " spd=" .. ((vb.phase == 8) and "200" or "100") .. " veh=" .. tostring(vb.nVehicle) .. ")")
    return
  end

  local tr = tWorld.transform:CalculateWorldTransform(vb.nVehicle)
  local nElapsed = s.nStageTime - vb.nDriveStart
  if vb.phase == 3 or vb.phase == 4 then
    local Vehicles = require("PZ2Coop.Vehicles")
    local tVS = Vehicles.GetState and Vehicles.GetState() or nil
    if tVS ~= nil and tVS.tAutoOpenGate ~= nil then
      if vb.phase == 3 then vb.bOpenedDuringParallel = true end
      if vb.phase == 4 then vb.bOpenedDuringApproach = true end
    end
  end
  if tr ~= nil then
    local vP = tr:GetPos()
    local vx, vy, vz = vP:GetX(), vP:GetY(), vP:GetZ()
    local spd = (tWorld.vehicles and tWorld.vehicles.GetVehicleSpeed and tWorld.vehicles:GetVehicleSpeed(vb.nVehicle)) or 0
    if spd > vb.maxSpeed then vb.maxSpeed = spd end
    if vz > vb.maxZ then vb.maxZ = vz end
    if vz < (vb.minZ or vz) then vb.minZ = vz end
    if (vb.phase == 7 or vb.phase == 8) and nElapsed > 0.5 then
      -- Driving toward -Z: any backward jump (+Z > 0.05 m) indicates SetTransform rubberbanding/jitter.
      if (vz - (vb.prevSpeedZ or vz)) > 0.05 then
        vb.nJitterBackSteps = (vb.nJitterBackSteps or 0) + 1
      end
    end
    vb.prevSpeedZ = vz
    if (vb.phase == 4 or vb.phase == 6) and nElapsed > 0.3 and ((vb.tHit or {})[vb.phase] or 0) < 4 and (vb.prevSpd or 0) - spd > 1.0 and vz < vb.wallZ + 3.0 then -- TEMP probe: what did the car hit
      vb.tHit = vb.tHit or {}; vb.tHit[vb.phase] = (vb.tHit[vb.phase] or 0) + 1
      local tOut = {}
      pcall(function()
        local p = api.physics
        local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
        for _, k in ipairs({"Flag_Building", "Flag_Scenery", "Flag_NonStaticScenery", "Flag_Prop", "Flag_HabitatBoundary",
            "Flag_Animal", "Flag_Car_OffTrack", "Flag_FirstPersonObstruction", "Flag_Facility", "Flag_Landscape", "Flag_Path"}) do
          local tHits = type(p[k]) == "number" and p.IntersectSphere(nPhys, Vector3:new(vx, vy + 0.8, vz + 2.0), 1.6, p[k])
          if type(tHits) == "table" then
            for _, h in pairs(tHits) do
              local nId = type(h) == "table" and (h.nEntityID or h.entityID) or h
              if nId ~= vb.nVehicle then
                local bN, sN = pcall(api.entity.GetName, nId)
                tOut[#tOut + 1] = string.sub(k, 6) .. ":" .. tostring(nId) .. "=" .. tostring(bN and sN)
              end
            end
          end
        end
      end)
      Log(string.format("vb_hit[p%d] t=%.2f x=%.2f y=%.2f z=%.2f spd %.2f->%.2f %s", vb.phase, nElapsed, vx, vy, vz,
        vb.prevSpd or 0, spd, #tOut > 0 and table.concat(tOut, " ") or "none"))
    end
    vb.prevSpd = spd
    if (vb.phase == 4 or vb.phase == 6) and math.abs(vz - vb.wallZ) < 1.2 and ((vb.tFr or {})[vb.phase] or 0) < 60 then -- TEMP probe
      vb.tFr = vb.tFr or {}; vb.tFr[vb.phase] = (vb.tFr[vb.phase] or 0) + 1
      local tVS = require("PZ2Coop.Vehicles").GetState()
      local nG = tVS and tVS.tAutoOpenGate and tVS.tAutoOpenGate.id
      local sDoor = ""
      if nG then
        for _, sChild in ipairs({"GateModel", "DoorModel", "Model", "Door", "Gate"}) do
          local bC, nChild = pcall(api.entity.FindEntityByName, sChild, nG)
          local tC = bC and nChild and tWorld.transform:CalculateWorldTransform(nChild)
          if tC then sDoor = sDoor .. string.format(" %s=%d y%.2f z%.2f", sChild, nChild, tC:GetPos():GetY(), tC:GetPos():GetZ()) end
        end
      end
      local tOut = {}
      if vy > vb.gy + 0.3 then
        pcall(function()
          local p = api.physics
          local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
          for _, k in ipairs({"Flag_Building", "Flag_Scenery", "Flag_NonStaticScenery", "Flag_Prop", "Flag_HabitatBoundary", "Flag_Facility"}) do
            local tHits = type(p[k]) == "number" and p.IntersectSphere(nPhys, Vector3:new(vx, vy - 0.6, vz), 1.0, p[k])
            if type(tHits) == "table" then
              for _, h in pairs(tHits) do
                local nId = type(h) == "table" and (h.nEntityID or h.entityID) or h
                local bN, sN = pcall(api.entity.GetEntityName, nId)
                tOut[#tOut + 1] = string.sub(k, 6) .. ":" .. tostring(nId) .. "=" .. tostring(bN and sN)
              end
            end
          end
        end)
      end
      Log(string.format("vb_fr[p%d] t=%.2f y=%.2f z=%.2f spd=%.2f gate=%s%s %s", vb.phase, nElapsed, vy, vz, spd, tostring(nG), sDoor,
        table.concat(tOut, " ")))
    end
    if vz > vb.wallZ + 0.5 then vb.bCrossedWall = true end
    if vb.phase == 9 then
      local nOut = vb.nBorderSign * ((vb.sBorderAxis == "x") and vx or vz)
      vb.nMaxOut = math.max(vb.nMaxOut or nOut, nOut)
      vb.nMinY = math.min(vb.nMinY or vy, vy)
    elseif vb.phase >= 10 then
      TrackLaneNpcs(vb, vx, vz, spd)
    end
    if nElapsed > 0.3 and (vb.prevZ - vz) > 5.0 then vb.bTeleportedBack = true end
    vb.prevZ = vz
    vb.lastX, vb.lastY, vb.lastZ = vx, vy, vz
    if nElapsed >= (vb.nNextLog or 0) then
      vb.nNextLog = (vb.nNextLog or 0) + 1.0
      Log(string.format("vb_drive[p%d] t=%.1f x=%.2f z=%.2f dist=%.2f spd=%.2f",
        vb.phase, nElapsed, vx, vz, vb.wallZ - vz, spd))
      if vb.phase == 6 and vb.tOldVeh then -- TEMP probe: where are the parked buggies
        for _, nP in ipairs({4, 5}) do
          local nO = vb.tOldVeh[nP]
          local tO = nO and tWorld.transform:CalculateWorldTransform(nO)
          if tO then
            local vO = tO:GetPos()
            Log(string.format("vb_parked[p6] p%d x=%.2f z=%.2f", nP, vO:GetX(), vO:GetZ()))
          end
        end
      end
    end
  end

  if nElapsed >= 4.0 then
    Bridge.SendCommand("autotest_drive", {on = "0"})
    local nDistToWall = vb.wallZ - vb.maxZ
    local sDetail = string.format("maxZ=%.2f wallZ=%.2f distToWall=%.2fm maxSpd=%.2f crossed=%s teleported=%s",
      vb.maxZ, vb.wallZ, nDistToWall, vb.maxSpeed, tostring(vb.bCrossedWall), tostring(vb.bTeleportedBack))
    if vb.phase == 1 then
      local bReproOk = vb.maxSpeed > 1.0 and nDistToWall > 3.5
      Record("vb_vanilla_repro", bReproOk, sDetail)
      vb.phase = 2
      vb.bPhaseStarted = false
    elseif vb.phase == 2 then
      local bApproachOk = vb.maxSpeed > 1.0 and nDistToWall <= 3.2 and (not vb.bTeleportedBack)
      local bCollisionOk = not vb.bCrossedWall
      Record("vb_fixed_approach", bApproachOk, sDetail)
      Record("vb_fixed_wall_collision", bCollisionOk, sDetail)
      vb.phase = 3
      vb.bPhaseStarted = false
      vb.bOpenedDuringParallel = false
    elseif vb.phase == 3 then
      Record("vb_guest_parallel", not vb.bOpenedDuringParallel and vb.maxSpeed > 1.0,
        string.format("opened=%s maxSpd=%.2f", tostring(vb.bOpenedDuringParallel), vb.maxSpeed))
      vb.phase = 4
      vb.bPhaseStarted = false
      vb.nPhaseReadyAt = s.nStageTime + 0.5
      vb.bOpenedDuringApproach = false
    elseif vb.phase == 4 then
      local bAutoOpen = vb.bOpenedDuringApproach == true
      local bPassedThrough = vb.maxZ > (vb.wallZ + 2.0)
      Record("vb_guest_autoopen", bAutoOpen, string.format("opened=%s maxZ=%.2f wallZ=%.2f", tostring(bAutoOpen), vb.maxZ, vb.wallZ))
      Record("vb_guest_passthrough", bPassedThrough,
        string.format("maxZ=%.2f wallZ=%.2f maxSpd=%.2f", vb.maxZ, vb.wallZ, vb.maxSpeed))
      vb.phase = 5
      vb.bPhaseStarted = false
      vb.nPhaseReadyAt = s.nStageTime + 0.5
    elseif vb.phase == 5 then
      local bPassedFromStop = vb.maxZ > (vb.wallZ + 2.0)
      Record("vb_guest_from_stop", bPassedFromStop,
        string.format("maxZ=%.2f wallZ=%.2f maxSpd=%.2f", vb.maxZ, vb.wallZ, vb.maxSpeed))
      vb.phase = 6
      vb.bPhaseStarted = false
      vb.nPhaseReadyAt = s.nStageTime + 0.5
    elseif vb.phase == 6 then
      local bPassedAfterWait = vb.maxZ > (vb.wallZ + 2.0)
      Record("vb_guest_wait_and_enter", bPassedAfterWait,
        string.format("maxZ=%.2f wallZ=%.2f maxSpd=%.2f", vb.maxZ, vb.wallZ, vb.maxSpeed))
      vb.phase = 7
      vb.bPhaseStarted = false
      vb.nPhaseReadyAt = s.nStageTime + 0.5
    elseif vb.phase == 7 then
      vb.nBaseMaxSpd = vb.maxSpeed
      vb.nBaseDist = (vb.gz - 2.0) - (vb.minZ or (vb.gz - 2.0))
      vb.phase = 8
      vb.bPhaseStarted = false
      vb.nPhaseReadyAt = s.nStageTime + 0.5
    elseif vb.phase == 8 then
      local nBoostMaxSpd = vb.maxSpeed
      local nBoostDist = (vb.gz - 2.0) - (vb.minZ or (vb.gz - 2.0))
      local nBaseSpd = vb.nBaseMaxSpd or 0
      local nRatio = nBaseSpd > 0.5 and (nBoostMaxSpd / nBaseSpd) or 0
      local bFaster = nBaseSpd > 2.0 and nRatio >= 1.45 and nBoostDist > (vb.nBaseDist or 0) * 1.25
      local bSmooth = (vb.nJitterBackSteps or 0) == 0
      Record("vb_speed_mult_2x", bFaster and bSmooth,
        string.format("baseSpd=%.2f boostSpd=%.2f ratio=%.2fx baseDist=%.1fm boostDist=%.1fm jitterBack=%d",
          nBaseSpd, nBoostMaxSpd, nRatio, vb.nBaseDist or 0, nBoostDist, vb.nJitterBackSteps or 0))
      Bridge.SendCommand("veh_speed", {pct = "100"})
      vb.phase = 9
      vb.bPhaseStarted = false
      vb.nPhaseReadyAt = s.nStageTime + 0.5
    elseif vb.phase == 9 then
      -- The centre stops at or before the border line (front bumper ~2 m past it at most), close to it, and on the map.
      local nBorderOut = vb.nBorderSign * vb.nBorder
      local nMaxOut = vb.nMaxOut or -math.huge
      local bReached = nMaxOut >= nBorderOut - 6.0
      local bStopped = nMaxOut <= nBorderOut
      local bOnMap = (vb.nMinY or -math.huge) >= (vb.nBorderY or vb.gy) - 3.0
      Record("vb_world_border", vb.maxSpeed > 1.0 and bReached and bStopped and bOnMap,
        string.format("edge=%s%s border=%.1f maxOut=%.2f past=%.2fm minY=%.2f groundY=%.2f maxSpd=%.2f",
          vb.nBorderSign > 0 and "+" or "-", vb.sBorderAxis, nBorderOut, nMaxOut, nMaxOut - nBorderOut,
          vb.nMinY or 0, vb.nBorderY or 0, vb.maxSpeed))
      vb.phase = 10
      vb.bPhaseStarted = false
      vb.nPhaseReadyAt = s.nStageTime + 0.5
    elseif vb.phase == 10 then
      RecordLaneNpc(vb, "animal")
      vb.phase = 11
      vb.bPhaseStarted = false
      vb.nPhaseReadyAt = s.nStageTime + 0.5
    else
      RecordLaneNpc(vb, "staff")
      pcall(BaseUIMode.SetNewMode, "Select")
      SetStage("cleanup")
    end
  end
end

  return {
    vb_setup = StepVBSetup,
    vb_drive = StepVBDrive,
  }
end
