local owner = api.player.GetGameOwner()
local ident = api.save.GetIdentForSaveID(api.save.ID_Zoo)
local ok, done, t = api.save.GetExistingSaves(owner, ident)
if not (ok and done and type(t) == "table") then return "enum not ready ok=" .. tostring(ok) .. " done=" .. tostring(done) end
for _, tok in ipairs(t) do
  if api.save.GetSaveCustomName(tok) == "CAREER_0_Career_Zoo_01_01" then
    local pls = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
    local r1, r2 = pls:LoadParkFromSaveToken(tok, false)
    return "load ok=" .. tostring(r1) .. " err=" .. tostring(r2)
  end
end
return "career save not found"
