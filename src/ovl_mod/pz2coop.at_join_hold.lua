-- Autotest plan module (loaded lazily by pz2coop.autotest.lua).
-- Plan "join_hold": a "Test join" reloads the zoo as a joining guest would. The friend's edits that arrive while the zoo
-- loads must be applied once it is up, and an edit the save already holds must not be applied a second time.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local pairs = global.pairs
local tostring = global.tostring
local tonumber = global.tonumber
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_sPart = "pl_waterbutt" -- the engine spelling, as every sender uses it
local c_nLoadTimeout = 120.0
local c_nApplyWait = 20.0

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  local jh = nil

  local Stat = function(_sName)
    return tonumber(string.match(require("PZ2Coop.BuildSync").Summary(), _sName .. "=(%d+)") or "0") or 0
  end

  local Applied = function()
    return Stat("applied part " .. c_sPart)
  end

  -- Loopback shifts a sent x 50 m east; this is where it lands.
  local Mirrored = function(_t)
    local t = {}
    for k, v in pairs(_t) do
      t[k] = v
    end
    t.x = t.x + 5000
    return t
  end

  local Step = function()
    if jh == nil then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local x, z = vCam:GetX() - 60, vCam:GetZ()
      local y = H.RaycastGroundY(x, z, 0)
      local Part = function(_nDz)
        return {k = "p", n = c_sPart, x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5),
          z = math.floor((z + _nDz) * 100 + 0.5), yaw = 0, pitch = 0, roll = 0}
      end
      -- tSaved stands in the zoo before it is saved; tNew is built while the guest loads.
      jh = {sPhase = "place", nAt = 0, tSaved = Part(0), tNew = Part(8)}
      require("PZ2Coop.BuildSync").OnPacket({nType = 0x20, tData = Mirrored(jh.tSaved)})
      Bridge.StartFence(2) -- slot 1 is empty, but the DLL answers with its fence all the same
      jh.bFencedAtOnce = Bridge.IsFenced()
      return
    end
    local nT = s.nStageTime - jh.nAt
    if jh.sPhase == "place" then
      if nT >= 6.0 then
        Record("jh_fence", not jh.bFencedAtOnce and Bridge.IsFenced(),
          "fence from the DLL: at once=" .. tostring(jh.bFencedAtOnce) .. " after 6 s=" .. tostring(Bridge.IsFenced()))
        Bridge.EndFence()
        Record("jh_settled", require("PZ2Coop.BuildSync").IsIdle() and require("PZ2Coop.RegionSync").IsIdle() and
          require("PZ2Coop.WaterSync").IsIdle() and require("PZ2Coop.TerrainSync").IsIdle() and
          require("PZ2Coop.StaffSync").IsIdle(), "nothing waits before the save")
        jh.nBefore, jh.nThere = Applied(), Stat("already there")
        Record("jh_saved_part", jh.nBefore >= 1, "placed before the save=" .. jh.nBefore)
        Bridge.RequestTestJoin()
        jh.sPhase, jh.nAt = "join", s.nStageTime
      end
    elseif jh.sPhase == "join" then
      -- The old park's manager has shut down: nobody handles packets now, exactly as on a loading guest.
      if not Bridge.IsSyncedPark() then
        jh.bSent = Bridge.SendPacket(0x20, nil, jh.tSaved) and Bridge.SendPacket(0x20, nil, jh.tNew)
        jh.sPhase, jh.nAt = "load", s.nStageTime
      elseif nT >= c_nLoadTimeout then
        Record("jh_load", false, "the test join never left the old zoo")
        SetStage("cleanup")
      end
    elseif jh.sPhase == "load" then
      if Bridge.IsSyncedPark() then
        Record("jh_load", jh.bSent == true, "zoo reloaded, edits sent while loading=" .. tostring(jh.bSent))
        jh.sPhase, jh.nAt = "apply", s.nStageTime
      elseif nT >= c_nLoadTimeout then
        Record("jh_load", false, "the zoo never came back")
        SetStage("cleanup")
      end
    elseif nT >= c_nApplyWait then
      local nNow = Applied()
      local nApplied = nNow >= jh.nBefore and nNow - jh.nBefore or nNow -- the module may have been re-run
      local nThereNow = Stat("already there")
      local nThere = nThereNow >= jh.nThere and nThereNow - jh.nThere or nThereNow
      Record("jh_applied", nApplied >= 1, "edits applied after the load=" .. nApplied)
      Record("jh_no_duplicate", nApplied == 1 and nThere == 1,
        "one edit in the save + one new: applied=" .. nApplied .. " skipped=" .. nThere)
      SetStage("cleanup")
    end
  end

  return {jh_join = Step}
end
