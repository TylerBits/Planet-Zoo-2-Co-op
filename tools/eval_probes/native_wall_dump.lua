-- Native habitat walls (Career zoo): complete flag, and the full GetAllData of the first habitat's posts and
-- panels, to compare with walls Lua builds (habitat_loop_variants.lua: habitats stay incomplete).
local api = _G.api
local tWorld = api.world.GetWorldAPIs()
local hb = tWorld.habitatboundary
local Fmt = function(v)
  local bV, x, y, z = pcall(function() return v:GetX(), v:GetY(), v:GetZ() end)
  if bV and type(x) == "number" then return string.format("(%.2f,%.2f,%.2f)", x, y, z) end
  if type(v) == "table" then
    local t = {}
    for k, w in pairs(v) do table.insert(t, tostring(k) .. "=" .. tostring(w)) end
    return "{" .. table.concat(t, ",") .. "}"
  end
  return tostring(v)
end
local Dump = function(o)
  local t = {}
  for k, v in pairs(o:GetAllData() or {}) do
    if k ~= "oStartControlPost" and k ~= "oEndControlPost" then table.insert(t, tostring(k) .. "=" .. Fmt(v)) end
  end
  table.sort(t)
  return table.concat(t, " ")
end
local out = {}
for _, nEnt in pairs(tWorld.facilities:GetAllHabitatsEntityIDs() or {}) do
  local nId = tWorld.habitat:GetHabitatIDFromEntityID(nEnt)
  table.insert(out, "hab" .. tostring(nId) .. " complete=" .. tostring(tWorld.habitat:IsHabitatBoundaryComplete(nId)))
end
local nEnt = (tWorld.facilities:GetAllHabitatsEntityIDs() or {})[1]
for _, e in pairs(tWorld.facilities:GetAllHabitatsEntityIDs() or {}) do nEnt = e break end
if nEnt ~= nil then
  local t = hb:GetBoundaryObjectsForHabitat(tWorld.habitat:GetHabitatIDFromEntityID(nEnt)) or {}
  local n = 0
  for o in pairs(t.tControlPosts or {}) do
    n = n + 1
    if n <= 2 then table.insert(out, "POST " .. Dump(o)) end
  end
  n = 0
  for o in pairs(t.tPanels or {}) do
    n = n + 1
    if n <= 2 then table.insert(out, "PANEL " .. Dump(o)) end
  end
  for o in pairs(t.tAttachableProps or {}) do
    table.insert(out, "PROP " .. Dump(o))
    break
  end
end
return table.concat(out, " || ")
