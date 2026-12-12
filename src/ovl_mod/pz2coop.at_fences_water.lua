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

local StepFWInspect = function()
  local tWorld = api.world.GetWorldAPIs()
  local gt = tWorld.gameterrain
  local tLakes = gt:GetAllLakes() or {}
  local tHabs = (tWorld.facilities and tWorld.facilities:GetAllHabitatsEntityIDs()) or {}
  local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
  local cx, cz = vCam:GetX(), vCam:GetZ()
  -- Find a clear open flat spot where BOTH (tx, tz) AND loopback mirror (tx + 50, tz) have zero fences & zero water.
  local Vector3 = require("Vector3")
  local gx, gy, gz = cx, RaycastGroundY(cx, cz, 0), cz
  -- {-60, 0} first: the +50 m mirror must stay inside the playable area (like mirror_place). At the camera
  -- spot the mirror habitat was refused bOutsidePlayableArea,bObstructed (probe fence_bp_variants, 2026-11-30).
  -- No paths either: a wall across one is refused bMalformedPathPart_HabitatBoundary (Career Zoo 2, 2026-11-30).
  local NoPaths = function(_x, _y, _z)
    local tHits = tWorld.spatial:CylinderQuery(Vector3:new(_x, _y - 10, _z), Vector3:new(_x, _y + 20, _z), 18,
      tWorld.spatial.Flag_Path, 0, 10) or {}
    return #tHits == 0
  end
  local tOffs = {{-60, 0}, {0, 0}, {40, 0}, {-40, 0}, {0, 40}, {0, -40}, {-80, 40}, {80, 40}, {-80, -40}, {0, 80}, {0, -80}, {-120, 0}, {60, -80}}
  for ox = -240, 160, 40 do -- busy (Career) zoos: a wider grid, still west-biased for the +50 m mirror
    for oz = -200, 200, 40 do
      table.insert(tOffs, {ox, oz})
    end
  end
  local bClear = false
  for _, tOff in ipairs(tOffs) do
    local tx, tz = cx + tOff[1], cz + tOff[2]
    local ty = RaycastGroundY(tx, tz, nil)
    local tyM = RaycastGroundY(tx + 50, tz, nil)
    if ty ~= nil and tyM ~= nil and math.abs(ty - tyM) < 0.3 then
      local np, nl = CountFenceInBox(tx + 4, ty, tz + 4, 18)
      local npM, nlM = CountFenceInBox(tx + 54, tyM, tz + 4, 18)
      local tNearLakes = gt:FindLakesWithSphereCheck(Vector3:new(tx + 4, ty, tz + 4), 20) or {}
      local tNearLakesM = gt:FindLakesWithSphereCheck(Vector3:new(tx + 54, tyM, tz + 4), 20) or {}
      if np == 0 and nl == 0 and npM == 0 and nlM == 0 and #tNearLakes == 0 and #tNearLakesM == 0 and
          NoPaths(tx + 6, ty, tz + 6) and NoPaths(tx + 56, tyM, tz + 6) then
        gx, gy, gz, bClear = tx, ty, tz, true
        break
      end
    end
  end
  s.fw = {gx = gx, gy = gy, gz = gz, lakes = tLakes, sent = false, stepTime = 0}
  -- clear=false: no free spot, the cases below run on top of existing builds and their counts are not clean.
  local sLakeDetail = "clear=" .. tostring(bClear) .. " lakes=" .. #tLakes .. " habs=" .. #tHabs
  if #tLakes > 0 then
    local id = tLakes[1]
    local vFill = gt:FindLakeRefillPoint(id)
    local tProps = gt:GetLakeRespawnProperties(id)
    local vMin, vMax = nil, nil
    pcall(function() vMin, vMax = gt:GetLakeAABB(id) end)
    local tKeys = {}
    if type(tProps) == "table" then
      for k, v in pairs(tProps) do
        table.insert(tKeys, tostring(k) .. "=" .. type(v))
      end
      table.sort(tKeys)
    end
    s.fw.lake0 = {id = id, vFill = vFill, tProps = tProps, vMin = vMin, vMax = vMax}
    sLakeDetail = sLakeDetail .. " lake1_props={" .. table.concat(tKeys, ",") .. "}"
  end
  Log(string.format("fw_inspect: clear=(%.1f,%.1f,%.1f) %s", gx, gy, gz, sLakeDetail))
  Record("fw_inspect", true, sLakeDetail)
  SetStage("fw_single_post")
end

local StepFWSinglePost = function()
  local RegionSync = require("PZ2Coop.RegionSync")
  local fw = s.fw
  local tx, tz = fw.gx, fw.gz
  local ty = RaycastGroundY(tx, tz, fw.gy)
  if not fw.sent then
    fw.sent = true
    -- Send with ox=5000 (loopback shift) to verify Unpack shifts vPos but NOT vDir.
    local p1 = MakePost(tx - 50, ty, tz, 0, 1, "Brick_Red", 2.5)
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", mode = "pieces", n = 1, ox = 5000,
        x0 = math.floor((tx - 55) * 100), y0 = math.floor((ty - 2) * 100), z0 = math.floor((tz - 5) * 100),
        x1 = math.floor((tx - 45) * 100), y1 = math.floor((ty + 6) * 100), z1 = math.floor((tz + 5) * 100),
        posts = Arr(p1), panels = Arr(),
      },
    })
    return
  end
  local nPosts, nPanels = CountFenceInBox(tx, ty, tz, 6)
  if nPosts >= 1 or s.nStageTime >= 8.0 then
    Record("fw_single_post", nPosts >= 1, string.format("posts=%d panels=%d (t=%.1fs)", nPosts, nPanels, s.nStageTime))
    fw.sent = false
    SetStage("fw_open_wall")
  end
end

