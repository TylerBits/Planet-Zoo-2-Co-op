-- Eval probe (BLD-07): how far path pieces the park already holds sit over the terrain, as ground truth for
-- the mirror_place gap check. Samples every path piece within 400 m of the camera focus... of the world origin
-- and of the last mirror case, at the piece AABB centre (x, z): piece bottom minus voxel terrain height (cm).
--   python tools/test_live_game.py --eval-file tools/eval_probes/native_path_gap.lua
-- Logs "PZ2NGAP ..." lines: a histogram of gaps and up to 40 sample pieces.
local Vector3 = require("Vector3")
local Bridge = require("PZ2Coop.Bridge")
local w = api.world.GetWorldAPIs()
local nTerrain = w.CameraModeManager:GetVoxelTerrainID()
local nFlag = w.spatial.Flag_Path
local c = rawget(_G, "__PZ2CoopLastMirrorCase")
local Ground = function(x, z)
  local bOk, n = pcall(function() return w.voxelterrain:RayCast(nTerrain, Vector3:new(x, 300, z), Vector3:new(0, -1, 0), 600) end)
  return bOk and type(n) == "number" and (300 - n) or nil
end
local tHits = w.spatial:CylinderQuery(Vector3:new(0, -200, 0), Vector3:new(0, 400, 0), 1500, nFlag, 0, 4000) or {}
local tHist, nSamples, nShown = {}, 0, 0
for _, nHit in ipairs(tHits) do
  local bOk, vMin, vMax = pcall(function() return w.spatial:GetShapeAABB(nHit) end)
  if bOk and vMin ~= nil and vMax ~= nil then
    local x, z = (vMin:GetX() + vMax:GetX()) / 2, (vMin:GetZ() + vMax:GetZ()) / 2
    local bMirror = c ~= nil and c.rProbe ~= nil and z > c.rProbe.z0 - 30 and z < c.rProbe.z1 + 30
    local y = Ground(x, z)
    if y ~= nil and not bMirror then
      local nGap = math.floor((vMin:GetY() - y) * 100 + 0.5)
      local nBin = math.floor(nGap / 5) * 5
      tHist[nBin] = (tHist[nBin] or 0) + 1
      nSamples = nSamples + 1
      if nShown < 40 then
        nShown = nShown + 1
        Bridge.Log(string.format("PZ2NGAP piece %.1f %.1f bottom=%.2f top=%.2f ground=%.2f gap=%d", x, z, vMin:GetY(),
          vMax:GetY(), y, nGap))
      end
    end
  end
end
local tBins = {}
for k in pairs(tHist) do
  table.insert(tBins, k)
end
table.sort(tBins)
local tParts = {}
for _, k in ipairs(tBins) do
  table.insert(tParts, k .. ":" .. tHist[k])
end
local sOut = "PZ2NGAP hits=" .. #tHits .. " samples=" .. nSamples .. " hist(cm,5cm bins) " .. table.concat(tParts, " ")
Bridge.Log(sOut)
Bridge.Flush(true)
return sOut
