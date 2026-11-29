-- Follow-up to habitat_loop_probe.lua (a loop from the open-fence receive route, gated later, makes a habitat
-- that owns only the gate panel). Builds 8 x 8 m loops directly (no RegionSync), 60 m west of the camera,
-- 15 m apart along z:
--   plain: posts/panels like Job_ApplyFencePieces (no tFlexiColours), gate in a second commit
--   flexi: same + tFlexiColours = NewFlexiColourDataForBoundaryType("Standard", type), gate in a second commit
--   onecl: plain walls and the gate in ONE change list
-- Logs "hab_var <name> habitat owns panels=N" per variant.
local api = _G.api
local Vector3 = require("Vector3")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local H = require("PZ2Coop.AT_Helpers")
local L = function(s) Bridge.Log("hab_var " .. s) end
local tWorld = api.world.GetWorldAPIs()
local hb = tWorld.habitatboundary
local undo = api.undo
local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
local G = function(x, z) return H.RaycastGroundY(x, z, 0) end

local NewHier = function()
  local h = tWorld.editors:CreateUndoOperationsHierarchy()
  pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
  h:SetPerformTerrainModificationsModifyVolumes(false)
  local op = h:GetTerrainEditOperation()
  tWorld.gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
    tWorld.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
  tWorld.gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
  return h
end

local Commit = function(h)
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
  return bCan
end

local AddLoop = function(cl, tx, tz, bFlexi)
  local S = rawget(_G, "__HabProbeSize") or 20
  local tPts = {{0, 0, 1, 0}, {S, 0, 0, 1}, {S, S, -1, 0}, {0, S, 0, -1}}
  local tPosts = {}
  local Flexi = function() return bFlexi and hb:NewFlexiColourDataForBoundaryType("Standard", "Brick_Red") or nil end
  for i, p in ipairs(tPts) do
    local x, z = tx + p[1], tz + p[2]
    local y = G(x, z)
    local o = hb:CreateNewControlPost()
    o:FillData({vPos = Vector3:new(x, y, z), vDir = Vector3:new(p[3], 0, p[4]), sBoundaryType = "Brick_Red",
      nWorldHeight = y + 2.5, tFlexiColours = Flexi()})
    cl:AddControlPost(o)
    tPosts[i] = {o = o, v = Vector3:new(x, y, z), h = y + 2.5}
  end
  for i = 1, 4 do
    local a, b = tPosts[i], tPosts[i % 4 + 1]
    local vD = (b.v - a.v):WithY(0):SafeNormalised(Vector3.ZAxis)
    local o = hb:CreateNewPanel()
    o:FillData({vBasePosStart = a.v, vDirStart = vD, nWorldHeightStart = a.h, oStartControlPost = a.o,
      vBasePosEnd = b.v, vDirEnd = vD, nWorldHeightEnd = b.h, oEndControlPost = b.o, nPanelMode = 0,
      nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0, nWindowCutDistFromTop = 0,
      nRandomUVLengthOffset = 0, nBoundaryExtraFlags = 0, sBoundaryType = "Brick_Red", bHabitatWall = true,
      nSmoothness = 0, nMaxDurability = 100, tFlexiColours = Flexi()})
    cl:AddPanel(o)
  end
end

local AddGate = function(cl, tx, tz, nFace)
  local y = G(tx + 4, tz)
  local vGate = Vector3:new(tx + 4, y, tz)
  return pcall(function()
    return hb:PlaceAttachableProp("habitatgate", {oHabitatBoundaryChangeList = cl, vPlacePoint = vGate,
      vFacingDirection = Vector3:new(0, 0, nFace or -1), vRayStart = Vector3:new(tx + 4, y + 20, tz), vRayDir = Vector3:new(0, -1, 0),
      nSmoothness = 0, nPanelMode = 0, nHeightAngleStart = 0, nHeightAngleEnd = 0, nWindowCutDistFromBase = 0,
      nWindowCutDistFromTop = 0, nBoundaryExtraFlags = 0, nTopRelativeHeight = 2.5, nTopWorldHeight = y + 2.5,
      bTopHeightWorldRelative = false, bBottomHeightWorldRelative = false, bUseHeightDeadZones = false,
      nDeadZoneRange = 0.25, bAlignMultiSelectHeights = false, sBoundaryType = "Brick_Red", sHabitatType = "Standard"})
  end)
