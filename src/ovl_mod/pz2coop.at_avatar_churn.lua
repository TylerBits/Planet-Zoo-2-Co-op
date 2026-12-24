-- Autotest plan module (loaded lazily by pz2coop.autotest.lua). Plan "avatar_churn" (CRS-05, reports #38 #40 #41 #42: the
-- game crashed in a worker thread while a friend's avatar was shown in Explore). Three scripted friends with our own saved
-- look appear, vanish, change look while still being built, walk, jump, swim and emote, while the own player goes in and
-- out of Explore. The run fails if the game crashes (harness) or the friends' bodies are not there at the end.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local pcall = global.pcall
local pairs = global.pairs
local tostring = global.tostring
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_nFriends = 3
local c_nChurnTime = 55.0
local c_nSettleTime = 6.0
local c_nPoseEvery = 0.05
local c_tEmotes = {"cheer", "laugh", "dance", "phone", "photo", "sad"}
local c_tModes = {"Select", "WalkingCamera", "Select", "WalkingCameraInit", "WalkingCamera"}

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.ac = nil

  local Friend = function(_nSlot, _nType, _tData)
    Bridge.InjectMsgForTest({sKind = "packet", nType = _nType, nSender = _nSlot, tData = _tData})
  end

  local OwnLook = function()
    local GameDatabase = require("Database.GameDatabase")
    local tSaved = GameDatabase.GetPlayer(GameDatabase.GetPlayerKey(api.player.GetGameOwner())):GetMainAvatarData()
    return tSaved and require("StartScreen.Shared.StartScreenAvatar").AvatarVersionCheck(tSaved.tData)
  end

  local Begin = function()
    local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
    local ac = {nAt = s.nStageTime, x = vCam:GetX(), z = vCam:GetZ(), nPoseAt = 0, nModeAt = 2.0, nMode = 0, tNext = {},
      nLooks = 0, nEmotes = 0}
    ac.y = H.RaycastGroundY(ac.x, ac.z, 0)
    -- Scripted friends have no connection; without one their poses count as lost.
    ac.fnConnected = Bridge.IsPeerConnected
    Bridge.IsPeerConnected = function()
      return true
    end
    s.ac = ac
    local tList = {{slot = 0, role = "host", id = "1", name = "Host"}}
    for i = 1, c_nFriends do
      tList[i + 1] = {slot = i, role = "builder", id = "7656119796026573" .. i, name = "Friend " .. i}
      ac.tNext[i] = 0.2 * i
    end
    Bridge.InjectMsgForTest({sKind = "event", tData = {event = "players", self = 0, list = tList}})
    local bOk, tLook = pcall(OwnLook)
    ac.tLook = bOk and tLook or nil
  end

  local Bodies = function()
    local n, sWhat = 0, ""
    for i = 1, c_nFriends do
      local t = require("PZ2Coop.Presence").GetFriendBody(i)
      if t ~= nil and t.nAvatar ~= nil then
        n = n + 1
      end
      sWhat = sWhat .. " " .. i .. "=" .. tostring(t ~= nil and t.nAvatar)
    end
    return n, sWhat
  end

  local StepRun = function()
    local ac = s.ac
    if ac == nil then
      return Begin()
    end
    if ac.tLook == nil then
      Record("ac_look", false, "no saved avatar on this account")
      return SetStage("cleanup")
    end
    local nT = s.nStageTime - ac.nAt
    local bChurn = nT < c_nChurnTime
    if nT >= ac.nPoseAt then
      ac.nPoseAt = nT + c_nPoseEvery
      for i = 1, c_nFriends do
        -- On foot in circles (walk, run, jump); every 7 s each friend is back in the build view for 1 s.
        local a = nT * (0.4 + 0.5 * i)
        local x, z = ac.x + (3 + i) * math.cos(a), ac.z + (3 + i) * math.sin(a)
        local bFoot = not bChurn or (nT + i * 2) % 7 > 1
        local nJump = bChurn and math.max(0, math.sin(nT * 3 + i)) * 0.6 or 0
        Friend(i, 0x10, {cx = x, cy = ac.y + 1.65 + nJump, cz = z, px = x, py = ac.y, pz = z, yaw = a, pitch = 0,
          m = bFoot and 1 or 0})
      end
    end
    for i = 1, c_nFriends do
      if nT >= ac.tNext[i] and (bChurn or ac.nLooks == 0) then
        -- Short gaps hit a body that is still being built, long ones a finished one.
        ac.tNext[i] = nT + (math.random() < 0.5 and 0.05 + math.random() * 0.3 or 1 + math.random() * 3)
        if math.random() < 0.6 then
          Friend(i, 0x12, ac.tLook)
          ac.nLooks = ac.nLooks + 1
        else
          Friend(i, 0x12, {k = "action", op = "emote", id = c_tEmotes[math.random(#c_tEmotes)], moving = false})
          ac.nEmotes = ac.nEmotes + 1
        end
      end
    end
    if bChurn and nT >= ac.nModeAt then
      ac.nMode = ac.nMode % #c_tModes + 1
      ac.nModeAt = nT + 1 + math.random() * 2.5
      pcall(function()
        require("Editors.Shared.BaseUIMode").SetNewMode(c_tModes[ac.nMode], c_tModes[ac.nMode] ~= "Select" and
          {vStartingPos = require("Vector3"):new(ac.x, ac.y + 1.65, ac.z), vStartingYPR = require("Vector3"):new(0, 0, 0)} or
          nil)
      end)
    end
    if not bChurn and not ac.bLast then
      ac.bLast = true
      for i = 1, c_nFriends do
        Friend(i, 0x12, ac.tLook)
      end
    end
    if nT >= c_nChurnTime + c_nSettleTime then
      local n, sWhat = Bodies()
      Record("ac_bodies_after_churn", n == c_nFriends, string.format("bodies=%d (want %d)%s looks=%d emotes=%d", n,
        c_nFriends, sWhat, ac.nLooks, ac.nEmotes))
      pcall(function() require("Editors.Shared.BaseUIMode").SetNewMode("Select") end)
      Bridge.IsPeerConnected = ac.fnConnected
      SetStage("cleanup")
    end
  end

  return {ac_run = StepRun}
end
