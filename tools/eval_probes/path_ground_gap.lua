-- Eval probe (BLD-07): terrain under the last mirror_place path case, and the path terrain-action constants.
-- Run in a game that just ran a path case and is still open:
--   python tools/test_live_game.py --plan mirror_place --case mp_path_own --keep-open
--   python tools/test_live_game.py --eval-file tools/eval_probes/path_ground_gap.lua
-- Logs "PZ2GAP ..." lines: the volumes/editors TerrainAction constants, the path tool's current action, and per
-- 1 m cell of the ref and mirror areas: path piece bottom/top (spatial AABBs of pieces hit in the cell), the
-- voxel terrain ray hit from above, and the ray hit from 1 m under the path bottom upwards.
local Vector3 = require("Vector3")
local Bridge = require("PZ2Coop.Bridge")
local L = rawget(_G, "__PZ2CoopRegionSyncLogic")
local c = rawget(_G, "__PZ2CoopLastMirrorCase")
local w = api.world.GetWorldAPIs()
local tOut = {}
local Out = function(_s)
  table.insert(tOut, _s)
  Bridge.Log("PZ2GAP " .. _s)
end

local tConsts = {}
for _, sApi in ipairs({"volumes", "editors"}) do
  pcall(function()
    for k, v in pairs(w[sApi]) do
      if type(k) == "string" and (k:find("TerrainAction", 1, true) or k:find("Flatten", 1, true)) then
        table.insert(tConsts, sApi .. "." .. k .. "=" .. tostring(v))
      end
    end
  end)
end
table.sort(tConsts)
Out("consts " .. table.concat(tConsts, " "))
Out("vc action=" .. tostring(select(2, pcall(function() return w.volumes:GetVCTerrainAction() end))))
if L == nil or c == nil or c.rRef == nil then
  Out("no path case in this session")
  Bridge.Flush(true)
  return table.concat(tOut, " | ")
end

local nTerrain = w.CameraModeManager:GetVoxelTerrainID()
local Down = function(x, y, z)
  local bOk, n = pcall(function() return w.voxelterrain:RayCast(nTerrain, Vector3:new(x, y, z), Vector3:new(0, -1, 0), 400) end)
  return bOk and type(n) == "number" and (y - n) or nil
end
local Up = function(x, y, z)
  local bOk, n = pcall(function() return w.voxelterrain:RayCast(nTerrain, Vector3:new(x, y, z), Vector3:new(0, 1, 0), 50) end)
  return bOk and type(n) == "number" and (y + n) or nil
end
local nFlag = w.spatial.Flag_Path
local Cell = function(x, z, y0, y1)
  local tHits = w.spatial:CylinderQuery(Vector3:new(x, y0, z), Vector3:new(x, y1, z), 0.25, nFlag, 0, 64) or {}
  local tBox = nil
  for _, nHit in ipairs(tHits) do
    local bOk, vMin, vMax = pcall(function() return w.spatial:GetShapeAABB(nHit) end)
    if bOk and vMin ~= nil and vMax ~= nil then
      tBox = L.Grow(tBox, vMin, vMax)
    end
  end
  return tBox, #tHits
end
local f = function(n) return n and string.format("%.2f", n) or "nil" end
for _, t in ipairs({{"ref", c.rRef}, {"mirror", c.rMirror and L.Shift(c.rRef, 50) or nil}}) do
  local r = t[2]
  if r ~= nil then
    local nCells, nWorst, nSum = 0, 0, 0
    for x = math.floor(r.x0) + 0.5, r.x1, 2 do
      for z = math.floor(r.z0) + 0.5, r.z1, 2 do
        local tBox, nHits = Cell(x, z, r.y0 - 5, r.y1 + 5)
        if tBox ~= nil then
          local yDown = Down(x, tBox.y1 + 3, z)
          local yUp = Up(x, tBox.y0 - 1, z)
          nCells = nCells + 1
          if nCells <= 60 then
            Out(string.format("cell %s %s %.1f %.1f bottom=%s top=%s down=%s up=%s hits=%d", t[1], c.sName or "?", x, z,
              f(tBox.y0), f(tBox.y1), f(yDown), f(yUp), nHits))
          end
        end
      end
    end
    Out(t[1] .. " cells=" .. nCells)
  end
end
Bridge.Flush(true)
return "PZ2GAP lines=" .. #tOut
