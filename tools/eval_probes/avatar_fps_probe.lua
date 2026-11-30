-- Eval probe: frame-time cost of many animated player avatars (Phase 0 of the 10-player lobby plan).
-- Spawns 9 and 23 copies of the own avatar (each between empty runs) in view of the camera, walking small circles with the same per-frame
-- Lua work as a friend's body, and logs "AVFPS" lines to diag.log. Cleans up after itself.
--   python tools/test_live_game.py --eval-file tools/eval_probes/avatar_fps_probe.lua --warm --keep-open
-- Limits: every copy has the same look (cheaper than different looks), and a frame cap hides cost above it.
local api = _G.api
local Vector3 = require("Vector3")
local Quaternion = require("Quaternion")
local TransformQ = require("TransformQ")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local Avatar = require("PZ2Coop.Avatar")
local GameDatabase = require("Database.GameDatabase")
local StartScreenAvatar = require("StartScreen.Shared.StartScreenAvatar")
local w = api.world.GetWorldAPIs()
local tPlayer = GameDatabase.GetPlayer(GameDatabase.GetPlayerKey(api.player.GetGameOwner()))
local tSaved = tPlayer and tPlayer:GetMainAvatarData()
local tLook = tSaved and StartScreenAvatar.AvatarVersionCheck(tSaved.tData)
if tLook == nil then
  return "AVFPS no saved avatar"
end
local Log = function(sText) Bridge.Log("AVFPS " .. sText) end
local tBodies = {}

local Frame = function()
  coroutine.yield()
  return api.time.GetDeltaTimeUnscaled()
end

local nClock = 0
local Step = function(nDt)
  nClock = nClock + nDt
  local vCam, vYpr = w.CameraModeManager:GetPosYPRZoom()
  local nYaw, nPitch = vYpr:GetX(), vYpr:GetY()
  local fx, fy, fz = math.sin(nYaw) * math.cos(nPitch), -math.sin(nPitch), math.cos(nYaw) * math.cos(nPitch)
  local rx, rz = math.cos(nYaw), -math.sin(nYaw)
  for i, b in ipairs(tBodies) do
    -- rows of 6, 7 m and further ahead of the camera, on screen at every pitch
    local nCol, nRow = (i - 1) % 6, (i - 1) // 6
    local nAhead, nSide = 7 + nRow * 2.5, (nCol - 2.5) * 1.4
    local a = nClock * 1.5 + i
    local x = vCam:GetX() + fx * nAhead + rx * nSide + math.sin(a) * 0.4
    local y = vCam:GetY() + fy * nAhead - 1.0
    local z = vCam:GetZ() + fz * nAhead + rz * nSide + math.cos(a) * 0.4
    if b.nAvatar ~= nil then
      local nBodyYaw = a + math.pi / 2
      w.transform:SetTransform(b.nParent, TransformQ.FromOrPos(
        Quaternion.FromYawPitchRoll(Vector3:new(nBodyYaw, 0, 0)), Vector3:new(x, y, z)))
      Avatar.StepBodyLean(b.tAnim, 1.5, 1.4, nDt, false)
      Avatar.UpdateAnimation(b.tAnim, b.nAvatar, 1.4, nDt, false, "clear", true, false, 0)
      Avatar.UpdateHeadLook(b.tAnim, b.nAvatar, nYaw, 0, nBodyYaw, 0, nDt, false, false)
    end
  end
end

local SpawnOne = function(i)
  local token = api.entity.CreateRequestCompletionToken()
  local nParent = api.entity.InstantiatePrefab({Components = {Transform = {}}}, "PZ2CoopFpsBody" .. i, token,
    TransformQ.Identity:WithPos(Vector3:new(0, -1000, 0)), nil, nil, nil)
  local nWait = 0
  while not (api.entity.HaveRequestsCompleted(token) and w.transform:HasTransform(nParent) == true) and nWait < 5 do
    nWait = nWait + Frame()
  end
  local b = {nParent = nParent}
  table.insert(tBodies, b) -- before the build, so a failed build is destroyed too
  local co = coroutine.create(function()
    local nAvatar, bAnimated, tMeta = Avatar.CreateAnimated(tLook, nParent, "fpsprobe", nil)
    b.tAnim = Avatar.CreateAnimState(tLook.group, bAnimated, tMeta, nil)
    b.bAnimated = bAnimated == true
    b.nAvatar = nAvatar
  end)
  local nAge = 0
  while coroutine.status(co) ~= "dead" and nAge < 20 do
    local bOk, sErr = coroutine.resume(co)
    if not bOk then
      Log("build error " .. tostring(sErr))
      return
    end
    local nDt = Frame()
    nAge = nAge + nDt
    Step(nDt)
  end
end

local Measure = function(sLabel)
  local t, nSum = {}, 0
  while nSum < 8 do
    local nDt = Frame()
    Step(nDt)
    t[#t + 1] = nDt
    nSum = nSum + nDt
  end
  table.sort(t)
  local At = function(p) return t[math.max(1, math.ceil(#t * p))] * 1000 end
  Log(string.format("%s frames=%d avgFps=%.1f medianMs=%.2f p95Ms=%.2f p99Ms=%.2f minMs=%.2f", sLabel, #t, #t / nSum,
    At(0.5), At(0.95), At(0.99), t[1] * 1000))
end

local Settle = function(nFor)
  while nFor > 0 do
    local nDt = Frame()
    nFor = nFor - nDt
    Step(nDt)
  end
end

local Clear = function()
  local tOld = tBodies
  tBodies = {}
  for _, b in ipairs(tOld) do
    pcall(Avatar.DetachProp, b.tAnim)
    pcall(api.entity.DestroyEntity, b.nParent)
  end
  Settle(2)
  local nAlive = 0
  for _, b in ipairs(tOld) do
    local bOk, bHas = pcall(w.transform.HasTransform, w.transform, b.nParent)
    local bOk2, bHas2 = pcall(w.transform.HasTransform, w.transform, b.nAvatar)
    nAlive = nAlive + ((bOk and bHas == true or bOk2 and bHas2 == true) and 1 or 0)
  end
  Log("cleared " .. #tOld .. " stillAlive=" .. nAlive)
end

-- Each count is bracketed by an empty run, so drift of the zoo itself shows up.
BuildSync.QueueJob(function()
  Settle(6)
  Measure("empty")
  for _, nWant in ipairs({9, 23, 9, 23}) do
    for i = 1, nWant do
      SpawnOne(i)
    end
    Settle(4)
    local nBuilt = 0
    for _, b in ipairs(tBodies) do
      nBuilt = nBuilt + (b.nAvatar ~= nil and b.bAnimated and 1 or 0)
    end
    Log("SHOW " .. nBuilt)
    Measure("avatars=" .. nWant .. " built=" .. nBuilt)
    Clear()
    Settle(4)
    Measure("empty")
  end
  Log("DONE2")
end)
return "AVFPS started, group " .. tostring(tLook.group)
