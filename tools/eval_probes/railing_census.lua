-- Which path edges of the loaded zoo carry a fence, how the game names them, and their slope. Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/railing_census.lua --warm --keep-open
-- An edge without sRailingOverrideType is drawn with its edge type's own fence (GetEdgeBaseExternalRenderEdge, as the
-- vanilla path editor does); "deck" counts both-sides-deck edges (joins), "one" edges with deck on one side only.
local tWorld = api.world.GetWorldAPIs()
local Vector3 = require("Vector3")
local sp, vol = tWorld.spatial, tWorld.volumes
local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
local tHits = sp:CylinderQuery(Vector3:new(vCam:GetX(), -500, vCam:GetZ()), Vector3:new(vCam:GetX(), 1500, vCam:GetZ()),
  1500, sp.Flag_Path, 0, 4000)
local Deck = function(x, y, z)
  local oNav, vHit = vol:GetNavPartFromRay(Vector3:new(x, y + 0.5, z), Vector3:new(0, -1, 0))
  return oNav ~= nil and vHit ~= nil and math.abs(vHit:GetY() - y) <= 0.5
end
local tVols, tKinds, tOut, nVols, sKeys = {}, {}, {}, 0, nil
for _, e in ipairs(tHits) do
  local id = vol:GetVolumeIDFromEntityID(e)
  if id ~= nil and not tVols[id] then
    tVols[id], nVols = true, nVols + 1
    local t = vol:GetVolumeOutline(id) or {}
    for i = 1, #t do
      local a, b = t[i], t[i % #t + 1]
      if sKeys == nil then
        local tK = {}
        for k, v in pairs(a) do tK[#tK + 1] = tostring(k) .. "=" .. tostring(v) end
        for k, v in pairs(a.tEdgeStyle or {}) do tK[#tK + 1] = "style." .. tostring(k) .. "=" .. tostring(v) end
        for k, v in pairs(t.tOutlineStyle or {}) do tK[#tK + 1] = "outline." .. tostring(k) .. "=" .. tostring(v) end
        sKeys = table.concat(tK, " ")
      end
      local sOver = a.tEdgeStyle ~= nil and a.tEdgeStyle.sRailingOverrideType or nil
      local bB, sBase = pcall(vol.GetEdgeBaseExternalRenderEdge, vol, a.sEdgeType)
      local dx, dy, dz = b.vPos:GetX() - a.vPos:GetX(), b.vPos:GetY() - a.vPos:GetY(), b.vPos:GetZ() - a.vPos:GetZ()
      local L = math.sqrt(dx * dx + dz * dz)
      if L > 0.3 then
        local x, y, z = a.vPos:GetX() + dx / 2, a.vPos:GetY() + dy / 2, a.vPos:GetZ() + dz / 2
        local nx, nz = -dz / L * 0.35, dx / L * 0.35
        local p, q = Deck(x + nx, y, z + nz), Deck(x - nx, y, z - nz)
        local k = string.format("edge=%s override=%s base=%s", tostring(a.sEdgeType), tostring(sOver), bB and tostring(sBase) or "err")
        local c = tKinds[k] or {n = 0, one = 0, deck = 0, slope = 0, dyMax = 0, x = x, y = y, z = z}
        tKinds[k] = c
        c.n = c.n + 1
        if p and q then c.deck = c.deck + 1 elseif p or q then
          c.one = c.one + 1
          c.x, c.y, c.z = x, y, z
        end
        if math.abs(dy) > 0.4 then c.slope = c.slope + 1 end
        c.dyMax = math.max(c.dyMax, math.abs(dy))
      end
    end
  end
end
for k, c in pairs(tKinds) do
  tOut[#tOut + 1] = string.format("%s n=%d one=%d join=%d slope=%d dyMax=%.1f at (%.1f,%.1f,%.1f)", k, c.n, c.one, c.deck,
    c.slope, c.dyMax, c.x, c.y, c.z)
end
table.sort(tOut)
local tDb = {}
pcall(function()
  local Q = function(q, arg)
    local ps = api.database.GetPreparedStatementInstance("Paths", q)
    if arg ~= nil then api.database.BindParameter(ps, 1, arg) end
    api.database.BindComplete(ps)
    api.database.Step(ps)
    return api.database.GetAllResults(ps)
  end
  for _, r in ipairs(Q("GetRenderCategories")) do
    for _, d in ipairs(Q("GetEdgeUIDataForRenderCategory", r[1])) do
      tDb[#tDb + 1] = string.format("DB %s | %s | %s | kerb=%s | rail=%s | base=%s", r[1], tostring(d[1]), tostring(d[2]),
        tostring(d[3]), tostring(d[5]), tostring(vol:GetEdgeBaseExternalRenderEdge(d[2])))
    end
  end
end)
local tV = {}
for k in pairs(getmetatable(vol) and getmetatable(vol).__index or vol) do
  if type(k) == "string" and (string.find(k, "Edge") or string.find(k, "Rail")) then tV[#tV + 1] = k end
end
return string.format("RAILS hits=%d volumes=%d\n%s\n%s\n%s\nAPI %s", #tHits, nVols, tostring(sKeys), table.concat(tOut, "\n"),
  table.concat(tDb, "\n"), table.concat(tV, " "))
