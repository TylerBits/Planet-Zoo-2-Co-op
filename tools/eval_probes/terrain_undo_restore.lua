-- G2 probe: how well the terrain undo's flatten-dab replay (TerrainSync BuildFlattenDabsFromGrid: 2 m grid, dab size
-- 1.5 x step, intensity 1) refills a 1 m pit, per dab size and number of passes. Results: PROBE lines in diag.log.
local global = _G
local api = global.api
local B, T = require("PZ2Coop.BuildSync"), require("PZ2Coop.TerrainSync")
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")
local Log = function(s) Bridge.Log("PROBE " .. s) end
local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
local nStep = 2.0
local tVariants = {{1.5, 1}, {1.5, 2}, {1.5, 3}, {2.5, 1}, {2.5, 2}, {3.0, 1}}
local Grid = function(x, z)
  local t = {}
  for i = -3, 3 do
    for j = -3, 3 do
      table.insert(t, H.RaycastGroundY(x + i * 1.5, z + j * 1.5, 0))
    end
  end
  return t
end
local MaxDelta = function(a, b)
  local n = 0
  for i = 1, #a do
    n = math.max(n, math.abs(a[i] - b[i]))
  end
  return math.floor(n * 100 + 0.5)
end
B.QueueJob(function()
  for v, tVar in ipairs(tVariants) do
    local x, z = math.floor(vCam:GetX()) - 60 + v * 20, math.floor(vCam:GetZ()) - 220
    local y = H.RaycastGroundY(x, z, 0)
    local tPre = {}
    for ix = math.floor((x - 6) / nStep), math.ceil((x + 6) / nStep) do
      for iz = math.floor((z - 6) / nStep), math.ceil((z + 6) / nStep) do
        table.insert(tPre, {ix = ix, iz = iz, h = H.RaycastGroundY(ix * nStep, iz * nStep, 0)})
      end
    end
    local t0 = Grid(x, z)
    Bridge.BeginApply()
    local tDig = {}
    for i = -1, 1 do
      table.insert(tDig, {op = "chisel", x = (x + i * 2) * 100, y = math.floor(y * 100), z = z * 100, sz = 500, int = 1000,
        dx = 0, dy = 1000, dz = 0, ox0 = x * 100, oy0 = math.floor((y - 1) * 100), oz0 = z * 100})
    end
    T.Yielding_ApplyDabs(tDig)
    local nDug = MaxDelta(t0, Grid(x, z))
    for _ = 1, tVar[2] do
      local tFill = {}
      for _, c in ipairs(tPre) do
        table.insert(tFill, {op = "flatten", x = c.ix * nStep * 100, y = math.floor(c.h * 100), z = c.iz * nStep * 100,
          sz = math.floor(nStep * tVar[1] * 100), int = 1000, dx = 0, dy = 1000, dz = 0, ox0 = c.ix * nStep * 100,
          oy0 = math.floor(c.h * 100), oz0 = c.iz * nStep * 100})
      end
      T.Yielding_ApplyDabs(tFill)
    end
    Bridge.EndApply()
    Log(string.format("size=%.1fxstep passes=%d dug=%dcm left=%dcm", tVar[1], tVar[2], nDug, MaxDelta(t0, Grid(x, z))))
  end
end)
