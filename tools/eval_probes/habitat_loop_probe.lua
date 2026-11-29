-- Why does a habitat formed on a loop built by the open-fence receive route (Job_ApplyFencePieces) own only the
-- gate panel? Builds an 8 x 8 m Brick_Red loop 60 m west of the camera through RegionSync.OnPacket (pieces),
-- logs per-post connected panels (closed loop = 2 each) and per-panel habitats, places a habitat gate like
-- fw_habitat_gate_blueprint, then logs the same plus GetBoundaryObjectsForHabitat. "hab_loop ..." lines in
-- diag.log. Leaves the loop in the park.
local api = _G.api
local Vector3 = require("Vector3")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local RegionSync = require("PZ2Coop.RegionSync")
local H = require("PZ2Coop.AT_Helpers")
local L = function(s) Bridge.Log("hab_loop " .. s) end

local tWorld = api.world.GetWorldAPIs()
local hb = tWorld.habitatboundary
local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
local tx, tz = vCam:GetX() - 60, vCam:GetZ()
local G = function(x, z) return H.RaycastGroundY(x, z, 0) end
local y1, y2, y3, y4 = G(tx, tz), G(tx + 8, tz), G(tx + 8, tz + 8), G(tx, tz + 8)
local p1 = H.MakePost(tx, y1, tz, 1, 0, "Brick_Red", 2.5)
local p2 = H.MakePost(tx + 8, y2, tz, 0, 1, "Brick_Red", 2.5)
local p3 = H.MakePost(tx + 8, y3, tz + 8, -1, 0, "Brick_Red", 2.5)
local p4 = H.MakePost(tx, y4, tz + 8, 0, -1, "Brick_Red", 2.5)
RegionSync.OnPacket({nType = 0x22, tData = {
  k = "fence", mode = "pieces", n = 8, ox = 0,
  x0 = math.floor((tx - 3) * 100), y0 = math.floor((y1 - 5) * 100), z0 = math.floor((tz - 3) * 100),
  x1 = math.floor((tx + 11) * 100), y1 = math.floor((y1 + 8) * 100), z1 = math.floor((tz + 11) * 100),
  posts = H.Arr(p1, p2, p3, p4),
  panels = H.Arr(H.MakePanel(1, 2, p1, p2, "Brick_Red"), H.MakePanel(2, 3, p2, p3, "Brick_Red"),
    H.MakePanel(3, 4, p3, p4, "Brick_Red"), H.MakePanel(4, 1, p4, p1, "Brick_Red"))}})

local Report = function(sWhen)
  local nP, nL, nH, tPosts, tPanels = H.CountFenceInBox(tx + 4, y1, tz + 4, 9)
  local tOut = {}
  for _, oPost in pairs(tPosts or {}) do
    local d = oPost:GetAllData()
    local n = #(hb:GetPanelsConnectedToControlPost(oPost) or {})
    table.insert(tOut, string.format("post@(%.1f,%.1f)c=%d", d.vPos:GetX() - tx, d.vPos:GetZ() - tz, n))
  end
  for _, oPan in pairs(tPanels or {}) do
    local d = oPan:GetAllData()
    local tH = {}
    for nHab in pairs(hb:GetHabitatsFromBoundaryObject(oPan) or {}) do table.insert(tH, tostring(nHab)) end
    local bSameStart = d.oStartControlPost ~= nil and tostring(d.oStartControlPost:GetAllData().nEntityID)
    table.insert(tOut, string.format("panel(%.1f,%.1f)->(%.1f,%.1f)habs=[%s]wall=%s", d.vBasePosStart:GetX() - tx,
      d.vBasePosStart:GetZ() - tz, d.vBasePosEnd:GetX() - tx, d.vBasePosEnd:GetZ() - tz, table.concat(tH, ","),
      tostring(d.bHabitatWall)))
  end
  L(sWhen .. " posts=" .. nP .. " panels=" .. nL .. " habs=" .. nH .. " | " .. table.concat(tOut, " "))
  for _, nEnt in pairs(tWorld.facilities:GetAllHabitatsEntityIDs() or {}) do
    local nId = tWorld.habitat:GetHabitatIDFromEntityID(nEnt)
    local t = hb:GetBoundaryObjectsForHabitat(nId) or {}
    local n1, n2 = 0, 0
    for _ in pairs(t.tPanels or {}) do n1 = n1 + 1 end
    for _ in pairs(t.tControlPosts or {}) do n2 = n2 + 1 end
    L(sWhen .. " habitat " .. tostring(nId) .. " owns panels=" .. n1 .. " posts=" .. n2)
  end
end

BuildSync.QueueJob(function()
  local nWait = 0
  while nWait < 600 do
    local _, nL = H.CountFenceInBox(tx + 4, y1, tz + 4, 9)
    if nL >= 4 then break end
    nWait = nWait + 1
    coroutine.yield()
  end
  for _ = 1, 30 do coroutine.yield() end
  Report("loop")
  -- the gate, exactly like fw_habitat_gate_blueprint
  local h = tWorld.editors:CreateUndoOperationsHierarchy()
  pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
  h:SetPerformTerrainModificationsModifyVolumes(false)
  local op = h:GetTerrainEditOperation()
  tWorld.gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
    tWorld.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
  tWorld.gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
  local cl = h:GetHabitatBoundaryChangeList()
  h:BeginVolumeModificationsBlock()
  local vGate = Vector3:new(tx + 4, G(tx + 4, tz), tz)
  local bOk, sRes = pcall(function()
    return hb:PlaceAttachableProp("habitatgate", {oHabitatBoundaryChangeList = cl, vPlacePoint = vGate,
      vFacingDirection = Vector3:new(0, 0, -1), vRayStart = Vector3:new(tx + 4, y1 + 20, tz), vRayDir = Vector3:new(0, -1, 0),
      nSmoothness = 0, nPanelMode = 0, nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0,
      nWindowCutDistFromTop = 0, nBoundaryExtraFlags = 0, nTopRelativeHeight = 2.5, nTopWorldHeight = vGate:GetY() + 2.5,
      bTopHeightWorldRelative = false, bBottomHeightWorldRelative = false, bUseHeightDeadZones = false,
      nDeadZoneRange = 0.25, bAlignMultiSelectHeights = false, sBoundaryType = "Brick_Red", sHabitatType = "Standard"})
  end)
  cl:RefreshAdjacentPosts()
  h:EndVolumeModificationsBlock()
  hb:AddCashDeltaOperation(cl, false)
  local undo = api.undo
  local bt, pt = undo.PreviewChangeList(h:GetFullUndoChangeList())
  while not undo.IsOperationComplete(bt) do coroutine.yield() end
  h:BeginVolumeModificationsBlock()
  h:SetPerformTerrainModificationsModifyVolumes(true)
  h:EndVolumeModificationsBlock()
  local bCan = undo.CanCommitPreview(pt)
  while bCan == nil do coroutine.yield() bCan = undo.CanCommitPreview(pt) end
  local wt = bCan and undo.CommitPreview(pt) or undo.CancelPreview(pt)
  while not undo.IsOperationComplete(wt) do coroutine.yield() end
  undo.Checkpoint({sMode = "PZ2CoopProbe"})
  L("gate ok=" .. tostring(bOk) .. " res=" .. tostring(sRes) .. " commit=" .. tostring(bCan))
  for _ = 1, 120 do coroutine.yield() end
  Report("gated")
  L("done")
end)
return string.format("queued at (%.1f,%.1f)", tx, tz)
