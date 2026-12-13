-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): batch 2 session + ledger checks.
-- Solo host with loopback: pause/speed broadcast (SIM-02), guest speed request applied on the host, time-of-day
-- lighting override (SIM-01), reputation overlay surviving ParkRatingManager's recalculation (SIM-03), then a
-- clean api.game.Quit with the Steam room still open (NET-02; tools/test_live_game.py watches the exit).
local global = _G
local api = global.api
local string = global.string
local math = global.math
local table = global.table
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.sl, s.slq = nil, nil -- per-run state (Register runs once per Autotest.Start)

  local Manager = function()
    return require("Managers.PZ2CoopManager").GetActive()
  end

  local HUD = function()
    local worldScript = api.world.GetScript(api.world.GetActive())
    return worldScript and worldScript.GetHUD and worldScript:GetHUD()
  end

  local SimSettings = function()
    local t = HUD():GetSimulationTimeSettings()
    return t.bPaused == true, t.nTimeScaleIndex
  end

  local Fail = function(_sName, _sDetail)
    Record(_sName, false, _sDetail)
    SetStage("cleanup")
  end

  -- Pause through the HUD like the pause button: the hook must broadcast it at once, and the 1 Hz ledger must
  -- keep running while the sim is paused.
  local StepSpeed = function()
    local m = Manager()
    if m == nil then
      return Fail("sl_pause_broadcast", "no active PZ2CoopManager")
    end
    local sl = s.sl
    if sl == nil then
      sl = {sPhase = "settle"}
      s.sl = sl
      HUD():ChangeSimulationSpeedSettings(false, 1)
      return
    end
    if sl.sPhase == "settle" then
      if s.nStageTime >= 1.5 then
        sl.nCountBefore = m.nLedgerCount
        sl.sPhase, sl.nAt = "paused", s.nStageTime
        HUD():ChangeSimulationSpeedSettings(true, nil)
      end
    elseif sl.sPhase == "paused" then
      local nT = s.nStageTime - sl.nAt
      if sl.nBroadcastAt == nil and m.nLastSentSpeed == 0 then
        sl.nBroadcastAt = nT
        sl.nCountAtBroadcast = m.nLedgerCount
      end
      if nT >= 3.2 then
        local bPaused = SimSettings()
        Record("sl_pause_broadcast", sl.nBroadcastAt ~= nil and sl.nBroadcastAt <= 0.5 and bPaused,
          string.format("broadcastAt=%s paused=%s", tostring(sl.nBroadcastAt), tostring(bPaused)))
        local nWhilePaused = m.nLedgerCount - (sl.nCountAtBroadcast or m.nLedgerCount)
        Record("sl_paused_ledger_runs", nWhilePaused >= 2 and m.nLastSentSpeed == 0,
          string.format("ledgersWhilePaused=%d lastSpeed=%s", nWhilePaused, tostring(m.nLastSentSpeed)))
        -- What a guest's request does on the host (the packet handler, as the friend's 0x12 reaches it).
        m:_OnSessionPacket({k = "session", op = "speed", speed = 2})
        sl.sPhase, sl.nAt = "request", s.nStageTime
      end
    elseif sl.sPhase == "request" then
      if s.nStageTime - sl.nAt >= 0.6 then
        local bPaused, nIndex = SimSettings()
        Record("sl_friend_speed_request", not bPaused and nIndex == 2 and m.nLastSentSpeed == 2,
          string.format("paused=%s index=%s lastSent=%s", tostring(bPaused), tostring(nIndex), tostring(m.nLastSentSpeed)))
        HUD():ChangeSimulationSpeedSettings(false, 1)
        SetStage("sl_tod")
      end
    end
  end

  -- The guest-side lighting override, and the host's read-back of its own clock afterwards.
  local StepTod = function()
    local m = Manager()
    local park = api.world.GetWorldAPIs().park
    local bApplied = m:_ApplyTimeOfDay(3.5)
    local bOver = park:IsApparentTimeOfDayOverridden()
    local nH, nM = park:GetApparentTimeOfDay()
    m:_ClearHostOverrides()
    local bCleared = not park:IsApparentTimeOfDayOverridden()
    local bOk = bApplied and bOver and nH == 3 and type(nM) == "number" and math.abs(nM - 30) <= 1 and bCleared
    Record("sl_tod_override", bOk, string.format("applied=%s overridden=%s apparent=%s:%s cleared=%s",
      tostring(bApplied), tostring(bOver), tostring(nH), tostring(nM), tostring(bCleared)))
    -- API audit for docs: does the retail park API expose a sim-clock setter that vanilla Lua never calls?
    local tProbe = {}
    for _, sName in global.ipairs({"SetTimeOfDay", "SetParkTime", "SetTimeOfMonth", "SetHour", "SetDayPropThrough"}) do
      local bHas = pcall(function() return park[sName] end)
      local vFn = bHas and park[sName] or nil
      table.insert(tProbe, sName .. "=" .. type(vFn))
    end
    Log("park clock setters: " .. table.concat(tProbe, " "))
    -- SIM-05: the friend's weather-panel time (its 0x12 on the host), and the panel hook itself on the real HUD.
    m:_OnSessionPacket({k = "session", op = "tod", tod = 21})
    local bFriend = park:IsApparentTimeOfDayOverridden()
    local nFH, nFM = park:GetApparentTimeOfDay()
    m:_OnSessionPacket({k = "session", op = "tod", tod = false})
    local bFriendCleared = not park:IsApparentTimeOfDayOverridden()
    local bHooked = global.require("Windows.MainHUD").__PZ2CoopTodHook == true
    local bPanel = pcall(function() HUD():_UpdateApparentTimeOverride() end)
    Record("sl_friend_tod_request", bFriend and nFH == 21 and nFM == 0 and bFriendCleared and bHooked and bPanel,
      string.format("overridden=%s apparent=%s:%s cleared=%s hook=%s panelCall=%s", tostring(bFriend), tostring(nFH),
        tostring(nFM), tostring(bFriendCleared), tostring(bHooked), tostring(bPanel)))
    -- SIM-04: override, read back and clear through the retail weather/season API, and the panel hooks.
    local weather = api.world.GetWorldAPIs().weather
    local nNatural, nNaturalSeason = m:_ReadSky()
    m:_ApplySky(weather.WeatherType_Rain, 2.5)
    local bWx = weather:IsWeatherOverriden()
    local bMonth = park:IsApparentTimeOfMonthOverridden()
    local _, nSeason = m:_ReadSky()
    m:_ClearHostOverrides()
    local bSkyCleared = not weather:IsWeatherOverriden() and not park:IsApparentTimeOfMonthOverridden()
    local HUDClass = global.require("Windows.MainHUD")
    local bSkyHooked = HUDClass.__PZ2CoopHook_SetWeatherOverride and HUDClass.__PZ2CoopHook_ClearWeatherOverride and
      HUDClass.__PZ2CoopHook_UpdateApparentSeasonOverride
    Record("sl_sky", nNatural ~= nil and nNaturalSeason ~= nil and bWx and bMonth and
      math.abs((nSeason or -1) - 2.5) < 0.1 and bSkyCleared and bSkyHooked == true,
      string.format("natural=%s/%s overridden=%s/%s season=%s cleared=%s hooks=%s", tostring(nNatural),
        tostring(nNaturalSeason), tostring(bWx), tostring(bMonth), tostring(nSeason), tostring(bSkyCleared),
        tostring(bSkyHooked)))
    SetStage("sl_rep")
  end

  -- Host values laid over the local ParkRatingManager must survive its own 5 s recalculation, and go away again.
  local StepRep = function()
    local m = Manager()
    local prm = m:_GetRatingManager()
    if prm == nil then
      return Fail("sl_rep_overlay", "no IParkRatingManager")
    end
    local nBefore = prm:GetReputation()
    m:_ApplyReputation({k = "session", op = "rep", nReputation = 0.777, nEducationRating = 0.555, est = true}, true)
    local nApplied = prm:GetReputation()
    prm:_CalculateReputation()
    local nAfterCalc = prm:GetReputation()
    local nEdu = prm:GetReputationCategories().nEducationRating
    m:_ClearHostOverrides()
    prm:_CalculateReputation()
    local nRestored = prm:GetReputation()
    local bOk = nApplied == 0.777 and nAfterCalc == 0.777 and nEdu == 0.555 and nRestored ~= 0.777
    Record("sl_rep_overlay", bOk, string.format("before=%s applied=%s afterCalc=%s edu=%s restored=%s",
      tostring(nBefore), tostring(nApplied), tostring(nAfterCalc), tostring(nEdu), tostring(nRestored)))
    SetStage("sl_hub")
  end

  -- NET-06: Entering an in-zoo hub (Trade Center / Animal Market / Research / Conservation Map) activates
  -- StartScreenEnvironment while DarwinEnvironment stays alive: must NOT emit host_left_world, and resuming
  -- the same park must set WasLastResumeFromHub()=true. Genuine Return to Main Menu MUST emit host_left_world.
  local StepHub = function()
    local tState = global.rawget(global, "__PZ2CoopBridgeState")
    if type(tState) ~= "table" then
      return Fail("sl_hub_no_kick", "no __PZ2CoopBridgeState")
    end
    -- Snapshot live Bridge state so we test real NoteEnvironment without disturbing the live park.
    local tSavedEnvs = {}
    for k, v in global.pairs(tState.tLiveEnvironments or {}) do
      tSavedEnvs[k] = {sPrototype = v.sPrototype, bActive = v.bActive}
    end
    local bSavedLoop = tState.bLoopback
    local bSavedConn = tState.bPeerConnected
    local sSavedRole = tState.sRole
    local bSavedGuest = tState.bGuestWorld
    local bSavedHub = tState.bInZooHub
    local bSavedResume = tState.bLastResumeFromHub
    local bSavedReturn = tState.bReturningToMainMenu
    local fnOrigSend = Bridge.SendPacket
    local nHubKicks, nMenuKicks = 0, 0
    local sPhase = "hub"
    Bridge.SendPacket = function(_nType, _sPayload, _tData)
      if type(_tData) == "table" and _tData.k == "session" and _tData.op == "host_left_world" then
        if sPhase == "hub" then
          nHubKicks = nHubKicks + 1
        else
          nMenuKicks = nMenuKicks + 1
        end
        return true
      end
      return fnOrigSend(_nType, _sPayload, _tData)
    end
    local tPark, tStart = {}, {}
    local bOkRun, sErr = pcall(function()
      tState.tLiveEnvironments = {}
      tState.sRole = "host"
      tState.bPeerConnected = true
      tState.bLoopback = false
      tState.bGuestWorld = true
      Bridge.NoteEnvironment(tStart, "Environments.StartScreenEnvironment", "Init")
      Bridge.NoteEnvironment(tPark, "Environments.DarwinEnvironment", "Init")
      Bridge.NoteEnvironment(tPark, "Environments.DarwinEnvironment", "Activate")
      -- 1) Open Trade Center / Hub (Darwin Deactivate -> StartScreen Activate, no MODE_HOME)
      Bridge.NoteEnvironment(tPark, "Environments.DarwinEnvironment", "Deactivate")
      Bridge.NoteEnvironment(tStart, "Environments.StartScreenEnvironment", "Activate")
    end)
    local bInHub = Bridge.IsInZooHub ~= nil and Bridge.IsInZooHub()
    local bGuestKept = tState.bGuestWorld == true
    local bResumeHub = false
    if bOkRun then
      bOkRun, sErr = pcall(function()
        -- 2) Close Trade Center -> return to same live park
        Bridge.NoteEnvironment(tStart, "Environments.StartScreenEnvironment", "Deactivate")
        Bridge.NoteEnvironment(tPark, "Environments.DarwinEnvironment", "Activate")
        bResumeHub = Bridge.WasLastResumeFromHub ~= nil and Bridge.WasLastResumeFromHub()
        -- 3) Actual Return to Main Menu (NoteReturningToMainMenu -> Deactivate -> StartScreen Activate)
        sPhase = "menu"
        Bridge.NoteReturningToMainMenu()
        Bridge.NoteEnvironment(tPark, "Environments.DarwinEnvironment", "Deactivate")
        Bridge.NoteEnvironment(tStart, "Environments.StartScreenEnvironment", "Activate")
      end)
    end
    local bGuestCleared = tState.bGuestWorld == false
    -- Restore live Bridge state cleanly before quit stage.
    Bridge.SendPacket = fnOrigSend
    tState.tLiveEnvironments = tSavedEnvs
    tState.bLoopback = bSavedLoop
    tState.bPeerConnected = bSavedConn
    tState.sRole = sSavedRole
    tState.bGuestWorld = bSavedGuest
    tState.bInZooHub = bSavedHub
    tState.bLastResumeFromHub = bSavedResume
    tState.bReturningToMainMenu = bSavedReturn

    local bPass = bOkRun and nHubKicks == 0 and bInHub and bGuestKept and bResumeHub and nMenuKicks == 1 and bGuestCleared
    Record("sl_hub_no_kick", bPass, string.format(
      "ok=%s hubKicks=%d inHub=%s guestKept=%s resumeHub=%s menuKicks=%d guestCleared=%s err=%s",
      tostring(bOkRun), nHubKicks, tostring(bInHub), tostring(bGuestKept), tostring(bResumeHub),
      nMenuKicks, tostring(bGuestCleared), tostring(sErr)))
    SetStage("sl_quit")
  end

  -- Ends the run without "leave": the room stays open so the quit shuts Steam down with a live lobby + socket.
  local StepQuit = function()
    local q = s.slq
    -- quit_probe enters straight from park load: let the park settle first (quitting mid-stream is another case).
    if q == nil and s.sPlan == "quit_probe" and s.nStageTime < 8.0 then
      return
    end
    if q == nil then
      q = {}
      s.slq = q
      -- session_ledger quits as host; quit_probe (no room) is the same quit without any Steam session.
      local bWantHost = s.sPlan ~= "quit_probe"
      Record("sl_quit_requested", (Bridge.GetRole() == "host") == bWantHost, "role=" .. Bridge.GetRole())
      Bridge.SetLoopback(false)
      Bridge.Log(string.format("AUTOTEST_SUMMARY pass=%d fail=%d", s.nPass, s.nFail))
      Bridge.Log("AUTOTEST_DONE")
      Bridge.Flush(true)
      return
    end
    if s.nStageTime >= 1.0 and not q.bQuit then
      q.bQuit = true
      Bridge.Log("autotest: api.game.Quit(true)")
      Bridge.Flush(true)
      s.bActive = false
      s.sStage = "done"
      api.game.Quit(true)
    end
  end

  return {
    sl_speed = StepSpeed,
    sl_tod = StepTod,
    sl_rep = StepRep,
    sl_hub = StepHub,
    sl_quit = StepQuit,
  }
end
