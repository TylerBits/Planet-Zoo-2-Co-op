-- FEAT-01 fixture helper: places three PL_Primitive_Cube_50 (0.95 m tall) sunk into the terrain so they stand
-- 0.45, 0.65 and 0.85 m tall, 6 m apart east of the camera (in memory only, never saved), so
-- tools/eval_probes/step_height_sim.lua has sharp ledges to walk onto.
--   python tools/test_live_game.py --eval-file tools/eval_probes/step_height_cubes.lua --warm --keep-open
local tWorld = api.world.GetWorldAPIs()
local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
local BaseEditMode = require("Editors.Shared.BaseEditMode")
local mode = tWorld.ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
if mode == nil or mode.RequestUndoOperation == nil then
  return "CUBES FAIL no edit mode"
end
local nT = tWorld.CameraModeManager:GetVoxelTerrainID()
local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
local tParts = {}
for i, nTall in ipairs({0.45, 0.65, 0.85}) do
  local x, z = vCam:GetX() + 2 + i * 6, vCam:GetZ() + 6
  local d = tWorld.voxelterrain:RayCast(nT, Vector3:new(x, 400, z), Vector3:new(0, -1, 0), 800)
  tParts[#tParts + 1] = {part = "PL_Primitive_Cube_50", x = x, y = 400 - (d or 400) - (0.95 - nTall), z = z}
end
_G.PZ2CoopCubes = {sState = "queued"}
local bQueued = mode:RequestUndoOperation(function(clh)
  local bOk, sErr = pcall(function()
    for _, it in ipairs(tParts) do
      local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, it.part)
      mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(it.x, it.y, it.z)), {})
    end
  end)
  _G.PZ2CoopCubes.sState = bOk and "placed" or ("error " .. tostring(sErr))
end, true, function() end)
return string.format("CUBES queued=%s first at (%.1f,%.1f,%.1f), then +6 m x each", tostring(bQueued),
  tParts[1].x, tParts[1].y, tParts[1].z)
