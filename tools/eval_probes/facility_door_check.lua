-- Eval probe: facility doors in the loaded park: index count, scan start, and a walking sweep through each
-- doorway (both ways) against its current GateOpen state. Optional _G.PZ2COOP_FD_TOGGLE = n toggles the n-th door first.
--   python tools/test_live_game.py --eval-file tools/eval_probes/facility_door_check.lua --warm --keep-open
local api = _G.api
local Vector3 = require("Vector3")
local Actions = require("PZ2Coop.Actions")
local W = require("Components.Cameras.WalkingCamera")
local w = api.world.GetWorldAPIs()
local nPhys, nFlags = api.entity.FindEntityByName("MainPhysicsWorld"), W.GetCollisionFlags(true)
local tDoors = {}
Actions.FacilityDoorsNear(0, 0, 0, 1) -- fresh scan
local s = rawget(_G, "__PZ2CoopActionsState")
for nId in pairs(s.tFacDoors or {}) do
  local p = w.transform:CalculateWorldTransform(nId):GetPos()
  for _, d in ipairs(Actions.FacilityDoorsNear(p:GetX(), p:GetY(), p:GetZ(), 0.2)) do
    if d.nEntityID == nId then tDoors[#tDoors + 1] = d end
  end
end
table.sort(tDoors, function(a, b) return a.nEntityID < b.nEntityID end)
local out = {}
local nT = rawget(_G, "PZ2COOP_FD_TOGGLE")
if type(nT) == "number" and tDoors[nT] ~= nil then
  local d = tDoors[nT]
  rawset(_G, "PZ2COOP_FD_TOGGLE", nil)
  return "toggle " .. d.nEntityID .. " -> " .. tostring(Actions.TriggerInteraction({kind = "door", nEntityID = d.nEntityID,
    x = d.gx, y = d.gy, z = d.gz, sStyle = "facility"}))
end
for i, d in ipairs(tDoors) do
  local nx, nz = -d.rz, d.rx
  local y = d.gy + W.GetDefaultWalkingHeight()
  local tR = {}
  for _, k in ipairs({1, -1}) do
    local x, yy, z = d.gx - nx * k, y, d.gz - nz * k
    for _ = 1, 60 do
      local v = W.SweepAndSlide(nPhys, Vector3:new(x, yy, z), Vector3:new(x + nx * k / 30, yy, z + nz * k / 30), nFlags, 0.15, 4)
      x, z = v:GetX(), v:GetZ()
    end
    tR[#tR + 1] = string.format("%.2f", ((x - d.gx) * nx + (z - d.gz) * nz) * k)
  end
  local _, nOpen = pcall(w.motiongraph.GetDataStreamValue, w.motiongraph, d.nEntityID, "GateOpen", "Gate")
  out[#out + 1] = string.format("#%d id=%d (%.1f,%.1f,%.1f) open=%s locked=%s past=%s/%s", i, d.nEntityID, d.gx, d.gy, d.gz,
    tostring(nOpen), tostring(d.bLocked), tR[1], tR[2])
end
return string.format("FACDOORS indexed=%d scanFrom=%s | %s", #tDoors, tostring(s.nFacScanFrom),
  table.concat(out, " | "))
