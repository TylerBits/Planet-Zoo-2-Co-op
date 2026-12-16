-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): the Co-op screen's player controls and streamer mode.
-- Solo: hosts a real room and drives the same handler the Esc menu calls; the DLL answers for real. The second player
-- is a made-up entry in the host's list, so an actual kick / ban of a connected guest is not covered.
local global = _G
local api = global.api
local string = global.string
local table = global.table
local type = global.type
local tostring = global.tostring
local rawget = global.rawget
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  s.cu = nil -- per-run state (Register runs once per Autotest.Start)

  local c_sGhost = "76561197960265729" -- never in the room, so the DLL must refuse it

  local c_sClipProbe = "PZ2Coop%20clip%20%E2%9C%93%20%7C%20test"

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
    t.sLatestVersion = nil
    Next("cu_update", "update_check")
  end

  -- Main menu update popup source: version.dll fetches latest.json and answers (a 404 answers "").
  -- The popup itself stays hidden during autotests (latestVersion is not published).
  local StepUpdate = function()
    local t = Bridge.GetSession()
    if t.sLatestVersion == nil and s.nStageTime < 15.0 then
      return
    end
    Record("cu_update_check_answers", t.sLatestVersion ~= nil and not Has('"latestVersion"'),
      "latest=" .. tostring(t.sLatestVersion) .. " local=" .. tostring(Bridge.GetModVersion()) ..
      " published=" .. tostring(Has('"latestVersion"')))
    Next("cu_report", "report_info")
  end

  -- Issue Reporter (BugReporter.js): version.dll answers report_info with log size, newest crash log and recent
  -- Steam screenshots + thumbnails (bug_report.cpp). The submit check uses a too-short title, so the DLL refuses it
  -- before any upload: proves the UI -> Lua -> DLL -> Lua round trip without posting a report.
  local StepReport = function()
    local t = Bridge.GetSession()
    if (t.tReportInfo == nil or not Has('"reportInfo"')) and s.nStageTime < 20.0 then
      return
    end
    local tInfo = t.tReportInfo or {}
    local tShots = type(tInfo.shots) == "table" and tInfo.shots or {}
    local tFirst = tShots[1] or {}
    local bThumbs = #tShots == 0 or (tFirst.w == 64 and type(tFirst.rgb) == "string" and #tFirst.rgb > 1000)
    Record("cu_report_info_answers", t.tReportInfo ~= nil and (tInfo.logsKb or 0) > 0 and Has('"reportInfo"') and bThumbs,
      "logsKb=" .. tostring(tInfo.logsKb) .. " crash=" .. tostring(tInfo.crash) .. " shots=" .. #tShots ..
      " thumb=" .. tostring(tFirst.w) .. "x" .. tostring(tFirst.h) .. " rgb=" .. tostring(tFirst.rgb and #tFirst.rgb))
    Next("cu_report_result", "report_submit:Bug%20Report|ab|x||0|1")
  end

  local StepReportResult = function()
    local t = Bridge.GetSession()
    local tRes = t.tReportResult
    if (tRes == nil or tRes.sending) and s.nStageTime < 10.0 then
      return
    end
    Record("cu_report_submit_refused", tRes ~= nil and tRes.ok == false and tRes.error == "invalid report",
      "ok=" .. tostring(tRes and tRes.ok) .. " error=" .. tostring(tRes and tRes.error))
    s.cu.nClipSeq = (t.tReportClip or {}).seq or 0
    Select("report_clip_set:" .. c_sClipProbe)
    Next("cu_report_clip", "report_clip_get")
  end

  -- Reporter Ctrl+C then Ctrl+V (UI-05): the selection goes to the Windows clipboard through version.dll and comes
  -- back as a report_clip event, percent-encoded UTF-8 (space, multi-byte, '|'). Overwrites the PC's clipboard.
  local StepReportClip = function()
    local t = Bridge.GetSession()
    local tClip = t.tReportClip
    if (tClip == nil or tClip.seq == s.cu.nClipSeq or not Has('"reportClip"')) and s.nStageTime < 10.0 then
      return
    end
    Record("cu_report_clip_roundtrip", tClip ~= nil and tClip.seq ~= s.cu.nClipSeq and tClip.text == c_sClipProbe and
      Has(c_sClipProbe), "text=" .. tostring(tClip and tClip.text) .. " seq=" .. tostring(tClip and tClip.seq))
    Select("report_close")
    Record("cu_report_close_clears", t.tReportInfo == nil and t.tReportResult == nil and t.tReportClip == nil, "")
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
    SetStage("cu_park")
  end

  -- Park open/closed (OpenSync): the host's own toggle is sent once; a builder's packet (fake slot 2) is applied without
  -- bouncing back; a viewer's (slot 1) is refused; a strict guest's own toggle is undone and not sent.
  local c_nParkPoll = 1.5 -- past OpenSync's 1 s poll
  local StepPark = function()
    local park = api.world.GetWorldAPIs().park
    local p = s.cu.tPark
    if p == nil then
      p = {bOpen0 = park:IsParkOpenForGuests() == true, tSent = {}, fnSend = Bridge.SendPacket, sPhase = "cache"}
      s.cu.tPark = p
      Bridge.SendPacket = function(_nType, _sFile, _tData)
        if type(_tData) == "table" and _tData.k == "parkopen" then
          table.insert(p.tSent, tostring(_tData.o))
        end
        return p.fnSend(_nType, _sFile, _tData)
      end
      Bridge.InjectMsgForTest({sKind = "event", tData = {event = "players", self = 0, list = {
        {slot = 0, role = "host", id = "1", name = "Host"}, {slot = 1, role = "viewer", id = c_sGhost, name = "Ghost"},
        {slot = 2, role = "builder", id = "76561197960265730", name = "Ghost 2"}}}})
      p.nAt = s.nStageTime
      return
    end
    local nT = s.nStageTime - p.nAt
    local bOpen = park:IsParkOpenForGuests() == true
    if p.sPhase == "cache" then
      if nT >= c_nParkPoll then
        park:SetParkOpenForGuests(not p.bOpen0)
        p.sPhase, p.nAt = "own", s.nStageTime
      end
    elseif p.sPhase == "own" then
      if #p.tSent == 0 and nT < c_nParkPoll + 1.5 then
        return
      end
      Record("cu_park_open_sent", #p.tSent == 1 and p.tSent[1] == tostring(not p.bOpen0),
        "open " .. tostring(p.bOpen0) .. " -> " .. tostring(bOpen) .. " sent=[" .. table.concat(p.tSent, ",") .. "]")
      p.nSent = #p.tSent
      Bridge.InjectMsgForTest({sKind = "packet", nType = 0x30, nSender = 2, tData = {k = "parkopen", o = p.bOpen0}})
      p.sPhase, p.nAt = "builder", s.nStageTime
    elseif p.sPhase == "builder" then
      if nT < c_nParkPoll + 1.0 then
        return
      end
      Record("cu_park_open_applied", bOpen == p.bOpen0 and #p.tSent == p.nSent,
        "builder sent open=" .. tostring(p.bOpen0) .. " now=" .. tostring(bOpen) .. " sent back=" .. (#p.tSent - p.nSent))
      p.nSent = #p.tSent
      Bridge.InjectMsgForTest({sKind = "packet", nType = 0x30, nSender = 1, tData = {k = "parkopen", o = not p.bOpen0}})
      p.sPhase, p.nAt = "viewer", s.nStageTime
    elseif p.sPhase == "viewer" then
      if nT < c_nParkPoll + 1.0 then
        return
      end
      Record("cu_park_open_viewer_refused", bOpen == p.bOpen0 and #p.tSent == p.nSent,
        "viewer sent open=" .. tostring(not p.bOpen0) .. " now=" .. tostring(bOpen))
      Bridge.SetStrictGuestOverride(true)
      park:SetParkOpenForGuests(not p.bOpen0)
      p.sPhase, p.nAt = "guest", s.nStageTime
    elseif p.sPhase == "guest" then
      if nT < c_nParkPoll + 1.0 then
        return
      end
      Bridge.SetStrictGuestOverride(nil)
      Bridge.SendPacket = p.fnSend
      Record("cu_park_open_guest_readonly", bOpen == p.bOpen0 and #p.tSent == p.nSent,
        "guest toggled to " .. tostring(not p.bOpen0) .. ", now=" .. tostring(bOpen) .. " sent=" .. (#p.tSent - p.nSent))
      park:SetParkOpenForGuests(p.bOpen0)
      Select("hudcode:" .. (s.cu.bHudCode and "on" or "off"))
      Next("cu_restore", "streamer:" .. (s.cu.bStreamer and "on" or "off"))
    end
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
    cu_update = StepUpdate,
    cu_report = StepReport,
    cu_report_result = StepReportResult,
    cu_report_clip = StepReportClip,
    cu_hidden = StepHidden,
    cu_shown = StepShown,
    cu_players = StepPlayers,
    cu_refused = StepRefused,
    cu_park = StepPark,
    cu_restore = StepRestore,
  }
end