local StepFWOpenWall = function()
  local RegionSync = require("PZ2Coop.RegionSync")
  local fw = s.fw
  local tx, tz = fw.gx, fw.gz
  local ty1 = RaycastGroundY(tx, tz, fw.gy)
  local ty2 = RaycastGroundY(tx + 4, tz, fw.gy)
  local ty3 = RaycastGroundY(tx + 8, tz + 2, fw.gy)
  if not fw.sent then
    fw.sent = true
    local p1 = MakePost(tx - 50, ty1, tz, 1, 0, "Brick_Red", 2.5)
    local p2 = MakePost(tx - 46, ty2, tz, 1, 0, "Brick_Red", 2.5)
    local p3 = MakePost(tx - 42, ty3, tz + 2, 0.9, 0.43, "Brick_Red", 2.5)
    local pan1 = MakePanel(1, 2, p1, p2, "Brick_Red")
    local pan2 = MakePanel(2, 3, p2, p3, "Brick_Red")
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", mode = "pieces", n = 5, ox = 5000,
        x0 = math.floor((tx - 52) * 100), y0 = math.floor((ty1 - 4) * 100), z0 = math.floor((tz - 3) * 100),
        x1 = math.floor((tx - 39) * 100), y1 = math.floor((ty1 + 6) * 100), z1 = math.floor((tz + 5) * 100),
        posts = Arr(p1, p2, p3), panels = Arr(pan1, pan2),
      },
    })
    return
  end
  local nPosts, nPanels, nHabs, tPosts, tPanels = CountFenceInBox(tx + 4, ty1, tz + 1, 10)
  if (nPosts >= 3 and nPanels >= 2) or s.nStageTime >= 10.0 then
    -- Log real panel GetAllData keys from retail engine
    for _, oPan in pairs(tPanels) do
      local tK = {}
      for k, v in pairs(oPan:GetAllData() or {}) do
        table.insert(tK, tostring(k) .. "=" .. type(v))
      end
      table.sort(tK)
      Log("fw_open_wall retail panel keys: " .. table.concat(tK, ","))
      break
    end
    Record("fw_open_wall", nPosts >= 3 and nPanels >= 2,
      string.format("posts=%d panels=%d habs=%d (t=%.1fs)", nPosts, nPanels, nHabs, s.nStageTime))
    -- PHY-01: walking (first/third person) must not pass through the friend's wall. Sweep across the middle of
    -- panel 1 (z = tz, x tx..tx+4) at eye height, through the walking collision the player uses and through the
    -- vanilla physics sweep alone (measurement: shows whether the wall has a physics collider).
    local WalkingCamera = require("Components.Cameras.WalkingCamera")
    local Vector3 = require("Vector3")
    local nEye = ty1 + WalkingCamera.GetDefaultWalkingHeight()
    local vA, vB = Vector3:new(tx + 2, nEye, tz - 1.6), Vector3:new(tx + 2, nEye, tz + 1.6)
    local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
    local nFlags = WalkingCamera.GetCollisionFlags(true)
    local bW, vW = pcall(WalkingCamera.SweepAndSlide, nPhys, vA, vB, nFlags, 0.15, 4)
    local fnOrig = rawget(WalkingCamera, "__PZ2CoopOriginalSweep") or WalkingCamera.SweepAndSlide
    local bV, vV = pcall(fnOrig, nPhys, vA, vB, nFlags, 0.15, 4)
    local nWalkZ = bW and vW ~= nil and vW:GetZ() - tz or nil
    local nPhysZ = bV and vV ~= nil and vV:GetZ() - tz or nil
    Record("fw_wall_walk_block", nPanels >= 2 and nWalkZ ~= nil and nWalkZ < 0,
      string.format("walkZ=%s physZ=%s (wall at 0, start -1.60, goal +1.60) panels=%d",
        nWalkZ and string.format("%.2f", nWalkZ) or tostring(vW), nPhysZ and string.format("%.2f", nPhysZ) or tostring(vV), nPanels))
    fw.sent = false
    SetStage("fw_delete_open")
  end
end

local StepFWDeleteOpen = function()
  local RegionSync = require("PZ2Coop.RegionSync")
  local fw = s.fw
  local tx, tz = fw.gx, fw.gz
  local ty = RaycastGroundY(tx, tz, fw.gy)
  if not fw.sent then
    fw.sent = true
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", n = 0, ox = 5000,
        x0 = math.floor((tx - 53) * 100), y0 = math.floor((ty - 5) * 100), z0 = math.floor((tz - 4) * 100),
        x1 = math.floor((tx - 38) * 100), y1 = math.floor((ty + 8) * 100), z1 = math.floor((tz + 6) * 100),
      },
    })
    return
  end
  local nPosts, nPanels = CountFenceInBox(tx + 4, ty, tz + 1, 10)
  if (nPosts == 0 and nPanels == 0) or s.nStageTime >= 8.0 then
    Record("fw_delete_open", nPosts == 0 and nPanels == 0,
      string.format("remaining posts=%d panels=%d (t=%.1fs)", nPosts, nPanels, s.nStageTime))
    fw.sent = false
    SetStage("fw_closed_loop")
  end
end