end

local Owned = function(tx, tz)
  local _, _, _, _, tPanels = H.CountFenceInBox(tx + 10, G(tx + 10, tz + 10), tz + 10, 16)
  local tBest = {}
  for _, oPan in pairs(tPanels or {}) do
    for nHab in pairs(hb:GetHabitatsFromBoundaryObject(oPan) or {}) do
      tBest[nHab] = true
    end
  end
  local tOut = {}
  for nHab in pairs(tBest) do
    local n = 0
    for _ in pairs((hb:GetBoundaryObjectsForHabitat(nHab) or {}).tPanels or {}) do n = n + 1 end
    table.insert(tOut, "habitat " .. tostring(nHab) .. " owns panels=" .. n)
  end
  return #tOut > 0 and table.concat(tOut, ", ") or "no habitat"
end

BuildSync.QueueJob(function()
  local x0, z0 = vCam:GetX() - 70, vCam:GetZ() + 90
  for i, sName in ipairs({"big20"}) do
    local tx, tz = x0, z0 + (i - 1) * 15
    local bOk, sErr = pcall(function()
      local h = NewHier()
      local cl = h:GetHabitatBoundaryChangeList()
      h:BeginVolumeModificationsBlock()
      AddLoop(cl, tx, tz, false)
      if sName == "onecl" then
        AddGate(cl, tx, tz)
      end
      cl:RefreshAdjacentPosts()
      h:EndVolumeModificationsBlock()
      hb:AddCashDeltaOperation(cl, false)
      local bWalls = Commit(h)
      local bGate = sName == "onecl" and bWalls
      if sName ~= "onecl" then
        local h2 = NewHier()
        local cl2 = h2:GetHabitatBoundaryChangeList()
        h2:BeginVolumeModificationsBlock()
        AddGate(cl2, tx, tz, sName == "face+z" and 1 or -1)
        if sName == "touch_same_cl" then
          -- re-submit the three walls the gate does not split, in the gate's own change list
          local _, _, _, _, tPanels = H.CountFenceInBox(tx + 4, G(tx + 4, tz + 4), tz + 4, 9)
          local nTouched = 0
          for _, oPan in pairs(tPanels or {}) do
            local d = oPan:GetAllData()
            if math.abs(d.vBasePosStart:GetZ() - tz) > 0.5 or math.abs(d.vBasePosEnd:GetZ() - tz) > 0.5 then
              d.nEntityID, d.nLeftHabitatID, d.nRightHabitatID = nil, nil, nil
              local oNew = hb:CreateNewPanel()
              oNew:FillData(d)
              local bC, sC = pcall(function() cl2:ChangePanel(oPan, oNew) end)
              nTouched = nTouched + (bC and 1 or 0)
              if not bC then L("ChangePanel error " .. tostring(sC)) end
            end
          end
          L("touched " .. nTouched .. " panels")
        end
        cl2:RefreshAdjacentPosts()
        h2:EndVolumeModificationsBlock()
        hb:AddCashDeltaOperation(cl2, false)
        bGate = Commit(h2)
      end
      for _ = 1, 90 do coroutine.yield() end
      L(string.format("%s walls=%s gate=%s %s", sName, tostring(bWalls), tostring(bGate), Owned(tx, tz)))
      for _, nEnt in pairs(tWorld.facilities:GetAllHabitatsEntityIDs() or {}) do
        local nId = tWorld.habitat:GetHabitatIDFromEntityID(nEnt)
        L(sName .. " habitat " .. tostring(nId) .. " complete=" .. tostring(tWorld.habitat:IsHabitatBoundaryComplete(nId)))
      end
    end)
    if not bOk then
      L(sName .. " error " .. tostring(sErr))
    end
  end
  L("done")
end)
return "queued"
