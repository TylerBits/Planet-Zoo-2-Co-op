-- TER-01 probe: does the game's own undo / redo restore a committed shape stamp exactly, after a mod-style commit?
local global = _G
local api = global.api
local B = require("PZ2Coop.BuildSync")
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")
local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
global.PZ2_PROBE = {}
local Log = function(s) table.insert(global.PZ2_PROBE, s) Bridge.Log("PROBE " .. s) end
local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
local x, z = math.floor(vCam:GetX()), math.floor(vCam:GetZ()) - 120
local Grid = function()
  local t = {}
  for i = -6, 6 do
    for j = -6, 6 do
      table.insert(t, H.RaycastGroundY(x + i * 2, z + j * 2, 0))
    end
  end
  return t
end
local Delta = function(a, b)
  local n = 0
  for i = 1, #a do
    n = math.max(n, math.abs(a[i] - b[i]))
  end
  return math.floor(n * 100 + 0.5)
end
local Wait = function()
  for _ = 1, 180 do
    coroutine.yield()
  end
end
B.QueueJob(function()
  local y = H.RaycastGroundY(x, z, 0)
  local t0 = Grid()
  local undo = api.undo
  local clh = api.world.GetWorldAPIs().editors:CreateUndoOperationsHierarchy()
  local moveObj = clh:CreateTerrainShapeStamp("cube", Vector3:new(10, 8, 10), true, 0)
  moveObj:SetTransform(TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(x, y, z)), {})
  local busy, preview = undo.PreviewChangeList(clh:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busy) do
    coroutine.yield()
  end
  local bCan = undo.CanCommitPreview(preview)
  while bCan == nil do
    coroutine.yield()
    bCan = undo.CanCommitPreview(preview)
  end
  local tok = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
  while not undo.IsOperationComplete(tok) do
    coroutine.yield()
  end
  undo.Checkpoint({sMode = "PZ2Coop"})
  Wait()
  local t1 = Grid()
  Log(string.format("stamp commit=%s changedCm=%d canUndo=%s", tostring(bCan), Delta(t0, t1), tostring(undo.CanUndo())))
  local bOk, v = pcall(undo.Undo)
  Wait()
  Log(string.format("undo ok=%s ret=%s leftCm=%d canRedo=%s", tostring(bOk), tostring(v), Delta(t0, Grid()), tostring(undo.CanRedo())))
  local bOk2, v2 = pcall(undo.Redo)
  Wait()
  Log(string.format("redo ok=%s ret=%s offStampCm=%d", tostring(bOk2), tostring(v2), Delta(t1, Grid())))
end)
