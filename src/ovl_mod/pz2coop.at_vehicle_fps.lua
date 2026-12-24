-- Autotest plan module (loaded lazily by pz2coop.autotest.lua). Plan "vehicle_fps" (VEH-11: racing players do not match
-- speed): the same car drives flat out for 7 s at the PC's own frame rate, at about 30 and at about 15 frames a second.
--   vf_same_speed_30fps   distance and top speed at 30 fps are within 5 % of the first run
-- The 15 fps run is only logged. The frame rate is lowered by busy work, so nothing else in the game changes.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local require = global.require

local Plan = module(...)

local c_tRuns = {{sName = "own", nDt = nil}, {sName = "30fps", nDt = 1 / 30}, {sName = "15fps", nDt = 1 / 15}}
local c_nDrive = 7.0

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  local RaycastGroundY = require("PZ2Coop.AT_Helpers").RaycastGroundY
  s.vf = nil

  -- A straight, level, empty lane of 170 m starting near the camera.
  local FindLane = function()
    local V = require("Vector3")
    local ph = api.physics
    local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
    local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
    local nSolid = 0
    for _, k in ipairs({"Flag_Building", "Flag_Scenery", "Flag_NonStaticScenery", "Flag_Prop", "Flag_HabitatBoundary",
      "Flag_Tree_trunk", "Flag_Facility", "Flag_Ride"}) do nSolid = nSolid | (ph[k] or 0) end
    for nRing = 0, 4 do
      for i = 0, 7 do
        local x, z = vCam:GetX() + nRing * 30 * math.cos(i * 0.785), vCam:GetZ() + nRing * 30 * math.sin(i * 0.785)
        local y = RaycastGroundY(x, z, nil)
        for j = 0, 15 do
          local dx, dz = math.sin(j * 0.3927), math.cos(j * 0.3927)
          local bOk = y ~= nil
          for d = 10, 170, 10 do
            local yd = bOk and RaycastGroundY(x + dx * d, z + dz * d, nil) or nil
            bOk = yd ~= nil and math.abs(yd - y) < 0.3
            if not bOk then break end
          end
          if bOk then
            local bS, tH = pcall(ph.SphereSweep, nPhys, V:new(x, y + 1.6, z), V:new(x + dx * 170, y + 1.6, z + dz * 170), 1.2,
              nSolid, 4)
            if bS and (tH == nil or tH[1] == nil) then
              return {x = x, y = y, z = z, dx = dx, dz = dz, yaw = math.atan(dx, dz)}
            end
          end
        end
      end
    end
    return nil
  end

  -- Busy work that keeps the frame time at _nDt: the amount follows the measured frame time.
  local Burn = function(vf, _nDt, _nFrame)
    vf.nWork = math.max(0, math.min(5e7, (vf.nWork or 1e5) * (1 + 0.5 * math.max(-1, math.min(1, (_nDt - _nFrame) / _nDt))) + 1000))
    local n = 0
    for i = 1, vf.nWork do n = n + i % 7 end
    vf.nSink = n
  end

  local StepRun = function()
    local tWorld = api.world.GetWorldAPIs()
    local V, Q, T = require("Vector3"), require("Quaternion"), require("TransformQ")
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    local Bridge = require("PZ2Coop.Bridge")
    if s.nStageTime < 1.0 then
      return
    end
    local nFrame = api.time.GetDeltaTimeUnscaled()
    if s.vf == nil then
      s.vf = {iRun = 0, sPhase = "next", tRes = {}, tLane = FindLane()}
      if s.vf.tLane == nil then
        Record("vf_same_speed_30fps", false, "no level empty lane of 170 m")
        SetStage("cleanup")
        return
      end
    end
    local vf, L = s.vf, s.vf.tLane
    vf.nT = (vf.nT or 0) + nFrame
    local tRun = c_tRuns[vf.iRun]
    if tRun ~= nil and tRun.nDt ~= nil and (vf.sPhase == "enter" or vf.sPhase == "drive") then
      Burn(vf, tRun.nDt, nFrame)
    end
    if vf.sPhase == "next" then
      vf.iRun = vf.iRun + 1
      if c_tRuns[vf.iRun] == nil then
        local a, b = vf.tRes[1], vf.tRes[2]
        Record("vf_same_speed_30fps", a.d > 30 and b.fps < 40 and math.abs(b.d / a.d - 1) < 0.05 and
          math.abs(b.top / a.top - 1) < 0.05, string.format("%.0f fps: %.1f m top %.2f m/s | %.0f fps: %.1f m top %.2f m/s",
          a.fps, a.d, a.top, b.fps, b.d, b.top))
        SetStage("cleanup")
        return
      end
      vf.nVeh = api.entity.InstantiatePrefab("VEH_Staff_Buggy", "AutotestFpsBuggy", nil,
        T.FromOrPos(Q.FromYawPitchRoll(V:new(L.yaw, 0, 0)), V:new(L.x, L.y + 0.25, L.z)), api.entity.NullEntityID, true, {})
      vf.sPhase, vf.nT = "spawn", 0
    elseif vf.sPhase == "spawn" and vf.nT >= 1.0 and tWorld.transform:HasTransform(vf.nVeh) then
      BaseUIMode.SetNewMode("DriveVehicle", {nVehicle = vf.nVeh, bThirdPersonCamera = true})
      vf.sPhase, vf.nT, vf.nWork = "enter", 0, nil
    elseif vf.sPhase == "enter" and vf.nT >= 2.5 then
      Bridge.SendCommand("autotest_drive", {on = "1"})
      Bridge.SendCommand("autotest_drive", {on = "0"})
      Bridge.SendCommand("autotest_drive", {on = "1"})
      vf.sPhase, vf.nT, vf.nFrames, vf.nTop, vf.v0 = "wait", 0, 0, 0, nil
    elseif vf.sPhase == "wait" or vf.sPhase == "drive" then
      local v = tWorld.transform:CalculateWorldTransform(vf.nVeh):GetPos()
      local nSpd = math.abs(tWorld.vehicles:GetVehicleSpeed(vf.nVeh) or 0)
      if vf.sPhase == "wait" then
        if nSpd > 1.0 then -- the clock starts when the car does: the key press can take a few frames
          vf.sPhase, vf.nT, vf.v0 = "drive", 0, v
        elseif vf.nT > 6.0 then
          Record("vf_same_speed_30fps", false, "car did not move in run " .. tRun.sName)
          Bridge.SendCommand("autotest_drive", {on = "0"})
          SetStage("cleanup")
        end
        return
      end
      vf.nFrames, vf.nTop = vf.nFrames + 1, math.max(vf.nTop, nSpd)
      if vf.nT >= c_nDrive then
        Bridge.SendCommand("autotest_drive", {on = "0"})
        local r = {d = (v - vf.v0):Length(), top = vf.nTop, fps = vf.nFrames / vf.nT, last = nSpd}
        vf.tRes[vf.iRun] = r
        Log(string.format("vehicle_fps: run=%s fps=%.1f distance=%.2f top=%.2f end=%.2f", tRun.sName, r.fps, r.d, r.top, r.last))
        BaseUIMode.SetNewMode("Select")
        vf.sPhase, vf.nT = "leave", 0
      end
    elseif vf.sPhase == "leave" and vf.nT >= 1.0 then
      -- Only after drive mode has closed: destroying the car in the same tick crashed the game (vehicle_coop).
      pcall(api.entity.DestroyEntity, vf.nVeh)
      vf.sPhase, vf.nT = "next", 0
    end
  end

  return {vf_run = StepRun}
end
