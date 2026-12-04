-- Eval probe: replays vanilla WalkingCamera.AdvanceWalkingWASD ground + collision steps (walkingcamera.lua:240-281)
-- from the current camera straight through the nearest aquarium guest gate (GlassTunnelGate), without moving the
-- real camera. Each step calls the live (PZ2Coop-wrapped) WalkingCamera.SweepAndSlide, so it reproduces the
-- explore-mode doorway collision / float-up with no player input.
--   python tools/test_live_game.py --eval-file tools/eval_probes/walk_gate_sim.lua --warm --keep-open
-- Result: gate pose, then one entry per step where height changed > 2 cm or the move was blocked, then the end.
local api = _G.api
local Vector3 = require("Vector3")
local WalkingCamera = require("Components.Cameras.WalkingCamera")
local CameraUtils = require("Components.Cameras.CameraUtils")
local tWorld = api.world.GetWorldAPIs()
local sp, hb, trApi = tWorld.spatial, tWorld.habitatboundary, tWorld.transform
local out = {}
local c_nStep = 2.0 / 60.0 -- normal walking speed at 60 fps
local c_nSteps = 150 -- 5 m
local nHeightLow, nHeight, nHeightHigh = 0.9, 1.55, 2.4
local F = function(_v)
  return _v and string.format("(%.2f,%.2f,%.2f)", _v:GetX(), _v:GetY(), _v:GetZ()) or "nil"
end

local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
-- Optional search origin (e.g. a saved park loaded in the overhead camera): _G.PZ2COOP_SIM_AT = {x, y, z}.
local tAt = rawget(_G, "PZ2COOP_SIM_AT")
if type(tAt) == "table" then
  vCam = Vector3:new(tAt[1], tAt[2], tAt[3])
end
-- Nearest GlassTunnelGate / GuestGate prop from the habitat boundary around the camera.
local nGate, vGate, vF, nBest = nil, nil, nil, math.huge
local tHits = sp:SphereQuery(Vector3:new(vCam:GetX(), vCam:GetY() - 1.0, vCam:GetZ()), 8.0, sp.Flag_HabitatBoundary, 0, 64)
for _, nEnt in ipairs(tHits or {}) do
  local bB, bHit, oPanel, _, oProp = pcall(hb.GetBoundaryObjectFromEntity, hb, nEnt)
  if bB and bHit then
    if oProp == nil and oPanel ~= nil then
      local dP = oPanel:GetAllData()
      oProp = type(dP) == "table" and dP.oAttachedProp or nil
    end
    local dProp = oProp ~= nil and oProp:GetAllData() or nil
    local sName = type(dProp) == "table" and string.lower(tostring(dProp.sPropName)) or ""
    if dProp ~= nil and dProp.nEntityID ~= nil and
      (string.find(sName, "glasstunnelgate", 1, true) or string.find(sName, "guestgate", 1, true)) then
      local tr = trApi:CalculateWorldTransform(dProp.nEntityID)
      local vP = tr:GetPos()
      local d = (vP - vCam):Length()
      if d < nBest then
        nBest, nGate, vGate, vF = d, dProp.nEntityID, vP, tr:GetF()
      end
    end
  end
end
if nGate == nil then
  return "no guest gate within 8 m of cam=" .. F(vCam)
end
-- Walk along the gate normal, toward the gate, then on through it.
local dx, dz = vF:GetX(), vF:GetZ()
local nLen = math.sqrt(dx * dx + dz * dz)
dx, dz = dx / nLen, dz / nLen
if (vGate:GetX() - vCam:GetX()) * dx + (vGate:GetZ() - vCam:GetZ()) * dz < 0 then
  dx, dz = -dx, -dz
end
table.insert(out, string.format("gate=%s pos=%s dir=(%.2f,%.2f) cam=%s", tostring(nGate), F(vGate), dx, dz, F(vCam)))

local voxelTerrainID = tWorld.CameraModeManager:GetVoxelTerrainID()
local vParkPos, vParkHalf = tWorld.park:GetParkBoundary()
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
local nFlags = WalkingCamera.GetCollisionFlags(true)
local nRadius = CameraUtils.tweakableRadius:GetValue()
local Ray = function(_v)
  return CameraUtils.FocusRaycast(tWorld, voxelTerrainID, _v, -Vector3.YAxis, true, true, true)
end