local StepFWClosedLoop = function()
  local RegionSync = require("PZ2Coop.RegionSync")
  local fw = s.fw
  local tx, tz = fw.gx, fw.gz
  local y1 = RaycastGroundY(tx, tz, fw.gy)
  local y2 = RaycastGroundY(tx + 8, tz, fw.gy)
  local y3 = RaycastGroundY(tx + 8, tz + 8, fw.gy)
  local y4 = RaycastGroundY(tx, tz + 8, fw.gy)
  if not fw.sent then
    fw.sent = true
    local p1 = MakePost(tx - 50, y1, tz, 1, 0, "Brick_Red", 2.5)
    local p2 = MakePost(tx - 42, y2, tz, 0, 1, "Brick_Red", 2.5)
    local p3 = MakePost(tx - 42, y3, tz + 8, -1, 0, "Brick_Red", 2.5)
    local p4 = MakePost(tx - 50, y4, tz + 8, 0, -1, "Brick_Red", 2.5)
    local pan1 = MakePanel(1, 2, p1, p2, "Brick_Red")
    local pan2 = MakePanel(2, 3, p2, p3, "Brick_Red")
    local pan3 = MakePanel(3, 4, p3, p4, "Brick_Red")
    local pan4 = MakePanel(4, 1, p4, p1, "Brick_Red")
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", mode = "pieces", n = 8, ox = 5000,
        x0 = math.floor((tx - 53) * 100), y0 = math.floor((y1 - 5) * 100), z0 = math.floor((tz - 3) * 100),
        x1 = math.floor((tx - 39) * 100), y1 = math.floor((y1 + 8) * 100), z1 = math.floor((tz + 11) * 100),
        posts = Arr(p1, p2, p3, p4), panels = Arr(pan1, pan2, pan3, pan4),
      },
    })
    return
  end
  local nPosts, nPanels, nHabs = CountFenceInBox(tx + 4, y1, tz + 4, 12)
  if (nPosts >= 4 and nPanels >= 4) or s.nStageTime >= 10.0 then
    Record("fw_closed_loop", nPosts >= 4 and nPanels >= 4,
      string.format("posts=%d panels=%d habs=%d (t=%.1fs)", nPosts, nPanels, nHabs, s.nStageTime))
    fw.sent = false
    SetStage("fw_habitat_gate_blueprint")
  end
end

