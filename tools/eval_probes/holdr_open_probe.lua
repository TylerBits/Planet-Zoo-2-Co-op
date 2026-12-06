-- Eval probe: what blocks / walls a Hold R path spot P (read-only). Edit P below to the spot from the FAIL line.
--   python tools/test_live_game.py --eval-file tools/eval_probes/holdr_open_probe.lua --warm --keep-open
local w = api.world.GetWorldAPIs()
local p, V = api.physics, require("Vector3")
local P = require("PZ2Coop.Presence")
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
local x, y, z = -468.4, 24.4, 0.0
local out = {}
local Name = function(e)
  local ok, s = pcall(api.entity.GetEntityName, e)
  local okP, v = pcall(function() return w.transform:CalculateWorldTransform(e):GetPos() end)
  return tostring(ok and s or e) .. (okP and v and string.format("@%.2f,%.2f,%.2f", v:GetX(), v:GetY(), v:GetZ()) or "")
end
local Hits = function(t)
  local r, tSeen = {}, {}
  for _, h in ipairs(type(t) == "table" and t or {}) do
    local e = type(h) == "table" and (h.nEntityID or h.entityID) or h
    if not tSeen[e] then
      tSeen[e] = true
      r[#r + 1] = Name(e)
    end
  end
  return #r > 0 and table.concat(r, ";") or "none"
end
local nF = require("Components.Cameras.WalkingCamera").GetCollisionFlags(true) | (p.Flag_HabitatBoundary or 0)
out[#out + 1] = string.format("P clear=%s open=%s", tostring(P.IsSpotClear(x, y, z)), tostring(P.IsSpotOpen(x, y, z)))
for _, nH in ipairs({0.7, 1.5}) do
  out[#out + 1] = string.format("h%.1f r0.4=%s", nH, Hits(p.IntersectSphere(nPhys, V:new(x, y + nH, z), 0.4, nF)))
  out[#out + 1] = string.format("h%.1f r1.2=%s", nH, Hits(p.IntersectSphere(nPhys, V:new(x, y + nH, z), 1.2, nF)))
end
out[#out + 1] = "r4 scenery=" .. Hits(p.IntersectSphere(nPhys, V:new(x, y + 0.5, z), 4.0, p.Flag_Scenery))
local eye = w.CameraModeManager:GetPosYPRZoom()
out[#out + 1] = string.format("eye=%.2f,%.2f,%.2f", eye:GetX(), eye:GetY(), eye:GetZ())
return table.concat(out, "\n")
