-- Eval probe: habitats and habitat animals in the loaded park (batch 3). Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/animal_inventory.lua --warm --keep-open
-- Only calls verified safe in the Career zoo. animals:IsAnimalBoxed / IsBoxAnimating / GetCurrentLocationType /
-- IsInHabitat, habitat:IsAquarium / IsHabitat or the HabitatInTradeCenterWithEntities list crashed the game there
-- (PlanetZoo2.exe+0x36da7d, 2026-11-29); bisect them one at a time before adding any back.
local w = api.world.GetWorldAPIs()
local dh, an = w.animalsDataHelpers, w.animals
local P = function(e)
  local ok, s = pcall(function()
    local p = w.transform:CalculateWorldTransform(e):GetPos()
    return string.format("%.0f,%.0f,%.0f", p:GetX(), p:GetY(), p:GetZ())
  end)
  return ok and s or "nopos"
end
local out = {}
for _, n in ipairs({"AnimalListType_All", "AnimalListType_Habitat", "AnimalListType_Exhibit"}) do
  out[#out + 1] = n .. "=" .. #dh:GetAllAnimalEntities(dh[n])
end
for _, e in ipairs(w.facilities:GetAllHabitatsEntityIDs()) do
  out[#out + 1] = "fhab" .. e .. "@" .. P(e)
end
out[#out + 1] = "habitat:GetHabitats=" .. #w.habitat:GetHabitats()
for _, e in ipairs(dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)) do
  out[#out + 1] = "a" .. e .. ":" .. tostring(an:GetSpecies(e)) .. ":hab" .. tostring(an:GetAssignedHabitatEntityID(e)) ..
    "@" .. P(e)
end
return table.concat(out, " ")