-- Place a habitat gate on the closed loop to form a real Habitat entity, then test full loopback
-- RegionSync send (blueprint save) -> receive (+50 m blueprint place) + clean delete!
local StepFWHabitatGateBlueprint = function()
  local BuildSync = require("PZ2Coop.BuildSync")
  local RegionSync = require("PZ2Coop.RegionSync")
  local Vector3 = require("Vector3")
  local fw = s.fw
  local tx, tz = fw.gx, fw.gz
  local y1 = RaycastGroundY(tx, tz, fw.gy)
  -- Wait 4.0 s so both RegionSync's 5.0 s startup window and 1.5 s post-apply ignore window have expired.
  if not fw.gatePhase then
    if s.nStageTime < 4.0 then
      return
    end
    fw.gatePhase = "placing_gate"
    -- Turn loopback ON so creating the gate triggers RegionSync's real local detection -> blueprint send -> +50m mirror!
    Bridge.SetLoopback(true)
    BuildSync.QueueJob(function()
      local tWorld = api.world.GetWorldAPIs()
      local api_hb = tWorld.habitatboundary
      -- Career tutorial refuses habitat gates (bTutorialPlacementInvalid); lift it for this test placement only.
      local bTut = tWorld.editors:GetIsTutorialActive() == true
      if bTut then tWorld.editors:SetIsTutorialActive(false) end
      local h = tWorld.editors:CreateUndoOperationsHierarchy()
      pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
      h:SetPerformTerrainModificationsModifyVolumes(false)
      local op = h:GetTerrainEditOperation()
      tWorld.gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
        tWorld.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
      tWorld.gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
      local cl = h:GetHabitatBoundaryChangeList()
      h:BeginVolumeModificationsBlock()
      local vGate = Vector3:new(tx + 4, RaycastGroundY(tx + 4, tz, y1), tz)
      local tEditData = {
        oHabitatBoundaryChangeList = cl,
        vPlacePoint = vGate,
        vFacingDirection = Vector3:new(0, 0, -1),
        vRayStart = Vector3:new(tx + 4, y1 + 20, tz),
        vRayDir = Vector3:new(0, -1, 0),
        nSmoothness = 0,
        nPanelMode = 0,
        nHeightAngleStart = 0,
        nHeightAngleEnd = 0,
        nWindowCutDistFromBase = 0,
        nWindowCutDistFromTop = 0,
        nBoundaryExtraFlags = 0,
        nTopRelativeHeight = 2.5,
        nTopWorldHeight = vGate:GetY() + 2.5,
        bTopHeightWorldRelative = false,
        bBottomHeightWorldRelative = false,
        bUseHeightDeadZones = false,
        nDeadZoneRange = 0.25,
        bAlignMultiSelectHeights = false,
        sBoundaryType = "Brick_Red",
        sHabitatType = "Standard",
      }
      local bOk, sRes = pcall(function()
        return api_hb:PlaceAttachableProp("habitatgate", tEditData)
      end)
      cl:RefreshAdjacentPosts()
      h:EndVolumeModificationsBlock()
      api_hb:AddCashDeltaOperation(cl, false)
      Log("fw_gate: PlaceAttachableProp ok=" .. tostring(bOk) .. " res=" .. tostring(sRes))
      local undo = api.undo
      local busyToken, previewToken = undo.PreviewChangeList(h:GetFullUndoChangeList())
      while not undo.IsOperationComplete(busyToken) do coroutine.yield() end
      h:BeginVolumeModificationsBlock()
      h:SetPerformTerrainModificationsModifyVolumes(true)
      h:EndVolumeModificationsBlock()
      local bCan = undo.CanCommitPreview(previewToken)
      while bCan == nil do coroutine.yield() bCan = undo.CanCommitPreview(previewToken) end
      local sWhy = ""
      if not bCan then
        local bR, tR = pcall(undo.GetCommitFailReasons, previewToken)
        local tN = {}
        for k, v in pairs(bR and type(tR) == "table" and tR or {}) do
          if v then table.insert(tN, tostring(k)) end
        end
        sWhy = " reasons=" .. (#tN > 0 and table.concat(tN, ",") or "unknown")
      end
      local wt = bCan and undo.CommitPreview(previewToken) or undo.CancelPreview(previewToken)
      while not undo.IsOperationComplete(wt) do coroutine.yield() end
      undo.Checkpoint({sMode = "PZ2CoopTest"})
      Log("fw_gate: commit=" .. tostring(bCan) .. sWhy)
      if bTut then tWorld.editors:SetIsTutorialActive(true) end
    end)
    return
  end
  local nPosts1, nPanels1, nHabs1 = CountFenceInBox(tx + 4, y1, tz + 4, 12)
  local nPosts2, nPanels2, nHabs2 = CountFenceInBox(tx + 54, RaycastGroundY(tx + 54, tz + 4, y1), tz + 4, 14)
  -- The friend's copy must be the whole habitat, not just a habitat: same posts and panels as the original
  -- (first PASS counted mirror posts=2 panels=1 the moment the habitat formed). Up to 6 s for the walls to land.
  if nHabs1 >= 1 and nHabs2 >= 1 and fw.nHabsAt == nil then
    fw.nHabsAt = s.nStageTime
  end
  local bSame = nHabs1 >= 1 and nHabs2 >= 1 and nPosts2 == nPosts1 and nPanels2 == nPanels1
  if bSame or (fw.nHabsAt ~= nil and s.nStageTime - fw.nHabsAt >= 6.0) or s.nStageTime >= 18.0 then
    fw.nHabsAt = nil
    Bridge.SetLoopback(false)
    -- Measurement: panels the original habitat lists now (a habitat blueprint saves only these).
    pcall(function()
      local tW = api.world.GetWorldAPIs()
      for _, nEnt in pairs(tW.facilities:GetAllHabitatsEntityIDs() or {}) do
        local nId, n = tW.habitat:GetHabitatIDFromEntityID(nEnt), 0
        for _ in pairs(tW.habitatboundary:GetBoundaryObjectsForHabitat(nId).tPanels or {}) do n = n + 1 end
        Log("fw_gate: habitat " .. tostring(nId) .. " lists " .. n .. " panels at record time")
      end
    end)
    Record("fw_habitat_gate_blueprint", bSame,
      string.format("orig(posts=%d panels=%d habs=%d) mirror+50m(posts=%d panels=%d habs=%d) t=%.1fs",
        nPosts1, nPanels1, nHabs1, nPosts2, nPanels2, nHabs2, s.nStageTime))
    -- Clean up both original and mirrored habitats
    for _, nOff in ipairs({0, 50}) do
      RegionSync.OnPacket({
        nType = 0x22,
        tData = {
          k = "fence", n = 0, ox = 0,
          x0 = math.floor((tx + nOff - 4) * 100), y0 = math.floor((y1 - 5) * 100), z0 = math.floor((tz - 4) * 100),
          x1 = math.floor((tx + nOff + 14) * 100), y1 = math.floor((y1 + 8) * 100), z1 = math.floor((tz + 14) * 100),
        },
      })
    end
    fw.sent = false
    SetStage("fw_curved_wall")
  end
end

local StepFWCurvedWall = function()
  local RegionSync = require("PZ2Coop.RegionSync")
  local fw = s.fw
  -- Place curved glass wall at tz + 20 so it doesn't collide with the queued cleanup at tz.
  local tx, tz = fw.gx, fw.gz + 20
  local y1 = RaycastGroundY(tx, tz, fw.gy)
  local y2 = RaycastGroundY(tx + 6, tz + 4, fw.gy)
  if not fw.sent then
    fw.sent = true
    local p1 = MakePost(tx - 50, y1, tz, 1, 0, "Glass", 3.0)
    local p2 = MakePost(tx - 44, y2, tz + 4, 0, 1, "Glass", 3.0)
    local pan = MakePanel(1, 2, p1, p2, "Glass")
    pan.f.nSmoothness = 1
    pan.v.vDirStart = Arr(1, 0, 0)
    pan.v.vDirEnd = Arr(0, 1, 0)
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", mode = "pieces", n = 3, ox = 5000,
        x0 = math.floor((tx - 53) * 100), y0 = math.floor((y1 - 4) * 100), z0 = math.floor((tz - 3) * 100),
        x1 = math.floor((tx - 41) * 100), y1 = math.floor((y1 + 7) * 100), z1 = math.floor((tz + 7) * 100),
        posts = Arr(p1, p2), panels = Arr(pan),
      },
    })
    return
  end
  local nPosts, nPanels = CountFenceInBox(tx + 3, y1, tz + 2, 10)
  if (nPosts >= 2 and nPanels >= 1) or s.nStageTime >= 8.0 then
    Record("fw_curved_wall", nPosts >= 2 and nPanels >= 1,
      string.format("curved glass posts=%d panels=%d (t=%.1fs)", nPosts, nPanels, s.nStageTime))
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", n = 0, ox = 5000,
        x0 = math.floor((tx - 53) * 100), y0 = math.floor((y1 - 4) * 100), z0 = math.floor((tz - 3) * 100),
        x1 = math.floor((tx - 41) * 100), y1 = math.floor((y1 + 7) * 100), z1 = math.floor((tz + 7) * 100),
      },
    })
    fw.sent = false
    fw.nullPhase = nil
    SetStage("fw_null_barrier")
  end
end

