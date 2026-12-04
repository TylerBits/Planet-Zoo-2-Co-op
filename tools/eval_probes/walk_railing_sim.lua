-- Eval probe: walks the live (PZ2Coop-wrapped) WalkingCamera.SweepAndSlide straight across the nearest path railing
-- edge (within 12 m of the camera or _G.PZ2COOP_PF_AT = {x, y, z}), without moving the real camera. Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/walk_railing_sim.lua --warm --keep-open
-- Railing = path volume outline edge with tEdgeStyle.sRailingOverrideType ~= "DUMMY" and no deck just outside it.
-- Start 1.0 m inside the deck, goal 1.5 m outside, 2/60 m steps (walking speed at 60 fps).
-- Result "RAIL_WALK PASS|FAIL out=<signed m past the railing line, < 0 = held on deck>".
local api = _G.api
local Vector3 = require("Vector3")
local WalkingCamera = require("Components.Cameras.WalkingCamera")
local w = api.world.GetWorldAPIs()
local sp, vol = w.spatial, w.volumes
local vC = w.CameraModeManager:GetPosYPRZoom()
local tAt = rawget(_G, "PZ2COOP_PF_AT") -- optional search origin {x, y, z}
if type(tAt) == "table" then vC = Vector3:new(tAt[1], tAt[2], tAt[3]) end
local cx, cy, cz = vC:GetX(), vC:GetY(), vC:GetZ()
local Deck = function(_x, _y, _z)
  local oNav, vHit = vol:GetNavPartFromRay(Vector3:new(_x, _y + 0.5, _z), Vector3:new(0, -1, 0))
  return oNav ~= nil and vHit ~= nil and math.abs(vHit:GetY() - _y) <= 0.5
end
local tBest, nBest = nil, math.huge
local tVols = {}
for _, e in ipairs(sp:CylinderQuery(Vector3:new(cx, cy - 6, cz), Vector3:new(cx, cy + 4, cz), 12, sp.Flag_Path, 0, 64) or {}) do
  local id = vol:GetVolumeIDFromEntityID(e)
  if id ~= nil and not tVols[id] then
    tVols[id] = true
    local t = vol:GetVolumeOutline(id) or {}
    for i = 1, #t do
      local a, b = t[i], t[i % #t + 1]
      local sRail = a.tEdgeStyle and a.tEdgeStyle.sRailingOverrideType
      if sRail ~= nil and sRail ~= "DUMMY" then
        local ax, ay, az, bx, bz = a.vPos:GetX(), a.vPos:GetY(), a.vPos:GetZ(), b.vPos:GetX(), b.vPos:GetZ()
        local mx, mz = (ax + bx) / 2, (az + bz) / 2
        local L = math.sqrt((bx - ax) ^ 2 + (bz - az) ^ 2)
        if L > 0.5 then
          local nx, nz = -(bz - az) / L, (bx - ax) / L
          -- outward normal: the side without deck
          local bP, bN = Deck(mx + nx * 0.35, ay, mz + nz * 0.35), Deck(mx - nx * 0.35, ay, mz - nz * 0.35)
          if bP ~= bN then
            if bP then nx, nz = -nx, -nz end
            local d = (mx - cx) ^ 2 + (mz - cz) ^ 2
            if d < nBest then
              nBest = d
              tBest = {mx = mx, my = ay, mz = mz, nx = nx, nz = nz, sRail = sRail, id = id}
            end
          end
        end
      end
    end
  end
end
if tBest == nil then
  return "RAIL_WALK FAIL no railing edge within 12 m of the camera"
end
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
local nFlags = WalkingCamera.GetCollisionFlags(true)
local nEye = tBest.my + WalkingCamera.GetDefaultWalkingHeight()
local x, z = tBest.mx - tBest.nx * 1.0, tBest.mz - tBest.nz * 1.0
local y = nEye
local nStep = 2.0 / 60.0
for _ = 1, 75 do
  local vS = Vector3:new(x, y, z)
  local vE = Vector3:new(x + tBest.nx * nStep, y, z + tBest.nz * nStep)
  local bOk, vR = pcall(WalkingCamera.SweepAndSlide, nPhys, vS, vE, nFlags, 0.15, 4)
  if not bOk or vR == nil then
    return "RAIL_WALK FAIL sweep error " .. tostring(vR)
  end
  x, y, z = vR:GetX(), vR:GetY(), vR:GetZ()
end
local nOut = (x - tBest.mx) * tBest.nx + (z - tBest.mz) * tBest.nz
return string.format("RAIL_WALK %s out=%.2f vol=%s rail=%s edge=(%.2f,%.2f,%.2f) n=(%.2f,%.2f) end=(%.2f,%.2f,%.2f)",
  nOut < 0 and "PASS" or "FAIL", nOut, tostring(tBest.id), tostring(tBest.sRail), tBest.mx, tBest.my, tBest.mz,
  tBest.nx, tBest.nz, x, y, z)
