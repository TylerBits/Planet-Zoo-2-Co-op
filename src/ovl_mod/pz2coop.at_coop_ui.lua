-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): the Co-op screen's player controls and streamer mode.
-- Solo: hosts a real room and drives the same handler the Esc menu calls; the DLL answers for real. The second player
-- is a made-up entry in the host's list, so an actual kick / ban of a connected guest is not covered.
local global = _G
local string = global.string
local tostring = global.tostring
local rawget = global.rawget
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  s.cu = nil -- per-run state (Register runs once per Autotest.Start)

  local c_sGhost = "76561197960265729" -- never in the room, so the DLL must refuse it

  local Select = function(_sEvent)
    require("Windows.MainHUD").OnPauseMenuUISelect(nil, "pz2coop_" .. _sEvent)
  end

  local Published = function()
    local tUi = rawget(global, "__PZ2CoopUIState")
    return tUi ~= nil and tostring(tUi.sPublished) or ""
  end

  local Has = function(_sText)
    return string.find(Published(), _sText, 1, true) ~= nil
  end

  local Next = function(_sStage, _sEvent)
    if _sEvent ~= nil then
      Select(_sEvent)
    end
    SetStage(_sStage)
  end

  local StepStart = function()
    local t = Bridge.GetSession()
    if t.bStreamer == nil and s.nStageTime < 5.0 then
      return
    end
    Record("cu_prefs_from_dll", t.bStreamer ~= nil and t.tBans ~= nil, "streamer=" .. tostring(t.bStreamer) ..
      " hudCode=" .. tostring(t.bHudCode) .. " bans=" .. tostring(t.tBans and #t.tBans))
    Record("cu_lobby_caps", t.nMaxPlayers == 16 and t.nMaxBuilders == 3 and Has('"maxPlayers":16') and Has('"maxBuilders":3'),
      "maxPlayers=" .. tostring(t.nMaxPlayers) .. " maxBuilders=" .. tostring(t.nMaxBuilders))
    s.cu = {sCode = t.sCode, bStreamer = t.bStreamer, bHudCode = t.bHudCode}
    Select("hudcode:off")
    Next("cu_hidden", "streamer:on")
  end

  -- Each step waits past the DLL's answer, so a value the DLL did not keep would have been overwritten by now.
  local StepHidden = function()
    if s.nStageTime < 1.5 then
      return
    end
    Record("cu_streamer_hides_code", Has('"streamer":true') and Has('"hasCode":true') and not Has(s.cu.sCode),
      "code in UI data: " .. tostring(Has(s.cu.sCode)))
    Next("cu_shown", "hudcode:on")
  end

  local StepShown = function()
    if s.nStageTime < 1.5 then
      return
    end
    Record("cu_streamer_hud_code", Has('"hudCode":true') and Has(s.cu.sCode), "code in UI data: " .. tostring(Has(s.cu.sCode)))
    rawget(global, "__PZ2CoopBridgeState").tLoopIn = {{sKind = "event", tData = {event = "players", self = 0, list = {
      {slot = 0, role = "host", id = "1", name = "Host"}, {slot = 1, role = "viewer", id = c_sGhost, name = "Ghost"},
      {slot = 2, role = "builder", id = "76561197960265730", name = "Ghost 2"}}}}}
    SetStage("cu_players")
  end

  local StepPlayers = function()
    if s.nStageTime < 1.0 then
      return
    end
    local tList, nSelf = Bridge.GetPlayers()
    Record("cu_host_player_list", nSelf == 0 and tList[1] ~= nil and tList[1].sRole == "viewer" and Has(c_sGhost) and
      Has('"role":"viewer"'), "self=" .. tostring(nSelf) .. " slot1=" .. tostring(tList[1] and tList[1].sRole))
    -- Taken back in the same frame, before the park manager would save and send.
    local b = rawget(global, "__PZ2CoopBridgeState")
    local bConnected = b.bPeerConnected
    b.bPeerConnected = true
    Select("resync:" .. c_sGhost)
    local tOne = Bridge.TakeResync() or {}
    Select("resync")
    local tAll = Bridge.TakeResync() or {}
    b.bPeerConnected = bConnected
    Record("cu_resync_one", tOne[1] ~= nil and tOne[2] == nil and tAll[1] ~= nil and tAll[2] ~= nil,
      "one: " .. tostring(tOne[1] ~= nil) .. "/" .. tostring(tOne[2] ~= nil) ..
      " all: " .. tostring(tAll[1] ~= nil) .. "/" .. tostring(tAll[2] ~= nil))
    s.cu.tCmds = {"setrole:" .. c_sGhost .. ":builder", "kick:" .. c_sGhost, "ban:" .. c_sGhost}
    s.cu.nCmd = 1
    Next("cu_refused", s.cu.tCmds[1])
  end

  local StepRefused = function()
    if s.nStageTime < 1.0 then
      return
    end
    local sCmd = string.match(s.cu.tCmds[s.cu.nCmd], "^%a+")
    Record("cu_" .. sCmd .. "_reaches_dll", Bridge.GetSession().sError == "invalid_player",
      "error=" .. tostring(Bridge.GetSession().sError))
    Bridge.GetSession().sError = nil
    s.cu.nCmd = s.cu.nCmd + 1
    if s.cu.tCmds[s.cu.nCmd] ~= nil then
      Next("cu_refused", s.cu.tCmds[s.cu.nCmd])
      return
    end
    for _, t in global.ipairs(Bridge.GetSession().tBans or {}) do
      if t.id == c_sGhost then
        Record("cu_ban_only_players", false, "a player who is not in the room was banned")
      end
    end
    Select("hudcode:" .. (s.cu.bHudCode and "on" or "off"))
    Next("cu_restore", "streamer:" .. (s.cu.bStreamer and "on" or "off"))
  end

  local StepRestore = function()
    if s.nStageTime < 1.5 then
      return
    end
    local t = Bridge.GetSession()
    Record("cu_prefs_restored", t.bStreamer == s.cu.bStreamer and t.bHudCode == s.cu.bHudCode, "")
    SetStage("cleanup")
  end

  return {
    cu_start = StepStart,
    cu_hidden = StepHidden,
    cu_shown = StepShown,
    cu_players = StepPlayers,
    cu_refused = StepRefused,
    cu_restore = StepRestore,
  }
end
