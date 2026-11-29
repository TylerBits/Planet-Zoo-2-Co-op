-- Eval probe: enrichment items around habitat animals (batch 3, ANI-04/05). Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/enrichment_inventory.lua --warm --keep-open
-- Per hit: entity, placement part ID (nil = not a placement part, invisible to buildsync), resource name, pos.
local Vector3 = require("Vector3")
local w = api.world.GetWorldAPIs()
local dh, an, sp, pup = w.animalsDataHelpers, w.animals, w.spatial, w.scenery_puppets
local nFlags = 0
for _, f in ipairs(FLAGS or {"Flag_Enrichment", "Flag_StaticEnrichment", "Flag_Bedding", "Flag_BulldozeHabitatObjects"}) do
  if type(sp[f]) == "number" then nFlags = nFlags | sp[f] end
end
local P = function(e)
  local ok, x, y, z = pcall(function() local p = w.transform:CalculateWorldTransform(e):GetPos() return p:GetX(), p:GetY(), p:GetZ() end)
  if ok then return x, y, z end
end
local seen, out, n = {}, {}, 0
for _, a in ipairs(dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)) do
  local x, y, z = P(a)
  if x ~= nil and (x ~= 0 or z ~= 0) then
    for _, e in ipairs(sp:SphereQuery(Vector3:new(x, y, z), 40, nFlags, 0, 64) or {}) do
      if not seen[e] then
        seen[e] = true
        n = n + 1
        local ok, pid = pcall(pup.EntityIDToPlacementID, pup, e)
        local name = ok and pid ~= nil and w.placement:GetPartResourceName(pid) or nil
        local ex, ey, ez = P(e)
        if #out < 40 then
          out[#out + 1] = string.format("e%s pid=%s %s @%.0f,%.0f,%.0f", tostring(e), tostring(ok and pid or "ERR"),
            tostring(name), ex or 0, ey or 0, ez or 0)
        end
      end
    end
  end
end
return "hits=" .. n .. " flags=" .. nFlags .. " | " .. table.concat(out, " | ")
