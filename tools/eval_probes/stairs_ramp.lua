-- P1-B bug 1 fixture helper: raises a 10 m, 17 deg ramp (+Z, ~3 m rise, flat top) 10 m east of the camera with flatten-to-plane dabs, in
-- memory only (never saved). Path drawing is native VolumeSelectMode input (editors.path.pathedituimode.lua:925),
-- so the stair fixture cannot be scripted (AGENTS.md rule 7); the player draws it once:
--   1. python tools/test_live_game.py --plan mirror_place --case mp_path_own --keep-open   (flat zoo, game stays open)
--   2. python tools/test_live_game.py --eval-file tools/eval_probes/stairs_ramp.lua --warm --keep-open
--   3. In game: Co-op menu -> Host. Path tool: draw a stair segment up the ramp, then an angled upper segment joined
--      to its top (toggle "flatten terrain" off for the second one). Wait ~2 s.
--   4. python tools/test_live_game.py --save-path-fixture test_stairs.bin
local G = _G
local tW = api.world.GetWorldAPIs()
local Vector3 = require("Vector3")
local nT = tW.CameraModeManager:GetVoxelTerrainID()
local vCam = tW.CameraModeManager:GetPosYPRZoom()
local x0, z0 = vCam:GetX() + 10, vCam:GetZ() - 20
local d = tW.voxelterrain:RayCast(nT, Vector3:new(x0, 300, z0), Vector3:new(0, -1, 0), 600)
local y0 = 300 - (d or 300)
local th = math.rad(17)
local nRun = 10 -- m of slope; flat beyond (the upper segment's landing)
local nx, ny, nz = 0, math.cos(th), -math.sin(th)
local dabs = {}
for pass = 1, 3 do
  for s = -12, 30, 2 do
    for _, ox in ipairs({-8, -4, 0, 4, 8}) do -- 16 m wide: room for the angled segment
      local up = s < 0 or s > nRun
      local h = s < 0 and y0 or (y0 + math.min(s, nRun) * math.tan(th))
      dabs[#dabs + 1] = {op = "flatten", x = math.floor((x0 + ox) * 100), y = math.floor(h * 100),
        z = math.floor((z0 + s) * 100), sz = 1200, int = 5000,
        dx = up and 0 or math.floor(nx * 1000), dy = up and 1000 or math.floor(ny * 1000), dz = up and 0 or math.floor(nz * 1000)}
    end
  end
end
for s = -6, 30, 3 do
  dabs[#dabs + 1] = {op = "smooth", x = math.floor(x0 * 100), y = math.floor((y0 + math.min(math.max(0, s), nRun) * math.tan(th)) * 100),
    z = math.floor((z0 + s) * 100), sz = 1400, int = 3000}
end
G.PZ2CoopRamp = {x0 = x0, z0 = z0, y0 = y0, sState = "queued"}
require("PZ2Coop.BuildSync").QueueRemote(function()
  local r = require("PZ2Coop.TerrainSync").Yielding_ApplyDabs(dabs)
  G.PZ2CoopRamp.sState = "applied=" .. tostring(r)
end, false, false)
return string.format("ramp queued at (%.1f,%.1f,%.1f) dabs=%d", x0, y0, z0, #dabs)
