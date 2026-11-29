-- fw_habitat_gate_blueprint: why is the friend's habitat blueprint (fence_1.bin) refused (bObstructed)?
-- Queues one job that previews the blueprint under several setups and logs CanCommitPreview + fail reasons
-- ("fence_bp_variant ..." lines in diag.log). Never commits. Run after fences_water with --keep-open.
local api = _G.api
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local sFile = Bridge.GetPrefix() .. "fence_1.bin"

local Prep = function(h, bFence)
  local gt = api.world.GetWorldAPIs().gameterrain
  if bFence then
    pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
  end
  h:SetPerformTerrainModificationsModifyVolumes(false)
  local op = h:GetTerrainEditOperation()
  gt:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
    bFence and (gt.CheckLakesMode_Off or 0) or gt.CheckLakesMode_WhenTerrainCollisionEnabled, false)
  gt:SetTerrainEditOpGridRenderingEnabled(op, false)
end

local Variant = function(sName, nDx, nDz, bFence, bVanillaAlign, bCommitStep)
  local undo = api.undo
  local tWorld = api.world.GetWorldAPIs()
  local pls = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
  local h = tWorld.editors:CreateUndoOperationsHierarchy()
  Prep(h, bFence)
  local bOk, sErr = pls:LoadBlueprintFromFile(sFile)
  if not bOk then
    Bridge.Log("fence_bp_variant " .. sName .. " load failed " .. tostring(sErr))
    return
  end
  while not h:IsLoadedBlueprintReadyForEditing() do coroutine.yield() end
  local mo = h:CreateCompositeObject({})
  h:AddBlueprintToCompositeObject(mo)
  local bHab = pcall(function() return mo:ContainsHabitatBoundary() end) and mo:ContainsHabitatBoundary()
  if bVanillaAlign then
    pcall(function() mo:DecayCompositeAlignmentType(mo.CompositeAlignmentType_ItemAligned) end)
    pcall(function() require("Editors.Scenery.Utils.SceneryUtils").SetInitialBoundingBoxPlacement(mo) end)
  end
  mo:SetCompositeOriginToOBBCentre()
  if bVanillaAlign then
    pcall(function() mo:AlignCompositeRotation() end)
  end
  local v = mo:GetPosition()
  local x, y, z = v:GetX(), v:GetY(), v:GetZ()
  mo:SetTransform(TransformQ.Identity:WithPos(Vector3:new(x + nDx, y, z + nDz)), {})
  local busy, preview = undo.PreviewChangeList(h:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do coroutine.yield() end
  if bCommitStep then
    BuildSync.VanillaPlacementCommitStep(h, mo)
  end
  local bCan = undo.CanCommitPreview(preview)
  while bCan == nil do coroutine.yield() bCan = undo.CanCommitPreview(preview) end
  local tNames = {}
  local bR, tR = pcall(undo.GetCommitFailReasons, preview)
  for k, b in pairs(bR and type(tR) == "table" and tR or {}) do
    if b then table.insert(tNames, tostring(k)) end
  end
  local w = undo.CancelPreview(preview)
  while not undo.IsOperationComplete(w) do coroutine.yield() end
  Bridge.Log(string.format("fence_bp_variant %s hab=%s saved=(%.1f,%.1f,%.1f) can=%s reasons=%s", sName,
    tostring(bHab), x, y, z, tostring(bCan), table.concat(tNames, ",")))
end

BuildSync.QueueJob(function()
  for _, t in ipairs({
    {"dx+50", 50, 0, true, false, true},
    {"dx-50", -50, 0, true, false, true},
    {"dz+50", 0, 50, true, false, true},
    {"dz-50", 0, -50, true, false, true},
    {"dx+25", 25, 0, true, false, true},
    {"dx+50dz+40", 50, 40, true, false, true},
    {"dx+50dz-40", 50, -40, true, false, true},
  }) do
    local bOk, sErr = pcall(Variant, t[1], t[2], t[3], t[4], t[5], t[6])
    if not bOk then
      Bridge.Log("fence_bp_variant " .. t[1] .. " error " .. tostring(sErr))
    end
  end
  Bridge.Log("fence_bp_variant done")
end)
return "queued"
