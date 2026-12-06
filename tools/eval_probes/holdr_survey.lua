-- Eval probe: Hold R landing survey over the loaded park (read-only, nothing is moved).
--   python tools/test_live_game.py --plan avatar_ui --eval-file tools/eval_probes/holdr_survey.lua --warm --keep-open
-- Path entities within 500 m of the camera give the park box (+30 m); a grid over it (off-deck ground only) is each start.
-- From each start: Presence.FindNearestPathPoint (what Hold R calls) and the landing's deck profile:
-- one line "sx,sz -> lx,lz d=<m> T<tier> w=<width> e=<edge> o=<off centre> <open|body|roof> b=<blocked>".
local w = api.world.GetWorldAPIs()
local p, V = api.physics, require("Vector3")
local P = require("PZ2Coop.Presence")
local H = require("PZ2Coop.AT_Helpers")
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
local eye = w.CameraModeManager:GetPosYPRZoom()
local nMinX, nMaxX, nMinZ, nMaxZ, nPaths = math.huge, -math.huge, math.huge, -math.huge, 0
local tHits = w.spatial:CylinderQuery(V:new(eye:GetX(), -200, eye:GetZ()), V:new(eye:GetX(), 400, eye:GetZ()), 500,
  w.spatial.Flag_Path, 0, 4096)
for _, e in ipairs(tHits or {}) do
  local ok, v = pcall(function() return w.transform:CalculateWorldTransform(e):GetPos() end)
  if ok and v ~= nil then
    nPaths = nPaths + 1
    nMinX, nMaxX = math.min(nMinX, v:GetX()), math.max(nMaxX, v:GetX())
    nMinZ, nMaxZ = math.min(nMinZ, v:GetZ()), math.max(nMaxZ, v:GetZ())
  end
end
local out = {string.format("paths=%d box x %.0f..%.0f z %.0f..%.0f", nPaths, nMinX, nMaxX, nMinZ, nMaxZ)}
local Reach = function(_x, _y, _z, _dx, _dz)
  for i = 1, 30 do
    if not P.IsPathDeckAt(_x + _dx * i * 0.2, _y, _z + _dz * i * 0.2) then
      return (i - 1) * 0.2
    end
  end
  return 6.0
end
local Open = function(_x, _y, _z)
  local nF = require("Components.Cameras.WalkingCamera").GetCollisionFlags(true) | (p.Flag_HabitatBoundary or 0)
  for _, nH in ipairs({0.7, 1.5}) do
    local t = p.IntersectSphere(nPhys, V:new(_x, _y + nH, _z), 1.2, nF)
    if type(t) == "table" and next(t) ~= nil then
      return "body"
    end
  end
  local t = p.RayCast(nPhys, V:new(_x, _y + 0.5, _z), V:new(_x, _y + 40, _z), p.Flag_Building, 1)
  return type(t) == "table" and t[1] ~= nil and "roof" or "open"
end
nMinX, nMaxX, nMinZ, nMaxZ = nMinX - 30, nMaxX + 30, nMinZ - 30, nMaxZ + 30 -- off-path ground around the paths too
local nStep = math.max(12, math.max(nMaxX - nMinX, nMaxZ - nMinZ) / 9)
local nN = 0
for gx = nMinX, nMaxX + 0.1, nStep do
  for gz = nMinZ, nMaxZ + 0.1, nStep do
    local gy = H.RaycastGroundY(gx, gz, nil)
    if gy ~= nil and not P.IsPathDeckAt(gx, gy, gz) and nN < 64 then
      nN = nN + 1
      local lx, ly, lz, nB, nTier = P.FindNearestPathPoint(gx, gy, gz)
      if lx == nil then
        out[#out + 1] = string.format("%.0f,%.0f -> none b=%s", gx, gz, tostring(nB))
      else
        local nW, nE, nO = math.huge, 0, 0
        for i = 0, 7 do
          local a = i * math.pi / 8
          local nA, nC = Reach(lx, ly, lz, math.cos(a), math.sin(a)), Reach(lx, ly, lz, -math.cos(a), -math.sin(a))
          if nA + nC < nW then
            nW, nE, nO = nA + nC, math.min(nA, nC), math.abs(nA - nC) * 0.5
          end
        end
        out[#out + 1] = string.format("%.0f,%.0f -> %.1f,%.1f d=%.1f T%s w=%.1f e=%.1f o=%.1f %s b=%d", gx, gz, lx, lz,
          math.sqrt((lx - gx) ^ 2 + (lz - gz) ^ 2), tostring(nTier), nW, nE, nO, Open(lx, ly, lz), nB or 0)
      end
    end
  end
end
out[#out + 1] = string.format("starts=%d step=%.0f m", nN, nStep)
return table.concat(out, "\n")
