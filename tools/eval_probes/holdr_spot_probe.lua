-- Eval probe: what is around a Hold R landing (read-only). Edit tSpots to the landings from holdr_survey.lua.
--   python tools/test_live_game.py --plan avatar_ui --eval-file tools/eval_probes/holdr_spot_probe.lua --warm --keep-open
-- Per spot: deck y, the bodies in the 1.2 m open check (name@pos flags), and per 45 deg the deck reach with the deck
-- height followed (nav ray from 3 m above each step, so slopes and stairs do not end the reach).
local w = api.world.GetWorldAPIs()
local p, V = api.physics, require("Vector3")
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
-- {x, z} = a landing; {x, z, true} = a Hold R start (FindNearestPathPoint gives the landing and its height).
local tSpots = {{-455.5, -59.4}, {-455, -21, true}, {-442, -21, true}, {-455, 17, true}}
local P, H = require("PZ2Coop.Presence"), require("PZ2Coop.AT_Helpers")
local DeckY = function(_x, _yRef, _z)
  local ok, oNav, vHit = pcall(w.volumes.GetNavPartFromRay, w.volumes, V:new(_x, _yRef + 3, _z), V:new(0, -1, 0))
  return ok and oNav ~= nil and vHit ~= nil and vHit:GetY() or nil
end
local Name = function(e)
  local ok, s = pcall(api.entity.GetEntityName, e)
  local okP, v = pcall(function() return w.transform:CalculateWorldTransform(e):GetPos() end)
  return tostring(ok and s or e) .. (okP and v and string.format("@%.1f,%.1f,%.1f", v:GetX(), v:GetY(), v:GetZ()) or "")
end
local tFlags = {"Flag_Building", "Flag_Scenery", "Flag_Animal", "Flag_Tree_trunk", "Flag_Tree_branch",
  "Flag_HabitatBoundary", "Flag_FirstPersonObstruction", "Flag_Car_OffTrack"}
local out = {}
for _, q in ipairs(tSpots) do
  local x, z, y = q[1], q[2], nil
  if q[3] then
    local sx, sz = x, z
    x, y, z = P.FindNearestPathPoint(sx, H.RaycastGroundY(sx, sz, nil), sz)
    out[#out + 1] = string.format("start %.0f,%.0f ground %.2f -> landing y %s", sx, sz, H.RaycastGroundY(sx, sz, nil),
      tostring(y))
    y = y and (DeckY(x, y, z) or y)
  else
    y = DeckY(x, 60, z) or DeckY(x, 30, z)
  end
  if y == nil then
    out[#out + 1] = string.format("[%.1f,%.1f] no deck", x, z)
  else
    local tBody, tSeen = {}, {}
    for _, k in ipairs(tFlags) do
      for _, nH in ipairs({0.7, 1.5}) do
        for _, h in ipairs(type(p[k]) == "number" and p.IntersectSphere(nPhys, V:new(x, y + nH, z), 1.2, p[k]) or {}) do
          local e = type(h) == "table" and (h.nEntityID or h.entityID) or h
          if not tSeen[tostring(e) .. k] then
            tSeen[tostring(e) .. k] = true
            tBody[#tBody + 1] = Name(e) .. "(" .. string.sub(k, 6) .. ")"
          end
        end
      end
    end
    local tReach = {}
    for i = 0, 7 do
      local a, yy, r = i * math.pi / 4, y, 0
      for j = 1, 40 do
        local ny = DeckY(x + math.cos(a) * j * 0.2, yy, z + math.sin(a) * j * 0.2)
        if ny == nil or math.abs(ny - yy) > 0.3 then
          break
        end
        yy, r = ny, j * 0.2
      end
      tReach[#tReach + 1] = string.format("%d:%.1f(%+.1f)", i * 45, r, yy - y)
    end
    out[#out + 1] = string.format("[%.1f,%.1f] y=%.2f reach %s\n  bodies %s", x, z, y, table.concat(tReach, " "),
      #tBody > 0 and table.concat(tBody, "; ") or "none")
  end
end
return table.concat(out, "\n")
