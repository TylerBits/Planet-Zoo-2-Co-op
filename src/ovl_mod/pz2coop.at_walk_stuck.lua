-- Autotest plan module (loaded lazily by pz2coop.autotest.lua). Plan "walk_stuck_career" (AVA-15: the player gets stuck
-- on objects): a simulated walker starts at many path edges of a finished zoo and walks on fixed pseudo-random headings,
-- with the same ground and collision steps as vanilla WalkingCamera.AdvanceWalkingWASD. Wherever it is stopped it must
-- be able to leave again in at least one of 16 directions.
--   ws_never_stuck   wherever the walker is trapped, the mod knows a spot on its own track to put it back to, and it can
--                    walk on from there (Presence.IsTrapped / StepBackSpot)
--   ws_push_out      a real trapped player who keeps pushing is put back by the camera wrap itself
local global = _G
local api = global.api
local string = global.string
local math = global.math
local table = global.table
local ipairs = global.ipairs
local require = global.require
local tostring = global.tostring

local Plan = module(...)

local c_nStep = 0.05 -- m, a walking step at 40 fps
local c_nSteps = 160 -- per walk
local c_nBudget = 60.0 -- s
local c_nLow, c_nEye, c_nHigh = 0.9, 1.55, 2.4

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.ws = nil

  local Setup = function()
    local V = require("Vector3")
    local WalkingCamera = require("Components.Cameras.WalkingCamera")
    local CameraUtils = require("Components.Cameras.CameraUtils")
    local tWorld = api.world.GetWorldAPIs()
    local sp, vol = tWorld.spatial, tWorld.volumes
    local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
    local ws = {tStart = {}, nSeed = 12345, nWalks = 0, nStops = 0, nStuck = 0, nFreed = 0, nSteps = 0, tStuck = {}, nMinOut = 16}
    local tSeen = {}
    for _, nEnt in ipairs(sp:CylinderQuery(V:new(vCam:GetX(), -500, vCam:GetZ()), V:new(vCam:GetX(), 1500, vCam:GetZ()),
      1500, sp.Flag_Path, 0, 4000)) do
      local nVol = vol:GetVolumeIDFromEntityID(nEnt)
      if nVol ~= nil and not tSeen[nVol] then
        tSeen[nVol] = true
        local tOut = vol:GetVolumeOutline(nVol) or {}
        if #tOut > 2 then
          -- Middle of the piece: on the deck for the usual convex shapes; other spots are dropped by the ground check.
          local x, y, z = 0, 0, 0
          for _, p in ipairs(tOut) do x, y, z = x + p.vPos:GetX(), y + p.vPos:GetY(), z + p.vPos:GetZ() end
          ws.tStart[#ws.tStart + 1] = {x / #tOut, y / #tOut, z / #tOut}
        end
      end
    end
    local nTerrain = tWorld.CameraModeManager:GetVoxelTerrainID()
    local nPhys, nFlags = api.entity.FindEntityByName("MainPhysicsWorld"), WalkingCamera.GetCollisionFlags(true)
    local nR = CameraUtils.tweakableRadius:GetValue()
    local Ray = function(_v)
      return CameraUtils.FocusRaycast(tWorld, nTerrain, _v, -V.YAxis, true, true, true)
    end
    ws.Ground = Ray
    -- One step of AdvanceWalkingWASD (walkingcamera.lua:240-281) from eye position _v; returns the new eye position.
    ws.Step = function(_v, _dx, _dz)
      ws.nSteps = ws.nSteps + 1
      local vT = Ray(_v)
      if vT == nil then return _v, "no ground" end
      vT = vT + V:new(_dx * c_nStep, 0, _dz * c_nStep)
      local vRay = Ray(vT:PlusY(c_nEye))
      if vRay == nil or math.abs(vRay:GetY() - vT:GetY()) >= c_nHigh then return _v, "ground step" end
      local vEnd = vRay:PlusY(c_nLow)
      local nTest = tWorld.voxelterrain:SphereTest(nTerrain, vEnd, nR)
      if nTest == nil or nTest < 1 then return _v, string.format("terrain ball y=%.2f", vRay:GetY()) end
      local nUp = tWorld.voxelterrain:SphereSweep(nTerrain, vEnd, V.YAxis, c_nEye - c_nLow, nR)
      return WalkingCamera.SweepAndSlide(nPhys, _v, vRay:PlusY(c_nLow + (nUp or (c_nEye - c_nLow))), nFlags, nR, 4)
    end
    ws.Next = function()
      ws.nSeed = (ws.nSeed * 1103515245 + 12345) % 2147483648
      return ws.nSeed / 2147483648
    end
    ws.V = V
    s.ws = ws
    Log(string.format("walk_stuck: %d start points", #ws.tStart))
  end

  local Dist = function(a, b)
    return math.sqrt((a:GetX() - b:GetX()) ^ 2 + (a:GetZ() - b:GetZ()) ^ 2)
  end

  -- What stops the first step each way (Presence logs its own "walk: no way on" line, one per direction).
  local Why = function(ws, v)
    local P = require("PZ2Coop.Presence")
    local tKeep = P.tStuck
    for k = 0, 15, 2 do
      P.tStuck = {nSince = -1000, nLoggedAt = -1000}
      local vN, sWhy = v, nil
      for _ = 1, 8 do
        local vP = vN
        vN, sWhy = ws.Step(vN, math.sin(k * 0.3927), math.cos(k * 0.3927))
        if sWhy ~= nil or Dist(vP, vN) < 0.005 then break end
      end
      Log(string.format("walk_stuck: dir %d of 16 moved %.2f dy %.2f stop=%s", k, Dist(v, vN), vN:GetY() - v:GetY(),
        sWhy or "sweep"))
    end
    P.tStuck = tKeep
  end

  -- One whole walk.
  local Walk = function(ws)
    ws.nWalks = ws.nWalks + 1
    local p = ws.tStart[(ws.nWalks * 7) % #ws.tStart + 1]
    local vG = ws.Ground(ws.V:new(p[1], p[2] + 1.0, p[3]))
    if vG == nil or math.abs(vG:GetY() - p[2]) > 0.6 then return end
    local v, nHead, nSlow = vG:PlusY(c_nEye), ws.Next() * 6.2832, 0
    -- A piece whose middle is walled in proves nothing: nobody can walk there.
    if require("PZ2Coop.Presence").IsTrapped(v) then
      ws.nWalledIn = (ws.nWalledIn or 0) + 1
      return
    end
    local vStart = v
    for _ = 1, c_nSteps do
      local vN = ws.Step(v, math.sin(nHead), math.cos(nHead))
      nSlow = Dist(v, vN) < c_nStep * 0.1 and nSlow + 1 or 0
      v = vN
      if nSlow >= 6 then
        ws.nStops, nSlow = ws.nStops + 1, 0
        local nOut, nBest = 0, 0
        for k = 0, 15 do
          local vE = v
          for _ = 1, 12 do vE = ws.Step(vE, math.sin(k * 0.3927), math.cos(k * 0.3927)) end
          nBest = math.max(nBest, Dist(v, vE))
          if Dist(v, vE) >= 0.4 then nOut = nOut + 1 end
        end
        if nOut == 0 and Dist(v, vStart) < 1.0 then
          ws.nWalledIn = (ws.nWalledIn or 0) + 1 -- never got 1 m from the start: a closed cell, nobody can walk into it
          return
        end
        ws.nMinOut = math.min(ws.nMinOut, nOut)
        if nOut == 0 then
          ws.nStuck = ws.nStuck + 1
          if ws.nStuck <= 2 then
            Why(ws, v)
          end
          local P = require("PZ2Coop.Presence")
          local bTrap, nReach = P.IsTrapped(v)
          local vBack = P.StepBackSpot(v)
          if vBack ~= nil and Dist(vBack, v) >= 1.0 and not P.IsTrapped(vBack) then
            ws.nFreed = ws.nFreed + 1
          end
          Log(string.format("walk_stuck: trapped=%s reach=%.2f back=%s", tostring(bTrap), nReach,
            vBack ~= nil and string.format("(%.2f,%.2f,%.2f)", vBack:GetX(), vBack:GetY() - c_nEye, vBack:GetZ()) or "nil"))
          if vBack ~= nil and ws.vTrap == nil then
            ws.vTrap, ws.vTrapBack = v, vBack
          end
          if #ws.tStuck < 12 then
            ws.tStuck[#ws.tStuck + 1] = string.format("(%.2f,%.2f,%.2f) best=%.2f", v:GetX(), v:GetY() - c_nEye, v:GetZ(), nBest)
          end
          return
        end
        nHead = ws.Next() * 6.2832
      end
    end
  end

  -- The same trap over real time: 0.05 m pushes every frame until the wrap answers with a spot 1 m away.
  local StepPush = function(ws)
    local P = require("PZ2Coop.Presence")
    if ws.nPushAt == nil then
      ws.nPushAt = s.nStageTime
      P.tTrail.tAt, P.tTrail.vAnchor = {ws.vTrapBack}, nil
      ws.vPush = ws.vTrap
    end
    ws.vPush = ws.Step(ws.vPush, 0, 1)
    local nOff, nWait = Dist(ws.vPush, ws.vTrap), s.nStageTime - ws.nPushAt
    if nOff >= 1.0 or nWait >= 6.0 then
      Record("ws_push_out", nOff >= 1.0 and nWait >= 1.0, string.format("moved %.2f m after %.1f s of pushing", nOff, nWait))
      SetStage("cleanup")
    end
  end

  local StepRun = function()
    if s.ws == nil then
      if s.nStageTime >= 1.0 then Setup() end
      return
    end
    local ws = s.ws
    if ws.bPush then
      StepPush(ws)
      return
    end
    Walk(ws)
    if s.nStageTime >= c_nBudget or ws.nWalks >= 1500 or #ws.tStart == 0 then
      for _, t in ipairs(ws.tStuck) do Log("walk_stuck: no way out at " .. t) end
      Record("ws_never_stuck", ws.nStops >= 50 and ws.nFreed == ws.nStuck, string.format(
        "walks=%d (walled-in starts=%d) stops=%d trapped=%d put back=%d fewest ways out=%d steps=%d first: %s", ws.nWalks, ws.nWalledIn or 0, ws.nStops, ws.nStuck, ws.nFreed, ws.nMinOut,
        ws.nSteps, ws.tStuck[1] or "none"))
      if ws.vTrap == nil or ws.vTrapBack == nil then
        Log("walk_stuck: ws_push_out not checked, no trap found")
        SetStage("cleanup")
        return
      end
      ws.bPush = true
    end
  end

  return {ws_run = StepRun}
end