-- BLD-16: create a real local open "Null" barrier (3 posts, 2 panels, nMaxDurability = 0.0 as in DB),
-- let RegionSync detect -> send -> loopback mirror +50 m, and verify posts/panels/sBoundaryType="Null" on mirror.
local StepFWNullBarrier = function()
  local BuildSync = require("PZ2Coop.BuildSync")
  local RegionSync = require("PZ2Coop.RegionSync")
  local Vector3 = require("Vector3")
  local fw = s.fw
  -- Reuse the fw_inspect-verified clear spot (fw_habitat_gate_blueprint already demolished its loop there).
  local tx, tz = fw.gx, fw.gz
  local y1 = RaycastGroundY(tx, tz, fw.gy)
  local y2 = RaycastGroundY(tx + 4, tz, fw.gy)
  local y3 = RaycastGroundY(tx + 8, tz, fw.gy)
  if not fw.nullPhase then
    if s.nStageTime < 1.5 then
      return
    end
    fw.nullPhase = "placing"
    Bridge.SetLoopback(true)
    BuildSync.QueueJob(function()
      local tWorld = api.world.GetWorldAPIs()
      local api_hb = tWorld.habitatboundary
      local bTut = tWorld.editors:GetIsTutorialActive() == true -- Career tutorial refuses placements
      if bTut then tWorld.editors:SetIsTutorialActive(false) end
      local h = tWorld.editors:CreateUndoOperationsHierarchy()
      pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
      h:SetPerformTerrainModificationsModifyVolumes(false)
      local op = h:GetTerrainEditOperation()
      tWorld.gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
        tWorld.gameterrain.CheckLakesMode_Off or 0, false)
      local cl = h:GetHabitatBoundaryChangeList()
      h:BeginVolumeModificationsBlock()
      local p1 = api_hb:CreateNewControlPost()
      p1:FillData({vPos = Vector3:new(tx, y1, tz), vDir = Vector3:new(1, 0, 0), sBoundaryType = "Null", nWorldHeight = y1 + 2.5})
      cl:AddControlPost(p1)
      local p2 = api_hb:CreateNewControlPost()
      p2:FillData({vPos = Vector3:new(tx + 4, y2, tz), vDir = Vector3:new(1, 0, 0), sBoundaryType = "Null", nWorldHeight = y2 + 2.5})
      cl:AddControlPost(p2)
      local p3 = api_hb:CreateNewControlPost()
      p3:FillData({vPos = Vector3:new(tx + 8, y3, tz), vDir = Vector3:new(1, 0, 0), sBoundaryType = "Null", nWorldHeight = y3 + 2.5})
      cl:AddControlPost(p3)
      local pan1 = api_hb:CreateNewPanel()
      pan1:FillData({vBasePosStart = Vector3:new(tx, y1, tz), vDirStart = Vector3:new(1, 0, 0), nWorldHeightStart = y1 + 2.5,
        oStartControlPost = p1, vBasePosEnd = Vector3:new(tx + 4, y2, tz), vDirEnd = Vector3:new(1, 0, 0), nWorldHeightEnd = y2 + 2.5,
        oEndControlPost = p2, nPanelMode = 1, nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0,
        nWindowCutDistFromTop = 0, nRandomUVLengthOffset = 0, nBoundaryExtraFlags = 0, sBoundaryType = "Null",
        bHabitatWall = true, nSmoothness = 0, nMaxDurability = 0.0})
      cl:AddPanel(pan1)
      local pan2 = api_hb:CreateNewPanel()
      pan2:FillData({vBasePosStart = Vector3:new(tx + 4, y2, tz), vDirStart = Vector3:new(1, 0, 0), nWorldHeightStart = y2 + 2.5,
        oStartControlPost = p2, vBasePosEnd = Vector3:new(tx + 8, y3, tz), vDirEnd = Vector3:new(1, 0, 0), nWorldHeightEnd = y3 + 2.5,
        oEndControlPost = p3, nPanelMode = 1, nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0,
        nWindowCutDistFromTop = 0, nRandomUVLengthOffset = 0, nBoundaryExtraFlags = 0, sBoundaryType = "Null",
        bHabitatWall = true, nSmoothness = 0, nMaxDurability = 0.0})
      cl:AddPanel(pan2)
      cl:RefreshAdjacentPosts()
      h:EndVolumeModificationsBlock()
      api_hb:AddCashDeltaOperation(cl, false)
      local undo = api.undo
      local busyToken, previewToken = undo.PreviewChangeList(h:GetFullUndoChangeList())
      while not undo.IsOperationComplete(busyToken) do coroutine.yield() end
      local bCan = undo.CanCommitPreview(previewToken)
      while bCan == nil do coroutine.yield(); bCan = undo.CanCommitPreview(previewToken) end
      local wt = bCan and undo.CommitPreview(previewToken) or undo.CancelPreview(previewToken)
      while not undo.IsOperationComplete(wt) do coroutine.yield() end
      undo.Checkpoint({sMode = "PZ2CoopTest"})
      fw.nullCommitted = bCan == true
      if bTut then tWorld.editors:SetIsTutorialActive(true) end
    end)
    return
  end
  local nP1, nW1 = CountFenceInBox(tx + 4, y1, tz, 10)
  local nP2, nW2, _, tMirPosts, tMirPanels = CountFenceInBox(tx + 54, RaycastGroundY(tx + 54, tz, y1), tz, 10)
  local nNullPosts, nNullPanels, nHabWalls = 0, 0, 0
  for _, oP in pairs(tMirPosts or {}) do
    local d = oP:GetAllData()
    if d ~= nil and d.sBoundaryType == "Null" then nNullPosts = nNullPosts + 1 end
  end
  for _, oW in pairs(tMirPanels or {}) do
    local d = oW:GetAllData()
    if d ~= nil and d.sBoundaryType == "Null" then
      nNullPanels = nNullPanels + 1
      if d.bHabitatWall == true then nHabWalls = nHabWalls + 1 end
    end
  end
  local bOk = fw.nullCommitted == true and nP1 == 3 and nW1 == 2 and nP2 == 3 and nW2 == 2 and
    nNullPosts == 3 and nNullPanels == 2 and nHabWalls == 2
  if bOk or s.nStageTime >= 12.0 then
    Bridge.SetLoopback(false)
    Record("fw_null_barrier", bOk,
      string.format("local=%d/%d mirror=%d/%d null=%d/%d habWall=%d (t=%.1fs)",
        nP1, nW1, nP2, nW2, nNullPosts, nNullPanels, nHabWalls, s.nStageTime))
    -- Clean up both local and mirror Null barriers
    RegionSync.OnPacket({nType = 0x22, tData = {k = "fence", n = 0, ox = 0,
      x0 = math.floor((tx - 3) * 100), y0 = math.floor((y1 - 4) * 100), z0 = math.floor((tz - 3) * 100),
      x1 = math.floor((tx + 11) * 100), y1 = math.floor((y1 + 7) * 100), z1 = math.floor((tz + 3) * 100)}})
    RegionSync.OnPacket({nType = 0x22, tData = {k = "fence", n = 0, ox = 5000,
      x0 = math.floor((tx - 3) * 100), y0 = math.floor((y1 - 4) * 100), z0 = math.floor((tz - 3) * 100),
      x1 = math.floor((tx + 11) * 100), y1 = math.floor((y1 + 7) * 100), z1 = math.floor((tz + 3) * 100)}})
    fw.sent = false
    SetStage("fw_water_roundtrip")
  end
