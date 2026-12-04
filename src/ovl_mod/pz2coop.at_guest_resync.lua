-- Autotest plan module (loaded lazily by pz2coop.autotest.lua).
-- Plan "guest_resync" (G5): the guest Co-op menu's Resync button. Solo loopback: the button's command goes out as the
-- guest's request, loops back to this host, and the join-time snapshot sender saves and reloads the zoo. The forced
-- drift is the host vehicle speed multiplier a guest holds. Host and "guest" share one world here, so a build that
-- differs between two zoos is not covered (that needs 2 PCs).
local global = _G
local string = global.string
local tostring = global.tostring
local tonumber = global.tonumber
local rawget = global.rawget
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local Plan = module(...)

local c_nLoadTimeout = 120.0
local c_nSettle = 4.0

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  local gr = nil

  local Select = function(_sEvent)
    require("Windows.MainHUD").OnPauseMenuUISelect(nil, "pz2coop_" .. _sEvent)
  end

  -- The percentage vehicles.lua last pushed to the DLL's vehicle patch.
  local Applied = function()
    local v = rawget(global, "__PZ2CoopVehiclesState")
    return v and v.nAppliedSpeedPct
  end

  local Counts = function()
    local b = rawget(global, "__PZ2CoopBridgeState") or {}
    return b.nGuestResyncTaken or 0, b.nGuestResyncRefused or 0
  end

  local HostSpeed = function()
    return Bridge.GetHostVehSpeed and Bridge.GetHostVehSpeed()
  end

  local Finish = function()
    if Bridge.SetHostVehSpeed ~= nil then
      Bridge.SetHostVehSpeed(nil)
    end
    SetStage("cleanup")
  end

  local Step = function()
    if gr == nil then
      local tPrefs = Bridge.GetPrefs()
      local nHost = tonumber(tPrefs and tPrefs.veh_speed) or 100
      gr = {nHost = nHost, nDrift = nHost == 250 and 50 or 250, sPhase = "drift", nAt = s.nStageTime}
      -- Forced drift: this "guest" holds a speed multiplier the host does not use.
      if Bridge.SetHostVehSpeed ~= nil then
        Bridge.SetHostVehSpeed(gr.nDrift)
      end
      return
    end
    local nT = s.nStageTime - gr.nAt
    if gr.sPhase == "drift" then
      if nT >= 1.5 then
        Record("gr_drift", HostSpeed() == gr.nDrift and Applied() == gr.nDrift,
          "host=" .. gr.nHost .. " forced=" .. gr.nDrift .. " held=" .. tostring(HostSpeed()) ..
          " applied=" .. tostring(Applied()))
        gr.nTaken, gr.nRefused = Counts()
        -- The button, pressed twice 0.6 s apart (past pz2coop.ui.lua's 0.3 s click debounce): the host takes the
        -- first and refuses the second (5 s throttle).
        Select("requestresync")
        gr.sPhase, gr.nAt = "ask", s.nStageTime
      end
    elseif gr.sPhase == "ask" then
      if nT >= 0.6 and not gr.bSecond then
        gr.bSecond = true
        Select("requestresync")
      elseif nT >= 1.5 then
        local nTaken, nRefused = Counts()
        nTaken, nRefused = nTaken - gr.nTaken, nRefused - gr.nRefused
        Record("gr_throttle", nTaken == 1 and nRefused == 1,
          "taken=" .. nTaken .. " refused=" .. nRefused .. " (want 1 and 1)")
        if nTaken < 1 then
          Record("gr_snapshot_reload", false, "no snapshot was requested from the host")
          return Finish()
        end
        gr.sPhase, gr.nAt = "leave", s.nStageTime
      end
    elseif gr.sPhase == "leave" then
      if not Bridge.IsSyncedPark() then
        gr.sPhase, gr.nAt = "load", s.nStageTime
      elseif nT >= c_nLoadTimeout then
        Record("gr_snapshot_reload", false, "the snapshot never replaced the zoo")
        return Finish()
      end
    elseif gr.sPhase == "load" then
      if Bridge.IsSyncedPark() then
        gr.sPhase, gr.nAt = "settle", s.nStageTime
      elseif nT >= c_nLoadTimeout then
        Record("gr_snapshot_reload", false, "the zoo never came back")
        return Finish()
      end
    elseif nT >= c_nSettle then
      Record("gr_snapshot_reload", true, "zoo replaced by the host's snapshot and back up")
      Record("gr_veh_speed_reconverged", HostSpeed() == gr.nHost and Applied() == gr.nHost,
        "host=" .. gr.nHost .. " held=" .. tostring(HostSpeed()) .. " applied=" .. tostring(Applied()))
      local m = require("Managers.PZ2CoopManager").GetActive()
      local nLedgers = m and m.nLedgerCount or 0
      Record("gr_ledger_after_snapshot", nLedgers >= 1, "ledgers sent since the reload=" .. nLedgers)
      Finish()
    end
  end

  return {gr_run = Step}
end
