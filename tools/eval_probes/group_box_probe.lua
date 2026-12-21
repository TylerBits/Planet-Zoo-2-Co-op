-- VEH-13: do building groups hold nameless path-joint parts, and does the union of spatial:GetShapeAABB over the named
-- members match the engine's own group box (scenery_group:CalculateBuildingGroupAABB)?
--   python tools/test_live_game.py --eval-file tools/eval_probes/group_box_probe.lua --warm --keep-open
local w = api.world.GetWorldAPIs()
local V = require("Vector3")
local c = w.CameraModeManager:GetPosYPRZoom()
local nFlags = 0
for _, k in ipairs({"Flag_Scenery", "Flag_Enrichment", "Flag_Facility", "Flag_Building"}) do
  local ok, v = pcall(function() return w.spatial[k] end)
  if ok and type(v) == "number" then nFlags = nFlags | v end
end
local tHits = w.spatial:CylinderQuery(V:new(c:GetX(), -500, c:GetZ()), V:new(c:GetX(), 1500, c:GetZ()), 1500, nFlags, 0, 20000)
local seen, out, n, nJoint, nClose, nWorst = {}, {}, 0, 0, 0, 0
for _, e in ipairs(tHits) do
  local ok, pid = pcall(w.scenery_puppets.EntityIDToPlacementID, w.scenery_puppets, e)
  local okG, g = pcall(w.scenery_group.TryGetBuildingGroupForPart, w.scenery_group, ok and pid or -1)
  if ok and okG and g ~= nil and not seen[g] then
    seen[g] = true
    local a, b = w.scenery_group:CalculateBuildingGroupAABB(g)
    local tM = w.scenery_group:GetGroupMembers(g) or {}
    local lo, hi, nBad, nNo = {math.huge, math.huge, math.huge}, {-math.huge, -math.huge, -math.huge}, 0, 0
    local sBad = ""
    for _, m in ipairs(tM) do
      local okN, sN = pcall(w.placement.GetPartResourceName, w.placement, m)
      local okE, nE = pcall(w.scenery_puppets.PlacementIDToEntityID, w.scenery_puppets, m)
      if not okN or sN == nil or sN == "" then
        nBad = nBad + 1
        sBad = sBad .. " m" .. tostring(m) .. "=" .. tostring(okN and sN) .. "/ent " .. tostring(okE and nE)
      else
        local okB, p, q = pcall(w.spatial.GetShapeAABB, w.spatial, nE)
        if okB and p ~= nil and q ~= nil then
          lo = {math.min(lo[1], p:GetX()), math.min(lo[2], p:GetY()), math.min(lo[3], p:GetZ())}
          hi = {math.max(hi[1], q:GetX()), math.max(hi[2], q:GetY()), math.max(hi[3], q:GetZ())}
        else
          nNo = nNo + 1
        end
      end
    end
    if a ~= nil and b ~= nil and #tM > 0 then
      n = n + 1
      local dx = (lo[1] + hi[1]) / 2 - (a:GetX() + b:GetX()) / 2
      local dz = (lo[3] + hi[3]) / 2 - (a:GetZ() + b:GetZ()) / 2
      local d = math.sqrt(dx * dx + dz * dz)
      if nBad == 0 and nNo == 0 then
        if d < 0.02 then nClose = nClose + 1 else nWorst = math.max(nWorst, d) end
      end
      if nBad > 0 then nJoint = nJoint + 1 end
      if #out < 14 and (nBad > 0 or d > 0.02) then
        out[#out + 1] = string.format("g=%s members=%d nameless=%d noshape=%d centre off=%.3f size %.2fx%.2f vs %.2fx%.2f%s", tostring(g), #tM,
          nBad, nNo, d, hi[1] - lo[1], hi[3] - lo[3], b:GetX() - a:GetX(), b:GetZ() - a:GetZ(), sBad:sub(1, 60))
      end
    end
  end
end
table.insert(out, 1, string.format("flags=" .. nFlags .. " GROUPS n=%d with nameless=%d centre within 2 cm=%d worst=%.2f hits=%d", n, nJoint, nClose, nWorst, #tHits))
return table.concat(out, "\n")