end

local StepFWWaterRoundtrip = function()
  local WaterSync = require("PZ2Coop.WaterSync")
  local fw = s.fw
  local gt = api.world.GetWorldAPIs().gameterrain
  if fw.lake0 == nil or fw.lake0.vFill == nil then
    Record("fw_water_roundtrip", false, "no existing lake in baseline zoo to test remove+add")
    SetStage("cleanup")
    return
  end
  local vFill = fw.lake0.vFill
  local xCm = math.floor(vFill:GetX() * 100 + 0.5)
  local yCm = math.floor(vFill:GetY() * 100 + 0.5)
  local zCm = math.floor(vFill:GetZ() * 100 + 0.5)
  if not fw.waterPhase then
    fw.waterPhase = "removing"
    fw.lakesBefore = #(gt:GetAllLakes() or {})
    WaterSync.OnPacket({
      nType = 0x22,
      tData = {k = "water", op = "remove", x = xCm, y = yCm, z = zCm},
    })
    Log(string.format("fw_water: removing lake at (%.1f,%.1f,%.1f), count=%d", xCm/100, yCm/100, zCm/100, fw.lakesBefore))
    return
  end
  local nNow = #(gt:GetAllLakes() or {})
  if fw.waterPhase == "removing" then
    if nNow < fw.lakesBefore or s.nStageTime >= 8.0 then
      fw.removedOk = nNow < fw.lakesBefore
      fw.waterPhase = "adding"
      fw.addStart = s.nStageTime
      local p = fw.lake0.tProps or {}
      local PackProps = function(_t)
        if type(_t) ~= "table" then return nil end
        local tOut = {}
        for k, v in pairs(_t) do
          local bV, vx, vy, vz = pcall(function() return v:GetX(), v:GetY(), v:GetZ() end)
          if bV and type(vx) == "number" then
            tOut[k] = Arr(vx, vy, vz)
          elseif type(v) == "number" or type(v) == "boolean" or type(v) == "string" then
            tOut[k] = v
          end
        end
        return next(tOut) ~= nil and tOut or nil
      end
      WaterSync.OnPacket({
        nType = 0x22,
        tData = {
          k = "water", op = "add", x = xCm, y = yCm, z = zCm,
          prefab = p.sPrefabName, surf = p.sSurfaceMaterialName, under = p.sUndersideMaterialName,
          clean = p.nCleanliness, temp = p.nTemperature,
          col = PackProps(p.tColourData), part = PackProps(p.tParticleData),
        },
      })
      Log("fw_water: removed=" .. tostring(fw.removedOk) .. " (count=" .. nNow .. "), re-adding lake with colour+particle data...")
    end
    return
  end
  if fw.waterPhase == "adding" then
    if nNow >= fw.lakesBefore or (s.nStageTime - fw.addStart) >= 12.0 then
      local bAddedOk = nNow >= fw.lakesBefore
      Record("fw_water_roundtrip", fw.removedOk == true and bAddedOk,
        string.format("before=%d after_add=%d removed=%s added=%s", fw.lakesBefore, nNow, tostring(fw.removedOk), tostring(bAddedOk)))
      fw.sent = false
      SetStage("fw_fence_with_water")
    end
  end
end

local StepFWFenceWithWater = function()
  local RegionSync = require("PZ2Coop.RegionSync")
  local fw = s.fw
  local gt = api.world.GetWorldAPIs().gameterrain
  local vFill = fw.lake0 and fw.lake0.vFill
  if vFill == nil then
    Record("fw_fence_with_water", false, "no lake for fence+water test")
    SetStage("cleanup")
    return
  end
  local lx, ly, lz = vFill:GetX(), vFill:GetY(), vFill:GetZ()
  if not fw.sent then
    fw.sent = true
    fw.lakesBeforeWall = #(gt:GetAllLakes() or {})
    -- Build a 2-post, 1-panel Acrylic barrier right across/into the lake to test LakesInLimbo + water!
    local y1 = RaycastGroundY(lx - 4, lz, ly)
    local y2 = RaycastGroundY(lx + 4, lz, ly)
    local nTop = math.max(ly, y1, y2) + 2.5
    local p1 = MakePost(lx - 4, y1, lz, 1, 0, "Acrylic", nTop - y1)
    local p2 = MakePost(lx + 4, y2, lz, 1, 0, "Acrylic", nTop - y2)
    local pan1 = MakePanel(1, 2, p1, p2, "Acrylic")
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", mode = "pieces", n = 3, ox = 0,
        x0 = math.floor((lx - 6) * 100), y0 = math.floor((math.min(y1, y2) - 4) * 100), z0 = math.floor((lz - 3) * 100),
        x1 = math.floor((lx + 6) * 100), y1 = math.floor((nTop + 3) * 100), z1 = math.floor((lz + 3) * 100),
        posts = Arr(p1, p2), panels = Arr(pan1),
      },
    })
    Log(string.format("fw_fence_with_water: placing Acrylic wall across lake at (%.1f,%.1f,%.1f)", lx, ly, lz))
    return
  end
  local nPosts, nPanels = CountFenceInBox(lx, ly, lz, 8)
  local nLakesNow = #(gt:GetAllLakes() or {})
  if (nPosts >= 2 and nPanels >= 1) or s.nStageTime >= 10.0 then
    Record("fw_fence_with_water", nPosts >= 2 and nPanels >= 1,
      string.format("posts=%d panels=%d lakes=%d->%d (t=%.1fs)", nPosts, nPanels, fw.lakesBeforeWall, nLakesNow, s.nStageTime))
    fw.aqPhase = nil
    SetStage("fw_aquarium_water")
  end
