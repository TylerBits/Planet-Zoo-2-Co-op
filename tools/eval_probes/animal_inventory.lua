-- Eval probe: inventory of habitats/aquariums and animals in the loaded park (batch 3, ANI-01..03).
--   python tools/test_live_game.py --eval-file tools/eval_probes/animal_inventory.lua --keep-open
-- Logs "PZ2ANI ..." lines: habitat entity ids + IsAquarium + position, and per animal the list it is in,
-- species, location type, boxed state, assigned habitat and position. Read-only: changes nothing.
local Bridge = require("PZ2Coop.Bridge")
local w = api.world.GetWorldAPIs()
local an, dh, hab, fac = w.animals, w.animalsDataHelpers, w.habitat, w.facilities
local out = {}
local L = function(s)
  Bridge.Log("PZ2ANI " .. s)
  out[#out + 1] = s
end
local Try = function(f, ...)
  local ok, a, b = pcall(f, ...)
  if ok then
    return a, b
  end
  return "ERR:" .. tostring(a)
end
local Pos = function(e)
  local ok, s = pcall(function()
    local p = w.transform:CalculateWorldTransform(e):GetPos()
    return string.format("%.1f,%.1f,%.1f", p:GetX(), p:GetY(), p:GetZ())
  end)
  return ok and s or "nopos"
end

local tHabs = Try(function() return fac:GetAllHabitatsEntityIDs() end)
local nH = 0
if type(tHabs) == "table" then
  for _, e in pairs(tHabs) do
    nH = nH + 1
    L(string.format("hab fac %s aq=%s ishab=%s pos=%s", tostring(e), tostring(Try(function() return hab:IsAquarium(e) end)),
      tostring(Try(function() return hab:IsHabitat(e) end)), Pos(e)))
  end
end
local tHabs2 = Try(function() return hab:GetHabitats() end)
L("habitat:GetHabitats type=" .. type(tHabs2) .. " n=" .. tostring(type(tHabs2) == "table" and #tHabs2 or tHabs2) ..
  " facHabs=" .. nH)
if type(tHabs2) == "table" then
  for i, e in pairs(tHabs2) do
    L(string.format("hab2 %s -> %s pos=%s", tostring(i), tostring(type(e) == "table" and (e.nEntityID or e.entityID) or e),
      type(e) == "number" and Pos(e) or "?"))
  end
end
for _, sList in ipairs({"AnimalListType_All", "AnimalListType_Habitat", "AnimalListType_Exhibit",
  "AnimalListType_HabitatInTradeCenterWithEntities"}) do
  local t = Try(function() return dh:GetAllAnimalEntities(dh[sList]) end)
  L(sList .. " enum=" .. tostring(dh[sList]) .. " n=" .. tostring(type(t) == "table" and #t or t))
  if type(t) == "table" and sList == "AnimalListType_All" then
    for i = 1, math.min(#t, 30) do
      local e = t[i]
      L(string.format("ani %s sp=%s loc=%s boxed=%s boxanim=%s hab=%s inhab=%s pos=%s", tostring(e),
        tostring(Try(an.GetSpecies, an, e)), tostring(Try(an.GetCurrentLocationType, an, e)),
        tostring(Try(an.IsAnimalBoxed, an, e)), tostring(Try(an.IsBoxAnimating, an, e)),
        tostring(Try(an.GetAssignedHabitatEntityID, an, e)), tostring(Try(an.IsInHabitat, an, e)), Pos(e)))
    end
  end
end
L("loc enum " .. tostring(an.CurrentLocationType) .. " create=" .. tostring(fac.CreateAnimalInHabitatAtTransform ~= nil) ..
  " createAtGate=" .. tostring(fac.CreateAnimalInHabitat ~= nil) .. " unbox=" .. tostring(an.UnboxAnimal ~= nil))
if type(an.CurrentLocationType) == "table" then
  local t = {}
  for k, v in pairs(an.CurrentLocationType) do
    t[#t + 1] = tostring(k) .. "=" .. tostring(v)
  end
  L("loc " .. table.concat(t, " "))
end
return table.concat(out, " | "):sub(1, 3000)
