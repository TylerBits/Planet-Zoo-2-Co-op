-- FEAT-01 probe: finds sharp ledges (0.40..0.95 m rise, flat on both sides) within 40 m of the camera, then walks the
-- live (PZ2Coop-wrapped) WalkingCamera.SweepAndSlide across each one with Presence.MaxStepUpM forced to 0.32 m and
-- then 1.00 m, the way vanilla AdvanceWalkingWASD feeds it (goal Y = ground probe from feet + 1.55 m, + walk height).
-- Does not move the real camera. Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/step_height_sim.lua --warm --keep-open
-- Result per ledge: "STEP rise=<m> lo=<climbed m at 0.32> hi=<climbed m at 1.00> ..."; a working setting has
-- lo ~ 0 and hi ~ rise.
local api = _G.api
local Vector3 = require("Vector3")
local WalkingCamera = require("Components.Cameras.WalkingCamera")
local CameraUtils = require("Components.Cameras.CameraUtils")
local Presence = require("PZ2Coop.Presence")
local w = api.world.GetWorldAPIs()
local nTerrain = w.CameraModeManager:GetVoxelTerrainID()
local vC = w.CameraModeManager:GetPosYPRZoom()
local cx, cz = vC:GetX(), vC:GetZ()
if type(rawget(_G, "PZ2COOP_PF_AT")) == "table" then
  cx, cz = _G.PZ2COOP_PF_AT[1], _G.PZ2COOP_PF_AT[3]
end
local nWalkH = WalkingCamera.GetDefaultWalkingHeight()
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
local nFlags = WalkingCamera.GetCollisionFlags(true)

local TerrainY = function(x, z)
  local d = w.voxelterrain:RayCast(nTerrain, Vector3:new(x, 400, z), Vector3:new(0, -1, 0), 800)
  return d and (400 - d) or nil
end
-- Ground as vanilla sees it (props, scenery, buildings, paths, terrain), cast from _nFrom down.
local GroundY = function(x, z, _nFrom)
  local v = CameraUtils.FocusRaycast(w, nTerrain, Vector3:new(x, _nFrom, z), Vector3:new(0, -1, 0), true, true, true)
  return v and v:GetY() or nil
end

local tFound = {}
local nBase = TerrainY(cx, cz) or vC:GetY()
local d = 0.25
for ix = -120, 120 do
  for iz = -120, 120, 2 do
    local x0, z0 = cx + ix * d, cz + iz * d
    local nFrom = (TerrainY(x0, z0) or nBase) + 2.0
    local g0 = #tFound < 6 and GroundY(x0, z0, nFrom) or nil
    for _, dir0 in ipairs({{1, 0}, {0, 1}}) do
      local g1 = g0 and GroundY(x0 + dir0[1] * d, z0 + dir0[2] * d, nFrom)
      if g1 and math.abs(g1 - g0) >= 0.40 and math.abs(g1 - g0) <= 0.95 then
        local dir, x, z, a, b = dir0, x0, z0, g0, g1
        if g1 < g0 then
          dir, x, z, a, b = {-dir0[1], -dir0[2]}, x0 + dir0[1] * d, z0 + dir0[2] * d, g1, g0
        end
        do
          local a2 = GroundY(x - dir[1] * 0.6, z - dir[2] * 0.6, nFrom)
          local b2 = GroundY(x + dir[1] * 0.8, z + dir[2] * 0.8, nFrom)
          if a2 and b2 and math.abs(a2 - a) < 0.05 and math.abs(b2 - b) < 0.05 then
            local bFar = true
            for _, t in ipairs(tFound) do
              if (t.x - x) ^ 2 + (t.z - z) ^ 2 < 25 then bFar = false end
            end
            if bFar then
              tFound[#tFound + 1] = {x = x, z = z, dx = dir[1], dz = dir[2], lo = a, hi = b}
            end
          end
        end
      end
    end
  end
end
if #tFound == 0 then
  return "STEP FAIL no 0.40..0.95 m ledge within 40 m of the camera"
end

local Walk = function(t, _nStepM)
  local fnOrig = Presence.MaxStepUpM
  Presence.MaxStepUpM = function() return _nStepM end
  local x, z = t.x - t.dx * 1.0, t.z - t.dz * 1.0
  local y = t.lo + nWalkH
  local nStep = 2.0 / 60.0
  local sErr = nil
  for _ = 1, 75 do
    local nx, nz = x + t.dx * nStep, z + t.dz * nStep
    local g = GroundY(nx, nz, y - nWalkH + 1.55)
    local ty = y
    if g ~= nil and math.abs(g - (y - nWalkH)) < 2.4 then
      ty = g + nWalkH
    end
    local bOk, vR = pcall(WalkingCamera.SweepAndSlide, nPhys, Vector3:new(x, y, z), Vector3:new(nx, ty, nz), nFlags, 0.15, 4)
    if not bOk or vR == nil then
      sErr = tostring(vR)
      break
    end
    x, y, z = vR:GetX(), vR:GetY(), vR:GetZ()
  end
  Presence.MaxStepUpM = fnOrig
  local nPast = (x - t.x) * t.dx + (z - t.z) * t.dz
  return (y - nWalkH) - t.lo, nPast, sErr
end

local tOut = {}
for _, t in ipairs(tFound) do
  local nLo, nLoPast, e1 = Walk(t, 0.32)
  local nHi, nHiPast, e2 = Walk(t, 1.00)
  tOut[#tOut + 1] = string.format("STEP rise=%.2f lo=%.2f(past %.2f) hi=%.2f(past %.2f) at=(%.1f,%.2f,%.1f) dir=(%d,%d)%s",
    t.hi - t.lo, nLo, nLoPast, nHi, nHiPast, t.x, t.lo, t.z, t.dx, t.dz,
    (e1 or e2) and (" err=" .. tostring(e1 or e2)) or "")
end
return table.concat(tOut, "\n")
