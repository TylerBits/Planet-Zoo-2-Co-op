-- Autotest plan module (loaded lazily by pz2coop.autotest.lua).
-- Plan "guest_resync" (G5): the guest Co-op menu's Resync button. Solo loopback: the button's command goes out as the
-- guest's request, loops back to this host, and the join-time snapshot sender saves and reloads the zoo. The forced
-- drift is a guest edit the host's zoo lacks (host "missing edits" list): only a fresh snapshot ends it. A drifted
-- vehicle speed multiplier heals on its own (the host re-sends it every second). Host and "guest" share one world
-- here, so a build that differs between two zoos is not covered (that needs 2 PCs).
local global = _G
local string = global.string
local tostring = global.tostring
local tonumber = global.tonumber
local math = global.math
local rawget = global.rawget
local pcall = global.pcall
local api = global.api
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

  local Missing = function()
    return #Bridge.GetHostMissing()
  end

  -- Host room flags (name tags hidden, walk speed) that came in the snapshot's "base" packet.
  local BaseFlags = function()
    local b = rawget(global, "__PZ2CoopBridgeState") or {}
    return b.nBaseFlags or 0
  end

  -- P1-C: the friend's (loopback mirror's) name tag as the label widget draws it.
  local Tag = function()
    local P = require("PZ2Coop.Presence")
    local st = P.GetLabelMuxState()
    local nLbl = -1
    pcall(function()
      local m = api.world.GetScript(api.world.GetActive()).tEnvironment:RequireInterface(
        "Interfaces.IUIBillboardWidgetsManager")
      local w = m.tActiveWidgetObjects and m.tActiveWidgetObjects[api.world.GetWorldAPIs().billboardwidgets.WidgetType_WidgetLabel]
      nLbl = w and w.nLabelCount or 0
    end)
    local bOk = P.GetLabelPos(0) ~= nil and st ~= nil and st.nLastC >= 1 and st.bActive and nLbl >= st.nLastV + st.nLastC
    return bOk, string.format("pos=%s C=%s V=%s active=%s pushed=%s nLbl=%d", tostring(P.GetLabelPos(0) ~= nil),
      tostring(st and st.nLastC), tostring(st and st.nLastV), tostring(st and st.bActive),
      tostring(st and st.bLabelsPushed), nLbl)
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
      -- Forced drifts: a guest edit the host could not apply, and a speed multiplier the host does not use.
      Bridge.NoteHostMissing(1, "autotest drift edit")
      if Bridge.SetHostVehSpeed ~= nil then
        Bridge.SetHostVehSpeed(gr.nDrift)
      end
      return
    end
    local nT = s.nStageTime - gr.nAt
    if gr.sPhase == "drift" then
      if nT >= 1.5 then
        Record("gr_drift", Missing() >= 1, "host missing edits=" .. Missing() .. " (want >= 1 before the Resync)")
        Record("gr_vspd_autoheal", HostSpeed() == gr.nHost and Applied() == gr.nHost,
          "host=" .. gr.nHost .. " forced=" .. gr.nDrift .. " held=" .. tostring(HostSpeed()) ..
          " applied=" .. tostring(Applied()) .. " (1 s re-send, no Resync)")
        gr.nTaken, gr.nRefused = Counts()
        gr.nBaseFlags = BaseFlags()
        gr.bTagBefore, gr.sTagBefore = Tag()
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
    elseif gr.sPhase == "rebuild" then
      if nT >= 2.0 then
        local bTag, sTag = Tag()
        Record("gr_nametag_context_rebuild", gr.bCleared and bTag, "native clear=" .. tostring(gr.bCleared) .. " " .. sTag)
        -- PERF-01 quantitative perf gate: zero legacy SpatialDatabase probe callbacks on BuildSync,
        -- zero false-positive DriftSync storms, and sub-millisecond DriftSync per-frame Update cost.
        local BuildSync = require("PZ2Coop.BuildSync")
        local DriftSync = require("PZ2Coop.DriftSync")
        local nSpatialVol = tonumber(string.match(BuildSync.Summary(), "volume SpatialDatabase=(%d+)") or "0") or 0
        local tm = api.time
        local nT0 = tm.GetPerformanceTimer()
        for _ = 1, 60 do
          DriftSync.Update(0.016)
        end
        local nDriftUs = tm.PerformanceTimeToMilliseconds(tm.DiffPerformanceTimers(tm.GetPerformanceTimer(), nT0)) * 1000 / 60
        local nSent, nComp, nTrunc = DriftSync.Counts()
        Record("gr_perf_budget", nSpatialVol == 0 and nDriftUs <= 500.0, string.format(
          "spatialVol=%d driftUsPerFrame=%.1f driftSent=%d driftComp=%d driftTrunc=%d",
          nSpatialVol, nDriftUs, nSent or 0, nComp or 0, nTrunc or 0))
        Finish()
      end
    elseif nT >= c_nSettle then
      Record("gr_snapshot_reload", true, "zoo replaced by the host's snapshot and back up")
      Record("gr_veh_speed_reconverged", HostSpeed() == gr.nHost and Applied() == gr.nHost,
        "host=" .. gr.nHost .. " held=" .. tostring(HostSpeed()) .. " applied=" .. tostring(Applied()))
      Record("gr_host_missing_cleared", Missing() == 0, "host missing edits after the snapshot=" .. Missing())
      local tPrefs = Bridge.GetPrefs() or {}
      local nWant = math.max(50, math.min(250, math.floor((tonumber(tPrefs.walk_speed) or 100) + 0.5)))
      Record("gr_base_flags", BaseFlags() > gr.nBaseFlags and Bridge.GetHostWalkSpeed() == nWant and
        Bridge.GetHostHideTags() == (tPrefs.host_hide_tags == true),
        "base packets with flags=" .. (BaseFlags() - gr.nBaseFlags) .. " wspd=" .. tostring(Bridge.GetHostWalkSpeed()) ..
        " want=" .. nWant .. " tags=" .. tostring(Bridge.GetHostHideTags()))
      local m = require("Managers.PZ2CoopManager").GetActive()
      local nLedgers = m and m.nLedgerCount or 0
      Record("gr_ledger_after_snapshot", nLedgers >= 1, "ledgers sent since the reload=" .. nLedgers)
      local bTag, sTag = Tag()
      Record("gr_nametag_after_resync", gr.bTagBefore and bTag, "before(" .. gr.sTagBefore .. ") after(" .. sTag .. ")")
      -- The engine rebuilds the label widget context on its own (world reload, UI reload): the native clear skips
      -- the co-op mux, so its cache still says "pushed" while nothing is drawn. The idle friend must get its tag back.
      local bCleared = pcall(function()
        local mgr = api.world.GetScript(api.world.GetActive()).tEnvironment:RequireInterface(
          "Interfaces.IUIBillboardWidgetsManager")
        mgr.__pz2CoopLabelMux.fnOrigClear(mgr, api.world.GetWorldAPIs().billboardwidgets.WidgetType_WidgetLabel, true)
      end)
      gr.bCleared, gr.sPhase, gr.nAt = bCleared, "rebuild", s.nStageTime
    end
  end

  return {gr_run = Step}
end
