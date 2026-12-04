-- Eval probe (test park): does a spawned kinematic capsule (components copied from vanilla firstpersoncollider.lua)
-- stop a physics ray / body? Spawns one horizontal capsule per classification near the camera and casts every
-- physics flag through it. Run twice: the first run spawns, the second measures and destroys.
--   python tools/test_live_game.py --eval-file tools/eval_probes/vehicle_collider_probe.lua --warm --keep-open
local api = _G.api
local Vector3 = require("Vector3")
local Quaternion = require("Quaternion")
local TransformQ = require("TransformQ")
local w = api.world.GetWorldAPIs()
local ph = api.physics
local g = rawget(_G, "__PZ2CoopColProbe")
if g == nil then
  local v = w.CameraModeManager:GetPosYPRZoom()
  g = {t = {}, x = v:GetX(), y = v:GetY() + 60, z = v:GetZ()}
  for i, sClass in ipairs({"FirstPersonCharacter", "Building", "Scenery"}) do
    local tPrefab = {Components = {
      Transform = {},
      PhysicsCapsuleShape = {Length = 4.0, Radius = 0.25},
      PhysicsRigidBody = {ClassificationName = sClass, CollisionCallbackEnabled = false, CollisionEnabled = true,
        DesiredSolverSubStepHz = 58, EstimateKinematicVelocity = true, Mass = 15, MaxAngularSpeed = -1,
        MaxLinearSpeed = -1, MinKinematicMoveDistance = 0, PhysicsShapeEntity = ".", PhysicsShapeType = "Capsule",
        PhysicsWorldEntity = "/MainPhysicsWorld", ShapeOffset = Vector3:new(0, 0, 0),
        ShapeRotationOffset = Vector3:new(0, 0, 0), SpatialEnabled = true, StartEnabled = true,
        StartKinematicallyDriven = true, SurfaceName = "Default"},
    }}
    local tr = TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(0, 0, 0)), Vector3:new(g.x + i * 12, g.y, g.z))
    local token = api.entity.CreateRequestCompletionToken()
    local sName = "PZ2CoopColProbe" .. sClass
    local bC, oC = pcall(api.entity.CompilePrefab, tPrefab, sName)
    local bOk, n = pcall(api.entity.InstantiatePrefab, sClass == "FirstPersonCharacter" and "FirstPersonCollider" or sName, sName, token, tr)
    g.sCompile = tostring(g.sCompile or "") .. " " .. tostring(bC) .. "/" .. tostring(oC)
    g.t[i] = {sClass = sClass, nId = bOk and n or nil, err = not bOk and tostring(n) or nil, x = g.x + i * 12}
  end
  rawset(_G, "__PZ2CoopColProbe", g)
  local o = {}
  for _, t in ipairs(g.t) do o[#o + 1] = t.sClass .. " id=" .. tostring(t.nId) .. " err=" .. tostring(t.err) end
  return "COLPROBE compile=" .. tostring(g.sCompile) .. " spawned " .. table.concat(o, " | ")
end
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
local out = {}
for _, t in ipairs(g.t) do
  for sAxis, d in pairs({x = {1, 0, 0}, y = {0, 1, 0}, z = {0, 0, 1}}) do
    local a = Vector3:new(t.x - d[1] * 4, g.y - d[2] * 4, g.z - d[3] * 4)
    local b = Vector3:new(t.x + d[1] * 4, g.y + d[2] * 4, g.z + d[3] * 4)
    for k, f in pairs(ph) do
      if type(k) == "string" and k:sub(1, 5) == "Flag_" and type(f) == "number" then
        local bOk, h = pcall(ph.RayCast, nPhys, a, b, f, 1)
        if bOk and type(h) == "table" and h[1] ~= nil then
          out[#out + 1] = string.format("%s.%s:%s d=%.2f", t.sClass, sAxis, k:sub(6), h[1].nDistance or -1)
        end
      end
    end
  end
  local bT, vT = pcall(function() return w.transform:CalculateWorldTransform(t.nId):GetPos() end)
  out[#out + 1] = "0_" .. t.sClass .. " has=" .. tostring(select(2, pcall(w.transform.HasTransform, w.transform, t.nId))) ..
    " pos=" .. (bT and string.format("(%.1f,%.1f,%.1f)", vT:GetX(), vT:GetY(), vT:GetZ()) or tostring(vT)) ..
    string.format(" want=(%.1f,%.1f,%.1f)", t.x, g.y, g.z)
  if t.nId ~= nil then pcall(api.entity.DestroyEntity, t.nId) end
end
rawset(_G, "__PZ2CoopColProbe", nil)
table.sort(out)
return "COLPROBE hits " .. (#out > 0 and table.concat(out, " ") or "none")
