-- Eval probe: what are glass path-tunnel walls made of, and can explore-mode walking collide with them?
--   Set _G.PZ2COOP_SIM_AT = {x, y, z} (a point on the tunnel floor) and _G.PZ2COOP_SIM_DIR = {dx, dz} (sideways,
--   toward a tunnel wall), then run the file through test_live_game.py --eval --warm --keep-open.
-- Reports: (1) per api.physics Flag_* a horizontal ray toward the wall at knee/chest/eye height (hit dist, normal,
-- entity, name); (2) per tWorld.spatial Flag_* the entity names within 3 m; (3) a 60-step lateral walk through the
-- live (PZ2Coop-wrapped) WalkingCamera.SweepAndSlide and how far it got.
local api = _G.api
local Vector3 = require("Vector3")
local WalkingCamera = require("Components.Cameras.WalkingCamera")
local CameraUtils = require("Components.Cameras.CameraUtils")
local tWorld = api.world.GetWorldAPIs()
local sp, puppets, placement = tWorld.spatial, tWorld.scenery_puppets, tWorld.placement
local out = {}
local tAt, tDir = rawget(_G, "PZ2COOP_SIM_AT"), rawget(_G, "PZ2COOP_SIM_DIR")
if type(tAt) ~= "table" or type(tDir) ~= "table" then
  return "set _G.PZ2COOP_SIM_AT and _G.PZ2COOP_SIM_DIR"
end
local dLen = math.sqrt(tDir[1] ^ 2 + tDir[2] ^ 2)
local dx, dz = tDir[1] / dLen, tDir[2] / dLen
local F = function(_v)
  return _v and string.format("(%.2f,%.2f,%.2f)", _v:GetX(), _v:GetY(), _v:GetZ()) or "nil"
end
local NameOf = function(_nEnt)
  if _nEnt == nil then
    return "nil"
  end
  local nCur = _nEnt
  for _ = 1, 4 do
    local bP, nPid = pcall(puppets.EntityIDToPlacementID, puppets, nCur)
    if bP and nPid ~= nil then
      local bR, sRes = pcall(placement.GetPartResourceName, placement, nPid)
      if bR and type(sRes) == "string" then
        return sRes
      end
    end
    local bPar, nPar = pcall(tWorld.transform.GetParent, tWorld.transform, nCur)
    if not bPar or nPar == nil or nPar == nCur then
      break
    end
    nCur = nPar
  end
  local bN, sN = pcall(api.entity.GetName, _nEnt)
  return bN and tostring(sN) or "?"
end

local voxelTerrainID = tWorld.CameraModeManager:GetVoxelTerrainID()
local vFloor = CameraUtils.FocusRaycast(tWorld, voxelTerrainID, Vector3:new(tAt[1], tAt[2] + 1.0, tAt[3]),
  -Vector3.YAxis, true, true, true)
if vFloor == nil then
  return "no floor under " .. F(Vector3:new(tAt[1], tAt[2], tAt[3]))
end
table.insert(out, "floor=" .. F(vFloor) .. string.format(" dir=(%.2f,%.2f)", dx, dz))
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")

-- (1) physics flags, one ray per flag per height
local tFlags = {}
for k, v in pairs(api.physics) do
  if type(k) == "string" and string.sub(k, 1, 5) == "Flag_" and type(v) == "number" then
    tFlags[#tFlags + 1] = k
  end
end
table.sort(tFlags)
for _, sFlag in ipairs(tFlags) do
  local tH = {}
  for _, nH in ipairs({0.4, 1.0, 1.55}) do
    local vA = vFloor:PlusY(nH)
    local vB = Vector3:new(vA:GetX() + dx * 4.0, vA:GetY(), vA:GetZ() + dz * 4.0)
    local bOk, tRes = pcall(api.physics.RayCast, nPhys, vA, vB, api.physics[sFlag], 1)
    local t = bOk and type(tRes) == "table" and tRes[1] or nil
    if t ~= nil then
      tH[#tH + 1] = string.format("h%.2f d=%.2f n=%s ent=%s %s", nH, t.nDistance or -1, F(t.vNormal),
        tostring(t.nEntityID), NameOf(t.nEntityID))
    end
  end
  if #tH > 0 then
    table.insert(out, sFlag .. "{" .. table.concat(tH, "; ") .. "}")
  end
end

-- (2) spatial flags
for k, v in pairs(sp) do
  if type(k) == "string" and string.sub(k, 1, 5) == "Flag_" and type(v) == "number" then
    local bQ, tHits = pcall(sp.SphereQuery, sp, vFloor:PlusY(1.0), 3.0, v, 0, 16)
    if bQ and type(tHits) == "table" and #tHits > 0 then
      local tN, tSeen = {}, {}
      for _, nEnt in ipairs(tHits) do
        local s = NameOf(nEnt)
        if not tSeen[s] then
          tSeen[s] = true
          tN[#tN + 1] = s
        end
      end
      table.insert(out, "sp." .. k .. "[" .. #tHits .. "]{" .. table.concat(tN, ",") .. "}")
    end
  end
end

-- (3) lateral walk through the live wrapped SweepAndSlide
local nFlags = WalkingCamera.GetCollisionFlags(true)
local nRadius = CameraUtils.tweakableRadius:GetValue()
local vPos = vFloor:PlusY(1.55)
local vStart = vPos
for _ = 1, 60 do
  local vGoal = Vector3:new(vPos:GetX() + dx * (2.0 / 60), vPos:GetY(), vPos:GetZ() + dz * (2.0 / 60))
  vPos = WalkingCamera.SweepAndSlide(nPhys, vPos, vGoal, nFlags, nRadius, 4)
end
local nGot = (vPos:GetX() - vStart:GetX()) * dx + (vPos:GetZ() - vStart:GetZ()) * dz
table.insert(out, string.format("walk lateral 2.00 m -> moved %.2f m end=%s", nGot, F(vPos)))
return table.concat(out, " | ")
