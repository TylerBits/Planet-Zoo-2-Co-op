-- Ground truth for fw_habitat_gate_blueprint: how many walls does GetBoundaryObjectsForHabitat report for each
-- habitat in the loaded park (native habitats in the Career zoo), against the walls the spatial query finds
-- around the habitat. A blueprint of a habitat saves only what this API reports (BlueprintSaveHelper).
local api = _G.api
local H = require("PZ2Coop.AT_Helpers")
local tWorld = api.world.GetWorldAPIs()
local hb = tWorld.habitatboundary
local out = {}
for _, nEnt in pairs(tWorld.facilities:GetAllHabitatsEntityIDs() or {}) do
  local nId = tWorld.habitat:GetHabitatIDFromEntityID(nEnt)
  local t = hb:GetBoundaryObjectsForHabitat(nId) or {}
  local nPan, nPost = 0, 0
  local x0, x1, z0, z1, y = 1e9, -1e9, 1e9, -1e9, 0
  for o in pairs(t.tPanels or {}) do
    nPan = nPan + 1
    pcall(function()
      local d = o:GetAllData()
      for _, v in ipairs({d.vBasePosStart, d.vBasePosEnd}) do
        x0, x1, z0, z1, y = math.min(x0, v:GetX()), math.max(x1, v:GetX()), math.min(z0, v:GetZ()), math.max(z1, v:GetZ()), v:GetY()
      end
    end)
  end
  for _ in pairs(t.tControlPosts or {}) do nPost = nPost + 1 end
  local sSpatial = "?"
  if x0 < 1e9 then
    local r = math.max(x1 - x0, z1 - z0) / 2 + 2
    local nP, nL = H.CountFenceInBox((x0 + x1) / 2, y, (z0 + z1) / 2, r)
    sSpatial = string.format("posts=%d panels=%d r=%.0f", nP, nL, r)
  end
  table.insert(out, string.format("hab%s api(panels=%d posts=%d props=%d) spatial(%s)", tostring(nId), nPan, nPost,
    (function() local n = 0 for _ in pairs(t.tAttachableProps or {}) do n = n + 1 end return n end)(), sSpatial))
  if #out >= 8 then break end
end
return #out .. " habitats: " .. table.concat(out, " | ")