end

-- Build a closed Acrylic aquarium with an aquariumentrance gate, fill it via WaterSync (FillAquarium),
-- and verify the aquarium lake appears and can be drained cleanly via WaterSync!
local StepFWAquariumWater = function()
  local BuildSync = require("PZ2Coop.BuildSync")
  local RegionSync = require("PZ2Coop.RegionSync")
  local WaterSync = require("PZ2Coop.WaterSync")
  local Vector3 = require("Vector3")
  local fw = s.fw
  local tx, tz = fw.gx, fw.gz
  local nSize = 12
  local nH = 5.5 -- HabitatBoundary.AquariumDefaultRelativeHeight = 5.0
  local y1 = RaycastGroundY(tx, tz, fw.gy)
  local y2 = RaycastGroundY(tx + nSize, tz, fw.gy)
  local y3 = RaycastGroundY(tx + nSize, tz + nSize, fw.gy)
  local y4 = RaycastGroundY(tx, tz + nSize, fw.gy)
  local nTop = math.max(y1, y2, y3, y4) + nH
  if not fw.aqPhase then
    fw.aqPhase = "build_walls"
    local p1 = MakePost(tx, y1, tz, 1, 0, "Acrylic", nTop - y1)
    local p2 = MakePost(tx + nSize, y2, tz, 0, 1, "Acrylic", nTop - y2)
    local p3 = MakePost(tx + nSize, y3, tz + nSize, -1, 0, "Acrylic", nTop - y3)
    local p4 = MakePost(tx, y4, tz + nSize, 0, -1, "Acrylic", nTop - y4)
    local pan1 = MakePanel(1, 2, p1, p2, "Acrylic")
    local pan2 = MakePanel(2, 3, p2, p3, "Acrylic")
    local pan3 = MakePanel(3, 4, p3, p4, "Acrylic")
    local pan4 = MakePanel(4, 1, p4, p1, "Acrylic")
    RegionSync.OnPacket({
      nType = 0x22,
      tData = {
        k = "fence", mode = "pieces", n = 8, ox = 0,
        x0 = math.floor((tx - 3) * 100), y0 = math.floor((y1 - 5) * 100), z0 = math.floor((tz - 3) * 100),
        x1 = math.floor((tx + nSize + 3) * 100), y1 = math.floor((nTop + 3) * 100), z1 = math.floor((tz + nSize + 3) * 100),
        posts = Arr(p1, p2, p3, p4), panels = Arr(pan1, pan2, pan3, pan4),
      },
    })
    return
  end
  if fw.aqPhase == "build_walls" then
    local nP, nL = CountFenceInBox(tx + nSize / 2, y1, tz + nSize / 2, nSize + 4)
    if nP >= 4 and nL >= 4 then
      fw.aqPhase = "place_gate"
      fw.aqGateStart = s.nStageTime
      BuildSync.QueueJob(function()
        local tWorld = api.world.GetWorldAPIs()
        local api_hb = tWorld.habitatboundary
        local vGate = Vector3:new(tx + nSize / 2, RaycastGroundY(tx + nSize / 2, tz, y1), tz)
        -- Aim horizontally at the front Acrylic wall face (below wall top) for aquariumentrance, trying top/bottom fallback.
        local TryGate = function(_vPt, _vRayS, _vRayD)
          local h = tWorld.editors:CreateUndoOperationsHierarchy()
          pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
          h:SetPerformTerrainModificationsModifyVolumes(false)
          local op = h:GetTerrainEditOperation()
          tWorld.gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
            tWorld.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
          tWorld.gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
          local cl = h:GetHabitatBoundaryChangeList()
          h:BeginVolumeModificationsBlock()
          local tEditData = {
            oHabitatBoundaryChangeList = cl,
            vPlacePoint = _vPt,
            vFacingDirection = Vector3:new(0, 0, -1),
            vRayStart = _vRayS,
            vRayDir = _vRayD,
            nSmoothness = 0, nPanelMode = 0, nHeightAngleStart = 0, nHeightAngleEnd = 0,
            nWindowCutDistFromBase = 0, nWindowCutDistFromTop = 0, nBoundaryExtraFlags = 0,
            nTopRelativeHeight = nH, nTopWorldHeight = nTop,
            bTopHeightWorldRelative = false, bBottomHeightWorldRelative = false,
            bUseHeightDeadZones = false, nDeadZoneRange = 0.25, bAlignMultiSelectHeights = false,
            sBoundaryType = "Acrylic", sHabitatType = "Aquarium",
          }
          pcall(function() api_hb:PlaceAttachableProp("aquariumentrance", tEditData) end)
          cl:RefreshAdjacentPosts()
          h:EndVolumeModificationsBlock()
          api_hb:AddCashDeltaOperation(cl, false)
          local undo = api.undo
          local bt, pt = undo.PreviewChangeList(h:GetFullUndoChangeList())
          while not undo.IsOperationComplete(bt) do coroutine.yield() end
          h:BeginVolumeModificationsBlock()
          h:SetPerformTerrainModificationsModifyVolumes(true)
          h:EndVolumeModificationsBlock()
          local bCan = undo.CanCommitPreview(pt)
          while bCan == nil do coroutine.yield() bCan = undo.CanCommitPreview(pt) end
          local sReasons = ""
          if not bCan then
            local bR, tR = pcall(undo.GetCommitFailReasons, pt)
            if bR and type(tR) == "table" then
              local tN = {}
              for k, v in pairs(tR) do if v then table.insert(tN, tostring(k)) end end
              sReasons = " reasons=" .. table.concat(tN, ",")
            end
          end
          local wt = bCan and undo.CommitPreview(pt) or undo.CancelPreview(pt)
          while not undo.IsOperationComplete(wt) do coroutine.yield() end
          if bCan then
            undo.Checkpoint({sMode = "PZ2CoopTest"})
          end
          return bCan, sReasons
        end
        -- First try horizontal ray at y+1.5m; if refused, try at top rim y=nTop, and also try habitatgate-like ground placement.
        local bCan, sReasons = TryGate(vGate, Vector3:new(tx + nSize / 2, vGate:GetY() + 1.5, tz - 8), Vector3:new(0, 0, 1))
        Log("fw_aquarium: gate attempt1 (horiz low) commit=" .. tostring(bCan) .. sReasons)
        if not bCan then
          local vTop = Vector3:new(tx + nSize / 2, nTop, tz)
          bCan, sReasons = TryGate(vTop, Vector3:new(tx + nSize / 2, nTop + 5, tz), Vector3:new(0, -1, 0))
          Log("fw_aquarium: gate attempt2 (top rim) commit=" .. tostring(bCan) .. sReasons)
        end
        if not bCan then
          -- Try facing +Z (inward)
          local vLow = Vector3:new(tx + nSize / 2, vGate:GetY(), tz)
          bCan, sReasons = TryGate(vLow, Vector3:new(tx + nSize / 2, vGate:GetY() + 1.0, tz + 8), Vector3:new(0, 0, -1))
          Log("fw_aquarium: gate attempt3 (horiz inner) commit=" .. tostring(bCan) .. sReasons)
        end
      end)
    elseif s.nStageTime >= 8.0 then
      Record("fw_aquarium_water", false, "aquarium walls failed to build")
      SetStage("cleanup")
    end
    return
  end
  if fw.aqPhase == "place_gate" then
    local tWorld = api.world.GetWorldAPIs()
    local nAqEnt = nil
    pcall(function()
      for _, nEnt in pairs(tWorld.facilities:GetAllHabitatsEntityIDs() or {}) do
        if tWorld.habitat:IsAquarium(nEnt) then
          nAqEnt = nEnt
          break
        end
      end
    end)
    if nAqEnt ~= nil then
      fw.nAqEnt = nAqEnt
      fw.aqPhase = "filling"
      fw.aqFillStart = s.nStageTime
      WaterSync.OnPacket({
        nType = 0x22,
        tData = {
          k = "water", op = "add", aq = true,
          x = math.floor((tx + nSize / 2) * 100), y = math.floor((y1 + 2.0) * 100), z = math.floor((tz + nSize / 2) * 100),
        },
      })
      Log("fw_aquarium: found aquarium entity=" .. tostring(nAqEnt) .. ", requested WaterSync fill")
    elseif s.nStageTime - fw.aqGateStart >= 8.0 then
      Record("fw_aquarium_water", false, "aquarium gate did not create an aquarium habitat entity")
      SetStage("cleanup")
    end
    return
  end
  if fw.aqPhase == "filling" then
    local tWorld = api.world.GetWorldAPIs()
    local nLakeID = nil
    pcall(function() nLakeID = tWorld.habitat:GetAquariumLake(fw.nAqEnt) end)
    if nLakeID ~= nil then
      fw.aqFilledOk = true
      fw.aqPhase = "draining"
      fw.aqDrainStart = s.nStageTime
      local vFill = tWorld.gameterrain:FindLakeRefillPoint(nLakeID)
      local dx = vFill and math.floor(vFill:GetX() * 100) or math.floor((tx + 4) * 100)
      local dy = vFill and math.floor(vFill:GetY() * 100) or math.floor((y1 + 1.5) * 100)
      local dz = vFill and math.floor(vFill:GetZ() * 100) or math.floor((tz + 4) * 100)
      WaterSync.OnPacket({
        nType = 0x22,
        tData = {k = "water", op = "remove", x = dx, y = dy, z = dz},
      })
      Log("fw_aquarium: filled! lakeID=" .. tostring(nLakeID) .. ", testing WaterSync drain...")
    elseif s.nStageTime - fw.aqFillStart >= 12.0 then
      Record("fw_aquarium_water", false, "FillAquarium timed out without creating aquarium lake")
      SetStage("cleanup")
    end
    return
  end
  if fw.aqPhase == "draining" then
    local tWorld = api.world.GetWorldAPIs()
    local nLakeID = nil
    pcall(function() nLakeID = tWorld.habitat:GetAquariumLake(fw.nAqEnt) end)
    if nLakeID == nil or (s.nStageTime - fw.aqDrainStart) >= 8.0 then
      Record("fw_aquarium_water", fw.aqFilledOk == true and nLakeID == nil,
        string.format("aquarium=%s filled=%s drained=%s", tostring(fw.nAqEnt), tostring(fw.aqFilledOk), tostring(nLakeID == nil)))
      SetStage("cleanup")
    end
  end
end


  return {
    fw_inspect = StepFWInspect,
    fw_single_post = StepFWSinglePost,
    fw_open_wall = StepFWOpenWall,
    fw_delete_open = StepFWDeleteOpen,
    fw_closed_loop = StepFWClosedLoop,
    fw_habitat_gate_blueprint = StepFWHabitatGateBlueprint,
    fw_curved_wall = StepFWCurvedWall,
    fw_null_barrier = StepFWNullBarrier,
    fw_water_roundtrip = StepFWWaterRoundtrip,
    fw_fence_with_water = StepFWFenceWithWater,
    fw_aquarium_water = StepFWAquariumWater,
  }
end
