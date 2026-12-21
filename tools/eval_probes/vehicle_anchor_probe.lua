-- VEH-13: which entity above a research car's VehicleSpawnPoint is the placed outpost (a key both players share), and how
-- many spawn points and cars one outpost has.
--   python tools/test_live_game.py --eval-file tools/eval_probes/vehicle_anchor_probe.lua --warm --keep-open
local tWorld = api.world.GetWorldAPIs()
local tr = tWorld.transform
local out = {}
local P = function(e)
  local ok, s = pcall(function()
    local v = tr:CalculateWorldTransform(e):GetPos()
    return string.format("(%.2f,%.2f,%.2f)", v:GetX(), v:GetY(), v:GetZ())
  end)
  return ok and s or "(no transform)"
end
local N = function(e)
  local ok, s = pcall(api.entity.GetEntityName, e)
  return ok and tostring(s) or "?"
end
local Vehicles = require("PZ2Coop.Vehicles")
local st = Vehicles.GetState()
local n = 0
for sVid, tV in pairs(st.tVehicles or {}) do
  n = n + 1
  local v = tV.nVehicle
  out[#out + 1] = string.format("CAR key=%s ent=%s %s %s", sVid, tostring(v), N(v), P(v))
  local bSp, nSp = pcall(tWorld.vehicles.GetSpawnPoint, tWorld.vehicles, v)
  local e = bSp and nSp or nil
  for i = 0, 7 do
    if e == nil then break end
    local bPl, nPl = pcall(function() return tWorld.scenery_puppets:EntityIDToPlacementID(e) end)
    local bRn, sRn = pcall(function() return tWorld.placement:GetPartResourceName(nPl) end)
    out[#out + 1] = string.format("  up%d ent=%s name=%s pos=%s placement=%s part=%s", i, tostring(e), N(e), P(e),
      tostring(bPl and nPl or nil), tostring(bRn and sRn or nil))
    local bPar, nPar = pcall(tr.GetParent, tr, e)
    e = bPar and nPar or nil
  end
end
local tKeys = {}
for _, api_ in ipairs({"vehicles", "research"}) do
  local mt = getmetatable(tWorld[api_] or {})
  local t = type(mt) == "table" and (type(mt.__index) == "table" and mt.__index or mt) or {}
  for k in pairs(t) do tKeys[#tKeys + 1] = api_ .. "." .. tostring(k) end
end
table.sort(tKeys)
out[#out + 1] = "API " .. table.concat(tKeys, " ")
table.insert(out, 1, "ANCHOR cars=" .. n)
return table.concat(out, "\n")
