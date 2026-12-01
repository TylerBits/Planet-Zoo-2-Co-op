-- R1 (docs/four_player/analysis_remaining_losses.md): does a move object's box, read before the commit, hold every part a
-- whole (game database) blueprint commits? "premade_box ..." lines in diag.log. Leaves the copies in the park.
local api = _G.api
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local H = require("PZ2Coop.AT_Helpers")
local Log = function(s) Bridge.Log("premade_box " .. s) end

local Run = function(nID, nAt)
  local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
  local bF, sFile = pcall(Mode._GetBlueprintFileFromDatabase, nil, nID)
  if not bF or type(sFile) ~= "string" or sFile == "" then return false end
  local undo, tWorld = api.undo, api.world.GetWorldAPIs()
  local gt = tWorld.gameterrain
  local pls = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
  local SceneryUtils = require("Editors.Scenery.Utils.SceneryUtils")
  local h = tWorld.editors:CreateUndoOperationsHierarchy()
  gt:SetTerrainEditOpCollisionFlags(h:GetTerrainEditOperation(), true, false, false, true, true, gt.CheckLakesMode_Off or 0, false)
  if not pls:LoadBlueprintFromFile(sFile) then Log(nID .. " load failed") return true end
  while not h:IsLoadedBlueprintReadyForEditing() do coroutine.yield() end
  local mo = h:CreateCompositeObject({})
  h:AddBlueprintToCompositeObject(mo)
  pcall(function() mo:DecayCompositeAlignmentType(mo.CompositeAlignmentType_ItemAligned) end)
  pcall(SceneryUtils.SetInitialBoundingBoxPlacement, mo)
  mo:SetCompositeOriginToOBBCentre()
  local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
  local x, z = vCam:GetX() - 60 + (nAt % 4) * 45, vCam:GetZ() - 120 + (nAt // 4) * 60
  local y = H.RaycastGroundY(x, z, 0)
  local q = require("Quaternion").FromYawPitchRoll(Vector3:new(0.6, 0, 0))
  mo:SetTransform(TransformQ.FromOrPos(q, Vector3:new(x, y, z)), {})
  local busy, preview = undo.PreviewChangeList(h:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do coroutine.yield() end
  local b = {x0 = 1e9, x1 = -1e9, y0 = 1e9, y1 = -1e9, z0 = 1e9, z1 = -1e9}
  local tPts = {}
  for _, cx in ipairs({-1, 1}) do for _, cy in ipairs({-1, 1}) do for _, cz in ipairs({-1, 1}) do
    local bOk, v = pcall(function() return mo:GetControlPoint(Vector3:new(cx, cy, cz)) end)
    if bOk and v ~= nil then
      b.x0, b.x1 = math.min(b.x0, v:GetX()), math.max(b.x1, v:GetX())
      b.y0, b.y1 = math.min(b.y0, v:GetY()), math.max(b.y1, v:GetY())
      b.z0, b.z1 = math.min(b.z0, v:GetZ()), math.max(b.z1, v:GetZ())
    end
  end end end
  local bO, o = pcall(function() return mo:GetOBB() end)
  Log(string.format("%d at (%.1f,%.1f,%.1f) corners x %.1f..%.1f y %.1f..%.1f z %.1f..%.1f obb=%s", nID, x, y, z, b.x0, b.x1,
    b.y0, b.y1, b.z0, b.z1, tostring(bO and o)))
  local nIn, nOut, nMax, tNames, tStart, tLate = 0, 0, 0, {}, os and os.clock and os.clock() or 0, 0
  local t0, nLast = api.time.GetTotalTimeUnscaled(), 0
  local fn = function(tMsgs)
    for _, m in ipairs(tMsgs) do
      local id = m.nPlacementPartID
      local ok, vP = pcall(function()
        local e = tWorld.scenery_puppets:PlacementIDToEntityID(id)
        return tWorld.transform:CalculateWorldTransform(e):GetPos()
      end)
      if ok and vP ~= nil then
        local dx = math.max(b.x0 - vP:GetX(), vP:GetX() - b.x1, 0)
        local dz = math.max(b.z0 - vP:GetZ(), vP:GetZ() - b.z1, 0)
        local d = math.max(dx, dz)
        if d > 0.01 then nOut = nOut + 1 nMax = math.max(nMax, d) tNames[tostring(m.sResourceName)] = true else nIn = nIn + 1 end
        nLast = api.time.GetTotalTimeUnscaled() - t0
      end
    end
  end
  local nType = api.messaging.MsgType_PlacementPartCommittedMessage
  api.messaging.RegisterReceiver(nType, fn)
  BuildSync.VanillaPlacementCommitStep(h, mo)
  local bCan = undo.CanCommitPreview(preview)
  while bCan == nil do coroutine.yield() bCan = undo.CanCommitPreview(preview) end
  if not bCan then
    local okR, tR = pcall(undo.GetCommitFailReasons, preview)
    local sR = ""
    for k, v in pairs(okR and tR or {}) do if v then sR = sR .. tostring(k) .. "," end end
    Log(nID .. " refused: " .. sR)
  end
  local w = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
  t0 = api.time.GetTotalTimeUnscaled()
  while not undo.IsOperationComplete(w) do coroutine.yield() end
  undo.Checkpoint({sMode = "PZ2CoopProbe"})
  while api.time.GetTotalTimeUnscaled() - t0 < 6 do coroutine.yield() end
  api.messaging.UnregisterReceiver(nType, fn)
  local s = ""
  for k in pairs(tNames) do s = s .. k .. "," end
  Log(string.format("%d committed=%s inside=%d outside=%d maxOut=%.2f m lastAfter=%.1f s %s", nID, tostring(bCan), nIn, nOut, nMax, nLast, s))
  return true
end

BuildSync.QueueJob(function()
  local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
  local tFound = {}
  for i = 1, 4000 do
    local ok, f = pcall(Mode._GetBlueprintFileFromDatabase, nil, i)
    if ok and type(f) == "string" and f ~= "" then table.insert(tFound, i) end
  end
  Log("database blueprints found: " .. #tFound .. " first " .. tostring(tFound[1]) .. " last " .. tostring(tFound[#tFound]))
  local n = #tFound
  local tTry = {921, tFound[math.max(1, n // 5)], tFound[math.max(1, n // 2)], tFound[math.max(1, 4 * n // 5)]}
  for k = 1, 8 do table.insert(tTry, tFound[math.max(1, k * n // 9)]) end
  for i, nID in ipairs(tTry) do
    local bOk, e = pcall(Run, nID, i)
    if not bOk then Log("error " .. tostring(nID) .. " " .. tostring(e)) end
  end
  Log("done")
end)
