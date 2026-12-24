-- Autotest plan module (loaded lazily by pz2coop.autotest.lua). Plan "path_rails_career": on-foot fences of a finished
-- zoo's paths (AVA-16 default fences, AVA-17 stairs, AVA-18 jumping). The real walking sweep is run from the deck out
-- through the middle and both quarter points of each fenced edge.
--   pr_own_style   fences set on the path edge itself stop the body
--   pr_default     fences the edge type brings along (no override) stop it
--   pr_stairs      fences along slopes and stairs stop it
--   pr_jump_full   a default jump does not get over a full fence
--   pr_jump_low    and does get over a low border
local global = _G
local api = global.api
local string = global.string
local math = global.math
local ipairs = global.ipairs
local pairs = global.pairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require

local Plan = module(...)

local c_nMaxPerKind = 60
local c_nPerFrame = 2
local c_nFrom, c_nTo = 0.75, 0.75 -- m inside and outside the fence line
local c_nJump = 0.75 -- m, default jump peak (avatar_ui jump_rises_and_lands)
local c_nLowJump = 0.5

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.pr = nil

  local Presence = function()
    return require("PZ2Coop.Presence")
  end

  local Collect = function()
    local V = require("Vector3")
    local tWorld, P = api.world.GetWorldAPIs(), Presence()
    local sp, vol = tWorld.spatial, tWorld.volumes
    local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
    local pr = {tTodo = {}, tKind = {}, nAt = 0}
    for _, sKind in ipairs({"own_style", "default", "stairs"}) do
      pr.tKind[sKind] = {n = 0, nStop = 0, nThrough = 0, nOther = 0, sBad = ""}
    end
    pr.tKind.jump_full = {n = 0, nStop = 0, nThrough = 0, nOther = 0, sBad = ""}
    pr.tKind.jump_low = {n = 0, nStop = 0, nThrough = 0, nOther = 0, sBad = ""}
    local tSeen, tCount = {}, {}
    for _, nEnt in ipairs(sp:CylinderQuery(V:new(vCam:GetX(), -500, vCam:GetZ()), V:new(vCam:GetX(), 1500, vCam:GetZ()),
      1500, sp.Flag_Path, 0, 4000)) do
      local nVol = vol:GetVolumeIDFromEntityID(nEnt)
      if nVol ~= nil and not tSeen[nVol] then
        tSeen[nVol] = true
        local tOut = vol:GetVolumeOutline(nVol) or {}
        for i, a in ipairs(tOut) do
          local b = tOut[i % #tOut + 1]
          -- Straight edges only: rounded corners are avatar_ui curved_railing_blocks.
          if (a.nRadius or 0) <= 0.01 and (b.nRadius or 0) <= 0.01 then
            local sOwn = a.tEdgeStyle ~= nil and a.tEdgeStyle.sRailingOverrideType or nil
            local sRail = P.RailEdgePoints({a, b})[1][4]
            local ax, ay, az = a.vPos:GetX(), a.vPos:GetY(), a.vPos:GetZ()
            local dx, dy, dz = b.vPos:GetX() - ax, b.vPos:GetY() - ay, b.vPos:GetZ() - az
            local nLen = math.sqrt(dx * dx + dz * dz)
            if type(sRail) == "string" and sRail ~= "" and sRail ~= "DUMMY" and nLen >= 2.0 then
              local sKind = math.abs(dy) / nLen > 0.15 and "stairs" or sOwn ~= nil and "own_style" or "default"
              if (tCount[sKind] or 0) < c_nMaxPerKind then
                local nx, nz = -dz / nLen, dx / nLen
                local tEdge = {sKind = sKind, sRail = sRail, tAt = {}}
                for _, u in ipairs({0.25, 0.5, 0.75}) do
                  local x, y, z = ax + dx * u, ay + dy * u, az + dz * u
                  -- Deck on exactly one side: a join between two path pieces is open on purpose.
                  local bIn = P.IsPathDeckAt(x - nx * 0.35, y, z - nz * 0.35)
                  local bOut = P.IsPathDeckAt(x + nx * 0.35, y, z + nz * 0.35)
                  if bIn ~= bOut then
                    local k = bIn and 1 or -1
                    tEdge.tAt[#tEdge.tAt + 1] = {x = x, y = y, z = z, nx = nx * k, nz = nz * k}
                  end
                end
                if #tEdge.tAt > 0 then
                  tCount[sKind] = (tCount[sKind] or 0) + 1
                  pr.tTodo[#pr.tTodo + 1] = tEdge
                end
              end
            end
          end
        end
      end
    end
    s.pr = pr
    Log(string.format("path_rails: %d fenced edges", #pr.tTodo))
  end

  -- How far past the fence line (m, < 0 = stopped before it) the body gets, walking in 5 cm steps.
  local Walk = function(_t, _nJump)
    local V = require("Vector3")
    local WalkingCamera = require("Components.Cameras.WalkingCamera")
    local nPhys, nFlags = api.entity.FindEntityByName("MainPhysicsWorld"), WalkingCamera.GetCollisionFlags(true)
    local nEye = _t.y + WalkingCamera.GetDefaultWalkingHeight()
    local x, z = _t.x - _t.nx * c_nFrom, _t.z - _t.nz * c_nFrom
    Presence().SetTestJump(_nJump)
    for _ = 1, math.floor((c_nFrom + c_nTo) / 0.05) do
      local v = WalkingCamera.SweepAndSlide(nPhys, V:new(x, nEye, z), V:new(x + _t.nx * 0.05, nEye, z + _t.nz * 0.05), nFlags,
        0.15, 4)
      x, z = v:GetX(), v:GetZ()
    end
    Presence().SetTestJump(nil)
    return (x - _t.x) * _t.nx + (z - _t.z) * _t.nz
  end

  local Note = function(_sKind, _t, _nPast, _sRail)
    local k = s.pr.tKind[_sKind]
    k.n = k.n + 1
    if _nPast > -0.25 then
      k.nThrough = k.nThrough + 1
      if k.sBad == "" then
        k.sBad = string.format("(%.1f,%.1f,%.1f) %s past=%.2f", _t.x, _t.y, _t.z, _sRail, _nPast)
      end
    elseif _nPast > -0.45 then
      k.nStop = k.nStop + 1
    else
      k.nOther = k.nOther + 1 -- something else stood in the way first: proves nothing
    end
  end

  local StepRun = function()
    local pr = s.pr
    if pr == nil then
      if s.nStageTime >= 1.0 then
        Collect()
      end
      return
    end
    local P = Presence()
    for _ = 1, c_nPerFrame do
      pr.nAt = pr.nAt + 1
      local e = pr.tTodo[pr.nAt]
      if e == nil then
        for sKind, k in pairs(pr.tKind) do
          local sD = string.format("tries=%d stopped at the fence=%d got through=%d other obstacle=%d first through: %s", k.n,
            k.nStop, k.nThrough, k.nOther, k.sBad == "" and "none" or k.sBad)
          if k.n == 0 then
            Log("path_rails: " .. sKind .. " not checked, none in this zoo")
          elseif sKind == "jump_low" then
            Record("pr_" .. sKind, k.nThrough > 0 and k.nStop == 0, sD)
          else
            Record("pr_" .. sKind, k.nThrough == 0 and k.nStop > 0, sD)
          end
        end
        SetStage("cleanup")
        return
      end
      for i, t in ipairs(e.tAt) do
        local nH = P.RailingHeight({[9] = e.sRail}, t.x, t.y, t.z, t.nx * 0.35, t.nz * 0.35)
        Note(e.sKind, t, Walk(t, nil), e.sRail)
        if i == 2 and e.sKind ~= "stairs" then
          Note(nH > 0.5 and "jump_full" or "jump_low", t, Walk(t, nH > 0.5 and c_nJump or c_nLowJump), e.sRail)
        end
      end
    end
  end

  return {pr_run = StepRun}
end
