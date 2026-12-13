-- TER-01 probe: what GetCheckpointData / GetUndoneCheckpointData return around tagged commits, undo and redo.
local global = _G
local api = global.api
local B = require("PZ2Coop.BuildSync")
local H = require("PZ2Coop.AT_Helpers")
local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
global.PZ2_PROBE = {}
local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
local x, z = math.floor(vCam:GetX()) + 40, math.floor(vCam:GetZ()) - 120
local Wait = function()
  for _ = 1, 120 do
    coroutine.yield()
  end
end
local Peek = function(s)
  local tOut = {s}
  for _, sFn in ipairs({"GetCheckpointData", "GetUndoneCheckpointData"}) do
    local bOk, v = pcall(function() return api.undo[sFn]() end)
    table.insert(tOut, sFn .. "=" .. ((bOk and type(v) == "table") and ("{" .. tostring(v.sMode) .. "," .. tostring(v.sStamp) .. "}") or tostring(v)))
  end
  table.insert(global.PZ2_PROBE, table.concat(tOut, " "))
end
local Stamp = function(dx, tData)
  local undo = api.undo
  local clh = api.world.GetWorldAPIs().editors:CreateUndoOperationsHierarchy()
  local moveObj = clh:CreateTerrainShapeStamp("cube", Vector3:new(6, 6, 6), true, 0)
  moveObj:SetTransform(TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(x + dx, H.RaycastGroundY(x + dx, z, 0), z)), {})
  local busy, preview = undo.PreviewChangeList(clh:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do
    coroutine.yield()
  end
  while undo.CanCommitPreview(preview) == nil do
    coroutine.yield()
  end
  local tok = undo.CommitPreview(preview)
  while not undo.IsOperationComplete(tok) do
    coroutine.yield()
  end
  if tData ~= nil then
    undo.Checkpoint(tData)
  end
  Wait()
end
B.QueueJob(function()
  Stamp(0, {sMode = "PZ2Coop", sStamp = "a"})
  Peek("afterA")
  Stamp(10, {sMode = "PZ2Coop", sStamp = "b"})
  Peek("afterB")
  api.undo.Undo()
  Wait()
  Peek("undoB")
  api.undo.Redo()
  Wait()
  Peek("redoB")
  Stamp(20, nil)
  Peek("untaggedC")
end)
