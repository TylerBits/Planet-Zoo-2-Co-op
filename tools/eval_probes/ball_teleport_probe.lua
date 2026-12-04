-- Eval probe: does a per-frame SetTransform overlay (as PhysicsSync's guest does) move the ball's Havok body?
-- Run 1 overlays the ball 3 m along +Z every frame for 1 s, sampling the pose read BEFORE each write (the solver's
-- pose); run 2 (>= 3 s later) reports where the ball rests once the overlay stopped.
--   python tools/test_live_game.py --eval-file tools/eval_probes/ball_teleport_probe.lua --warm --keep-open
local api = _G.api
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Quaternion = require("Quaternion")
local w = api.world.GetWorldAPIs()
local PS = require("PZ2Coop.PhysicsSync")
local g = rawget(_G, "__PZ2CoopTpProbe")
if g == nil then
  PS.Install()
  PS.BuildRoster()
  local nEnt
  for _, o in pairs(PS.GetStateForTest().tHostObjs) do nEnt = o.nEnt end
  local tr = w.transform:CalculateWorldTransform(nEnt)
  local p = tr:GetPos()
  g = {nEnt = nEnt, x = p:GetX(), y = p:GetY(), z = p:GetZ(), q = Quaternion.FromFU(tr:GetF(), tr:GetU()), t = 0, log = {}}
  g.fnOrig = PS.Update
  PS.Update = function(_nDt)
    g.fnOrig(_nDt)
    g.t = g.t + (_nDt or 0.016)
    if g.t > 1.0 then return end
    local bp = w.transform:CalculateWorldTransform(g.nEnt):GetPos()
    if #g.log < 10 and math.floor(g.t * 8) ~= g.nTick then
      g.nTick = math.floor(g.t * 8)
      g.log[#g.log + 1] = string.format("t=%.2f pre=(%.2f,%.2f,%.2f)", g.t, bp:GetX(), bp:GetY(), bp:GetZ())
    end
    w.transform:SetTransform(g.nEnt, TransformQ.FromOrPos(g.q, Vector3:new(g.x, g.y + 0.05, g.z + 3)))
  end
  rawset(_G, "__PZ2CoopTpProbe", g)
  return string.format("TPPROBE start ball=%s (%.2f,%.2f,%.2f)", tostring(nEnt), g.x, g.y, g.z)
end
PS.Update = g.fnOrig
rawset(_G, "__PZ2CoopTpProbe", nil)
local bp = w.transform:CalculateWorldTransform(g.nEnt):GetPos()
return string.format("TPPROBE %s || rest=(%.2f,%.2f,%.2f)", table.concat(g.log, " | "), bp:GetX(), bp:GetY(), bp:GetZ())
