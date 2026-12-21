-- Issue #24: what nRadius means on a rounded path outline corner. For every outline point with a radius it compares the
-- deck edge on the corner's bisector with the corner point and with vanilla's preview arc (volumedrawingmode.lua CalcArc).
--   python tools/test_live_game.py --eval-file tools/eval_probes/path_curve_probe.lua --warm --keep-open
local tWorld = api.world.GetWorldAPIs()
local Vector3 = require("Vector3")
local sp, vol = tWorld.spatial, tWorld.volumes
local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
local tHits = sp:CylinderQuery(Vector3:new(vCam:GetX(), -500, vCam:GetZ()), Vector3:new(vCam:GetX(), 1500, vCam:GetZ()),
  1500, sp.Flag_Path, 0, 4000)
local Deck = function(x, y, z)
  local oNav, vHit = vol:GetNavPartFromRay(Vector3:new(x, y + 1.5, z), Vector3:new(0, -1, 0))
  return oNav ~= nil and vHit ~= nil and math.abs(vHit:GetY() - y) <= 1.5
end
local tVols, nVols, nPts, nCurved, nRail, tOut = {}, 0, 0, 0, 0, {}
for _, nEnt in ipairs(tHits) do
  local nVol = vol:GetVolumeIDFromEntityID(nEnt)
  if nVol ~= nil and not tVols[nVol] then
    tVols[nVol] = true
    nVols = nVols + 1
    local t = vol:GetVolumeOutline(nVol) or {}
    for i = 1, #t do
      nPts = nPts + 1
      local a, p, b = t[(i - 2) % #t + 1], t[i], t[i % #t + 1]
      local r = p.nRadius or 0
      if r > 0.01 then
        nCurved = nCurved + 1
        local bRail = p.tEdgeStyle ~= nil and p.tEdgeStyle.sRailingOverrideType ~= "DUMMY"
        nRail = nRail + (bRail and 1 or 0)
        local x, y, z = p.vPos:GetX(), p.vPos:GetY(), p.vPos:GetZ()
        local ax, az, bx, bz = a.vPos:GetX() - x, a.vPos:GetZ() - z, b.vPos:GetX() - x, b.vPos:GetZ() - z
        local la, lb = math.sqrt(ax * ax + az * az), math.sqrt(bx * bx + bz * bz)
        local ua, ub = r / math.max(la, (a.nRadius or 0) + r), r / math.max(lb, (b.nRadius or 0) + r)
        -- Middle of the chord q1-q3, seen from the corner: the bisector the deck edge is searched on.
        local mx, mz = (ax * ua + bx * ub) / 2, (az * ua + bz * ub) / 2
        local lm = math.sqrt(mx * mx + mz * mz)
        if lm > 0.8 and bRail and #tOut < 40 then
          -- Every deck edge from 1.5 m before the corner to 1.5 m past the chord ("+" = deck starts there).
          local tEdges = {}
          local bPrev = Deck(x - mx / lm * 1.5, y, z - mz / lm * 1.5)
          tEdges[1] = bPrev and "deck" or "none"
          for d = -1.5, lm + 1.5, 0.03 do
            local bNow = Deck(x + mx / lm * d, y, z + mz / lm * d)
            if bNow ~= bPrev then
              tEdges[#tEdges + 1] = string.format("%s%.2f", bNow and "+" or "-", d)
              bPrev = bNow
            end
          end
          -- Vanilla CalcArcPos at the middle: beta = 1/(2k) + (k2-1)/(8k3) + (k2-1)^2/(16k5), k = (|q1 p|+|p q3|)/|q1 q3|.
          local q = math.sqrt((ax * ua - bx * ub) ^ 2 + (az * ua - bz * ub) ^ 2)
          local k = (la * ua + lb * ub) / math.max(q, 1e-6)
          local m = k * k - 1
          local nBeta = 1 / (2 * k) + m / (8 * k ^ 3) + m * m / (16 * k ^ 5)
          if #tEdges > 1 then
            tOut[#tOut + 1] = string.format("C (%.1f,%.1f,%.1f) r=%.2f chord=%.2f arc=%.2f edges=%s", x, y, z, r, lm,
              lm * (1 - nBeta), table.concat(tEdges, " "))
          end
        end
      end
    end
  end
end
table.insert(tOut, 1, string.format("CURVES hits=%d volumes=%d points=%d curved=%d railed=%d", #tHits, nVols, nPts, nCurved, nRail))
return table.concat(tOut, "\n")
