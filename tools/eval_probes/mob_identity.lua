-- Eval probe: persistent identity of staff and habitat animals (mob mirror, docs/ARCHITECTURE.md section 3F). Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/mob_identity.lua --warm --keep-open
local w = api.world.GetWorldAPIs()
local st, an, dh = w.staff, w.animals, w.animalsDataHelpers
local T = function(f, ...) local ok, v = pcall(f, ...) if not ok then return "ERR" end return tostring(v) end
local P = function(e)
  local ok, r = pcall(function()
    local p = w.transform:CalculateWorldTransform(e):GetPos()
    return string.format("%.1f,%.1f,%.1f", p:GetX(), p:GetY(), p:GetZ())
  end)
  return ok and r or "nopos"
end
local out = {}
for _, e in ipairs(st:GetAllStaffEntities()) do
  out[#out + 1] = "S" .. e .. ":type" .. T(st.GetStaffMemberType, st, e) .. ":id" .. T(st.GetStaffID, st, e) ..
    ":raw" .. T(st.GetStaffRawName, st, e) .. "@" .. P(e)
end
for _, e in ipairs(dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)) do
  out[#out + 1] = "A" .. e .. ":" .. T(an.GetSpecies, an, e) .. ":" .. T(an.EntityIDToAnimalGUID, an, e) ..
    ":vis" .. T(an.GetAnimalVisual, an, e) .. "@" .. P(e)
end
for _, n in ipairs({"navigationrequests", "motiongraph", "animalanimation", "animationprototype", "guests"}) do
  out[#out + 1] = n .. "=" .. type(w[n])
end
return table.concat(out, " ")