local Presence = require("PZ2Coop.Presence")
-- Swim detection along the glass, 0.2 m outside the wall line on the camera side, every 0.5 m over +-6 m.
local nWallHits, nWallN = 0, 0
for k = -12, 12 do
  local wx = vGate:GetX() - dx * 0.2 + (-dz) * k * 0.5
  local wz = vGate:GetZ() - dz * 0.2 + dx * k * 0.5
  local bDeep = Presence.IsInDeepWater(wx, vGate:GetY(), wz)
  nWallN = nWallN + 1
  if bDeep then
    nWallHits = nWallHits + 1
    table.insert(out, string.format("deep@(%.2f,%.2f)", wx, wz))
  end
end
table.insert(out, string.format("wallSideDeep=%d/%d", nWallHits, nWallN))

-- Start on the ground 2 m before the gate (eye height), so the run never depends on where the camera is.
local vGround = Ray(Vector3:new(vGate:GetX() - dx * 2.0, vGate:GetY() + 1.5, vGate:GetZ() - dz * 2.0))
if vGround == nil then
  return table.concat(out, " | ") .. " | no ground 2 m before gate"
end
local vPos = vGround:PlusY(nHeight)
table.insert(out, "start=" .. F(vPos))
local nMaxY, nMinY = vPos:GetY(), vPos:GetY()
local bWasDeep = false
for i = 1, c_nSteps do
  local vDelta = Vector3:new(dx * c_nStep, 0, dz * c_nStep)
  local vTest = Ray(vPos)
  local sNote = ""
  if not vTest then
    vTest = Ray(vPos:WithY(vParkPos:Y() + vParkHalf:Y() + 1))
    sNote = " SKYRAY"
  end
  if vTest == nil then
    table.insert(out, string.format("#%d no ground pos=%s", i, F(vPos)))
    break
  end
  vTest = vTest + vDelta
  local vRay = Ray(vTest:PlusY(nHeight))
  if vRay == nil or math.abs(vRay:Y() - vTest:Y()) >= nHeightHigh then
    table.insert(out, string.format("#%d vanilla step rejected (ray=%s) pos=%s%s", i, F(vRay), F(vPos), sNote))
    break
  end
  vTest = vRay
  local vEnd = vTest:PlusY(nHeightLow)
  local nTest = tWorld.voxelterrain:SphereTest(voxelTerrainID, vEnd, nRadius)
  if nTest == nil or nTest < 1 then
    table.insert(out, string.format("#%d voxel SphereTest stop pos=%s", i, F(vPos)))
    break
  end
  local nSweep = tWorld.voxelterrain:SphereSweep(voxelTerrainID, vEnd, Vector3.YAxis, nHeight - nHeightLow, nRadius)
  vEnd = vTest:PlusY(nHeightLow + (nSweep or (nHeight - nHeightLow)))
  local vNew = WalkingCamera.SweepAndSlide(nPhys, vPos, vEnd, nFlags, nRadius, 4)
  local nDy = vNew:GetY() - vPos:GetY()
  local nMoved = math.sqrt((vNew:GetX() - vPos:GetX()) ^ 2 + (vNew:GetZ() - vPos:GetZ()) ^ 2)
  if math.abs(nDy) > 0.02 or nMoved < c_nStep * 0.5 or sNote ~= "" then
    table.insert(out, string.format("#%d pos=%s goal=%s new=%s dy=%.2f moved=%.3f%s", i, F(vPos), F(vEnd), F(vNew),
      nDy, nMoved, sNote))
  end
  local bDeep = Presence.IsInDeepWater(vNew:GetX(), vNew:GetY() - nHeight, vNew:GetZ()) == true
  if bDeep ~= bWasDeep then
    table.insert(out, string.format("#%d deepWater=%s at %s", i, tostring(bDeep), F(vNew)))
    bWasDeep = bDeep
  end
  vPos = vNew
  nMaxY, nMinY = math.max(nMaxY, vPos:GetY()), math.min(nMinY, vPos:GetY())
  if #out > 40 then
    table.insert(out, "(truncated)")
    break
  end
end
local nPast = (vPos:GetX() - vGate:GetX()) * dx + (vPos:GetZ() - vGate:GetZ()) * dz
table.insert(out, string.format("end=%s pastGate=%.2f m yRange=[%.2f,%.2f]", F(vPos), nPast, nMinY, nMaxY))
return table.concat(out, " | ")
