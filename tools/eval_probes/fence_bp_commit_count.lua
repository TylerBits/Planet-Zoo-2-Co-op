-- fw_habitat_gate_blueprint: the friend's habitat copy counts posts=2 panels=1 (spatial query) against the
-- original's 6/6. Commits fence_1.bin at home and +50 m x, then per habitat logs the boundary objects the
-- habitat API knows vs the ones the spatial query (Flag_HabitatBoundary, what collision uses) finds.
-- "fence_bp_count ..." lines in diag.log. Leaves both copies in the park. Run after fences_water --keep-open.
local api = _G.api
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local H = require("PZ2Coop.AT_Helpers")
local sFile = Bridge.GetPrefix() .. "fence_1.bin"

local Place = function(nDx)
  local undo = api.undo
  local tWorld = api.world.GetWorldAPIs()
  local gt = tWorld.gameterrain
  local pls = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
  local h = tWorld.editors:CreateUndoOperationsHierarchy()
  pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
  h:SetPerformTerrainModificationsModifyVolumes(false)
  local op = h:GetTerrainEditOperation()
  gt:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true, gt.CheckLakesMode_Off or 0, false)
  gt:SetTerrainEditOpGridRenderingEnabled(op, false)
  assert(pls:LoadBlueprintFromFile(sFile))
  while not h:IsLoadedBlueprintReadyForEditing() do coroutine.yield() end
  local mo = h:CreateCompositeObject({})
  h:AddBlueprintToCompositeObject(mo)
  mo:SetCompositeOriginToOBBCentre()
  local v = mo:GetPosition()
  mo:SetTransform(TransformQ.Identity:WithPos(Vector3:new(v:GetX() + nDx, v:GetY(), v:GetZ())), {})
  local busy, preview = undo.PreviewChangeList(h:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do coroutine.yield() end
  BuildSync.VanillaPlacementCommitStep(h, nil)
  local bCan = undo.CanCommitPreview(preview)
  while bCan == nil do coroutine.yield() bCan = undo.CanCommitPreview(preview) end
  local w = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
  while not undo.IsOperationComplete(w) do coroutine.yield() end
  undo.Checkpoint({sMode = "PZ2CoopProbe"})
  return bCan, v:GetX() + nDx, v:GetY(), v:GetZ()
end

BuildSync.QueueJob(function()
  local tWorld = api.world.GetWorldAPIs()
  local hb = tWorld.habitatboundary
  for _, nDx in ipairs({0, 50}) do
    local bOk, bCan, x, y, z = pcall(Place, nDx)
    Bridge.Log(string.format("fence_bp_count place dx=%d ok=%s can=%s at=(%s,%s,%s)", nDx, tostring(bOk),
      tostring(bCan), tostring(x), tostring(y), tostring(z)))
    for _ = 1, 30 do coroutine.yield() end
    if bOk and x ~= nil then
      local gy = H.RaycastGroundY(x, z, y)
      local nP, nL, nH = H.CountFenceInBox(x, gy, z, 14)
      Bridge.Log(string.format("fence_bp_count spatial dx=%d posts=%d panels=%d habs=%d ground=%.2f", nDx, nP, nL, nH, gy or -999))
    end
  end
  for _, nEnt in pairs(tWorld.facilities:GetAllHabitatsEntityIDs() or {}) do
    local nId = tWorld.habitat:GetHabitatIDFromEntityID(nEnt)
    local t = hb:GetBoundaryObjectsForHabitat(nId) or {}
    local tN = {}
    for k, set in pairs(t) do
      local n, sX = 0, ""
      if type(set) == "table" then
        for o in pairs(set) do
          n = n + 1
          if sX == "" then
            pcall(function()
              local d = o:GetAllData()
              local vp = d.vPos or d.vBasePosStart
              sX = vp and string.format("@%.1f", vp:GetX()) or ""
            end)
          end
        end
      end
      table.insert(tN, tostring(k) .. "=" .. n .. sX)
    end
    Bridge.Log("fence_bp_count habitat " .. tostring(nId) .. " " .. table.concat(tN, " "))
  end
  Bridge.Log("fence_bp_count done")
end)
return "queued"
