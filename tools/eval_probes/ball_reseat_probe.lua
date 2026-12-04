-- Eval probe: can a dynamic ball be re-seated by DestroyEntity + InstantiatePrefab(<prefab from entity name>) at a
-- new pose, and does its spawner react (spawn another ball)? Run 1 re-seats 2 m along -Z; run 2 (>= 5 s later)
-- lists every enrichment entity.
--   python tools/test_live_game.py --eval-file tools/eval_probes/ball_reseat_probe.lua --warm --keep-open
local api = _G.api
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Quaternion = require("Quaternion")
local w = api.world.GetWorldAPIs()
local sp = w.spatial
local ListAll = function()
  local o = {}
  for _, e in ipairs(sp:CylinderQuery(Vector3:new(0, -100, 0), Vector3:new(0, 500, 0), 2000, sp.Flag_Enrichment, 0, 512) or {}) do
    local p = w.transform:CalculateWorldTransform(e):GetPos()
    o[#o + 1] = string.format("%s:%s (%.2f,%.2f,%.2f)", tostring(e), tostring(api.entity.GetEntityName(e)), p:GetX(), p:GetY(), p:GetZ())
  end
  return table.concat(o, "; ")
end
if rawget(_G, "__PZ2CoopReseat") ~= nil then
  rawset(_G, "__PZ2CoopReseat", nil)
  return "RESEAT after: " .. ListAll()
end
rawset(_G, "__PZ2CoopReseat", true)
local nBall
for _, e in ipairs(sp:CylinderQuery(Vector3:new(0, -100, 0), Vector3:new(0, 500, 0), 2000, sp.Flag_Enrichment, 0, 512) or {}) do
  local s = tostring(api.entity.GetEntityName(e))
  if s:find("ball_Game") then nBall = e end
end
local sName = tostring(api.entity.GetEntityName(nBall))
local sPrefab = sName:match("^_Prefab ([^ ]+)")
local tr = w.transform:CalculateWorldTransform(nBall)
local p = tr:GetPos()
local q = Quaternion.FromFU(tr:GetF(), tr:GetU())
local before = ListAll()
local bD, eD = pcall(api.entity.DestroyEntity, nBall)
local bI, nNew = pcall(api.entity.InstantiatePrefab, sPrefab, "PZ2CoopReseatBall", api.entity.CreateRequestCompletionToken(),
  TransformQ.FromOrPos(q, Vector3:new(p:GetX(), p:GetY() + 0.05, p:GetZ() - 2)))
return string.format("RESEAT prefab=%s destroy=%s/%s inst=%s/%s before: %s", tostring(sPrefab), tostring(bD), tostring(eD), tostring(bI), tostring(nNew), before)
