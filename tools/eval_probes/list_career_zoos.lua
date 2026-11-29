-- Eval probe: list the Career zoo saves this player has (names for animal_career-style plans).
local owner = api.player.GetGameOwner()
local ident = api.save.GetIdentForSaveID(api.save.ID_Zoo)
local ok, done, t = api.save.GetExistingSaves(owner, ident)
if not (ok and done and type(t) == "table") then return "enum not ready ok=" .. tostring(ok) .. " done=" .. tostring(done) end
local out = {}
for _, tok in ipairs(t) do
  local n = api.save.GetSaveCustomName(tok)
  if n and string.find(string.lower(n), "career", 1, true) then table.insert(out, n) end
end
table.sort(out)
return #out .. " career saves: " .. table.concat(out, " | ")
