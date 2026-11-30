-- Autotest plan module (loaded lazily by pz2coop.autotest.lua).
-- Plan "build_queue": remote building jobs keep their order while the player holds a blueprint (a delete must not
-- overtake the place it belongs to), and more than one ring (64 KB) of waiting lines still reaches the DLL.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local pcall = global.pcall
local error = global.error
local tostring = global.tostring
local tonumber = global.tonumber
local setmetatable = global.setmetatable
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_nHoldFor = 4.0 -- s the pretend blueprint tool stays open
local c_nSettleFor = 15.0 -- s for place + delete once it closed
local c_nProbeFor = 3.0
local c_nFloodLines, c_nFloodLineBytes = 110, 900 -- ~100 KB in one frame; the Lua -> DLL ring holds 64 KB
local c_nFloodDelay = 1.0
local c_nFloodWait = 6.0

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  local bq = nil

  local Stat = function(_sName)
    return tonumber(string.match(require("PZ2Coop.BuildSync").Summary(), _sName .. "=(%d+)") or "0") or 0
  end

  -- BuildSync's own hooks count a blueprint tool as open from Init until Shutdown. The stand-in fails on its first
  -- field access, so no vanilla tool code runs.
  local Tool = function(_sMethod)
    local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
    pcall(Mode[_sMethod], bq.tTool)
  end

  local Delete = function()
    require("PZ2Coop.BuildSync").OnPacket({nType = 0x21,
      tData = {h = 0, x = bq.tPos.x, y = bq.tPos.y, z = bq.tPos.z, r = 250}})
  end

  local StepOrder = function()
    local BuildSync = require("PZ2Coop.BuildSync")
    if bq == nil then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local x, z = vCam:GetX() - 60, vCam:GetZ()
      local y = H.RaycastGroundY(x, z, 0)
      bq = {sPhase = "hold", nAt = 0, nPlaced = Stat("applied group"), nDeleted = Stat("applied group delete"),
        nFailed = Stat("apply failed"),
        tTool = setmetatable({}, {__index = function() error("autotest stand-in") end}),
        tPos = {x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5) + 867, z = math.floor(z * 100 + 0.5)}}
      Tool("Init")
      BuildSync.OnPacket({nType = 0x20, sFile = Bridge.GetPrefix() .. "test_aquarium.bin",
        tData = {x = bq.tPos.x, y = bq.tPos.y, z = bq.tPos.z}})
      Delete()
      return
    end
    local nT = s.nStageTime - bq.nAt
    if bq.sPhase == "hold" then
      if nT >= c_nHoldFor then
        bq.nPlacedHeld = Stat("applied group") - bq.nPlaced
        Tool("Shutdown")
        bq.sPhase, bq.nAt = "settle", s.nStageTime
      end
    elseif bq.sPhase == "settle" then
      if nT >= c_nSettleFor then
        -- A second delete must find nothing any more.
        bq.nFailedBefore = Stat("apply failed")
        bq.nDeletedBefore = Stat("applied group delete")
        Delete()
        bq.sPhase, bq.nAt = "probe", s.nStageTime
      end
    elseif nT >= c_nProbeFor then
      local nPlaced = Stat("applied group") - bq.nPlaced
      local nDeleted = bq.nDeletedBefore - bq.nDeleted
      local nFailed = bq.nFailedBefore - bq.nFailed
      local nLeft = Stat("applied group delete") - bq.nDeletedBefore
      Record("bq_order", bq.nPlacedHeld == 0 and nPlaced >= 1 and nDeleted >= 1 and nFailed == 0 and nLeft == 0,
        string.format("placedWhileHeld=%d placed=%d deleted=%d failed=%d leftOver=%d", bq.nPlacedHeld, nPlaced,
          nDeleted, nFailed, nLeft))
      SetStage("bq_flood")
    end
  end

  -- Last: on the broken build nothing after this reaches diag.log, so the runner reports a timeout.
  local StepFlood = function()
    if s.nStageTime < c_nFloodDelay then
      return -- the order check's own line must leave first
    end
    if not bq.bFlooded then
      bq.bFlooded = true
      local sPad = string.rep("x", c_nFloodLineBytes)
      for i = 1, c_nFloodLines do
        Bridge.Log("flood " .. i .. " " .. sPad)
      end
      Bridge.SendCommand("status")
      bq.nVersion = Bridge.GetSession().nVersion or 0
      return
    end
    if s.nStageTime >= c_nFloodWait then
      local bAnswered = (Bridge.GetSession().nVersion or 0) > bq.nVersion
      Record("bq_flood", bAnswered, "DLL answered after " .. c_nFloodLines .. " lines: " .. tostring(bAnswered))
      SetStage("cleanup")
    end
  end

  return {
    bq_order = StepOrder,
    bq_flood = StepFlood,
  }
end
