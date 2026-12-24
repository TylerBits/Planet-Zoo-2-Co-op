-- PZ2-Coop Esc-menu integration (co-op screen).
-- 1. Loads our UI overlay (PZ2Coop/UI/PZ2CoopUI.ovl: CoopMenu.js, JoinFriends.js plus patched vanilla menu
--    files; version.dll builds it at start-up from the player's own game files, src/proxy_dll/ui_overlay.cpp) the way GameMain/Main/game.gamescript.lua loads
--    Content0/UI overlays: api.ui2.LoadOverlay -> wait IsOverlayLoaded -> MapResources.
-- 2. Wraps MainHUD.OnPauseMenuUISelect (windows.mainhud.lua): the Esc menu sends
--    PauseMenu_UI_Select("pz2coop_<cmd>[:<arg>]") for our buttons; everything else goes to vanilla.
--    MainHUD binds the method when the HUD is created, so the wrap must be in place before a park loads.
-- 3. Publishes the session as one JSON string in the 'ui' data store (key pz2coopState) for the JS side.
-- 4. Main menu: the Join Friends card (src/ovl_ui/JoinFriends.js) sends PZ2Coop_Select("pz2coop_...") to
--    the Frontend view, where a listener is added next to StartScreenHUD's own (FrontEndUI wrap). A guest
--    who joins from the menu has no park manager, so the host's zoo is loaded here via the start screen.
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local tostring = global.tostring
local tonumber = global.tonumber
local ipairs = global.ipairs
local pairs = global.pairs
local pcall = global.pcall
local rawget = global.rawget
local rawset = global.rawset
local setmetatable = global.setmetatable
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local UI = module(...)

local c_sOverlay = "PZ2CoopUI"
local c_sOverlayPath = "PZ2Coop/UI/PZ2CoopUI"
local c_nPublishInterval = 0.25
local c_nStatusInterval = 2.0 -- while the co-op screen is open
local c_nFriendsInterval = 5.0
local c_nDebounce = 0.3
local c_nBusyTimeout = 20.0 -- no room/lobby/error answer by then: show an error instead of spinning
local c_nMenuLoadTimeout = 15.0 -- host zoo received on StartScreenEnvironment but park load never left the menu (NET-03)

-- The game re-runs module files during boot (package cache resets), so state lives in _G like the
-- bridge's: the overlay is loaded once and the publish cache survives.
local s = rawget(global, "__PZ2CoopUIState")
if s == nil then
  s = {
    sOverlay = "idle", -- idle -> loading -> mapped | failed
    nClock = 0,
    nPublishTimer = 0,
    nStatusTimer = 0,
    nFriendsTimer = 0,
    sPublished = nil,
    bScreenOpen = false,
    bWatching = false, -- main menu Join Friends card is shown (keeps the friends count fresh)
    bBusy = false, -- host/join sent, waiting for the DLL's answer
    nBusySince = 0,
    sLastEvent = nil,
    bAvatarsReset = false, -- first friends request of this Lua state asks the DLL to resend pictures
    tAvatarsPublished = {},
    nLastEventTime = -1,
    sPhase = "idle", -- join progress shown on the co-op screen; nPhaseSince = when it last changed
    nPhaseSince = 0,
  }
  rawset(global, "__PZ2CoopUIState", s)
end

-- ---- overlay -------------------------------------------------------------------------------------
local UpdateOverlay = function()
  if s.sOverlay == "idle" then
    local nUiStatus = Bridge.GetUiOverlayStatus and Bridge.GetUiOverlayStatus() or 1
    if nUiStatus < 0 then
      s.sOverlay = "failed"
      Bridge.Log("ui overlay skipped: version.dll could not build PZ2CoopUI.ovl (co-op menus disabled)")
      return
    elseif nUiStatus == 0 then
      return
    end
    local bOk, sError = pcall(api.ui2.LoadOverlay, c_sOverlay, c_sOverlayPath)
    s.sOverlay = bOk and "loading" or "failed"
    Bridge.Log("ui overlay LoadOverlay " .. c_sOverlayPath .. ": " .. (bOk and "requested" or tostring(sError)))
  end
  if s.sOverlay == "loading" then
    local bOk, bLoaded = pcall(api.ui2.IsOverlayLoaded, c_sOverlay)
    if not bOk then
      s.sOverlay = "failed"
      Bridge.Log("ui overlay IsOverlayLoaded error: " .. tostring(bLoaded))
    elseif bLoaded then
      local bMapped, sError = pcall(api.ui2.MapResources, c_sOverlay)
      s.sOverlay = bMapped and "mapped" or "failed"
      local bLateMenu = bMapped and Bridge.IsStartScreenActive and Bridge.IsStartScreenActive()
      Bridge.Log("ui overlay MapResources: " .. (bMapped and "ok" or tostring(sError)) ..
        (bLateMenu and " (WARNING: StartScreenEnvironment already active)" or ""))
    end
  end
end

-- Vanilla GameScript.OnPrepareToShutdown unmaps and unloads every overlay it loaded before the game exits
-- (game.gamescript.lua); ours was left loaded, and the exit then ended in abort() (crash reporter on quit, NET-02).
-- Runs inside that shutdown coroutine, so it may yield. Bounded waits: a stuck overlay must not block quitting.
UI.ReleaseOverlay = function()
  local sWas = s.sOverlay
  if sWas ~= "mapped" and sWas ~= "loading" then
    return
  end
  s.sOverlay = "released"
  local WaitFor = function(_fnDone)
    for _ = 1, 600 do
      local bOk, bDone = pcall(_fnDone, c_sOverlay)
      if not bOk or bDone then
        return
      end
      global.coroutine.yield()
    end
  end
  if sWas == "loading" then
    WaitFor(api.ui2.IsOverlayLoaded)
  else
    pcall(api.ui2.UnmapResources, c_sOverlay)
    WaitFor(api.ui2.AreResourcesUnmapped)
  end
  local bOk, sError = pcall(api.ui2.UnloadOverlay, c_sOverlay)
  Bridge.Log("ui overlay released for shutdown (" .. sWas .. "): " .. (bOk and "ok" or tostring(sError)))
  Bridge.Flush(true)
end

-- ---- commands from the co-op screen --------------------------------------------------------------
local RequestFriends = function()
  if s.bAvatarsReset then
    Bridge.SendCommand("friends")
  else
    s.bAvatarsReset = true
    Bridge.SendCommand("friends", {reset = "1"})
  end
end

-- Loaded on first use: the presence module belongs to the park, this one runs from boot.
local GetPresence = function()
  local bOk, Presence = pcall(require, "PZ2Coop.Presence")
  return bOk and type(Presence) == "table" and Presence or nil
end

local GetActions = function()
  local bOk, Actions = pcall(require, "PZ2Coop.Actions")
  return bOk and type(Actions) == "table" and Actions or nil
end

local GetVehicles = function()
  local bOk, Vehicles = pcall(require, "PZ2Coop.Vehicles")
  return bOk and type(Vehicles) == "table" and Vehicles or nil
end

local GetSaveGuard = function()
  local bOk, SaveGuard = pcall(require, "PZ2Coop.SaveGuard")
  return bOk and type(SaveGuard) == "table" and SaveGuard or nil
end

local RequestRefresh = function(_bFriends)
  Bridge.SendCommand("status")
  if _bFriends then
    RequestFriends()
  end
end

-- Joining is offered in a synced park (Sandbox/Challenge) and on the main menu; never in Franchise.
local CanJoin = function()
  return Bridge.GetRole() == "none" and (Bridge.IsSyncedPark() or Bridge.IsStartScreenActive())
end

local StartJoin = function(_tArgs)
  s.tLastJoin = _tArgs
  if s.tRejoin ~= nil and s.tRejoin.tArgs ~= _tArgs then
    s.tRejoin = nil -- the player chose another room
  end
  s.bBusy = true
  s.nBusySince = s.nClock
  Bridge.GetSession().sError = nil
  Bridge.SendCommand("join", _tArgs)
end

-- ---- automatic reconnect ---------------------------------------------------------------------------------------
-- A guest whose connection drops goes back to the main menu (Managers.PZ2CoopManager); from there the same room is tried
-- again for c_nRejoinFor s. The host sends its zoo as for any join. Never after a kick, ban, version mismatch, a full or
-- closed room, or the player's own Leave / Cancel.
local c_nRejoinFor = 120.0
local c_nRejoinWait, c_nRejoinWaitMax = 3.0, 15.0
local c_tRejoinStop = {kicked = true, banned = true, host_left = true, version_mismatch = true, session_full = true,
  invalid_room_code = true}

local StopRejoin = function()
  s.tRejoin, s.tLiveJoin = nil, nil
end

local TickRejoin = function(_nDt)
  local tSession = Bridge.GetSession()
  local sRole = Bridge.GetRole()
  if sRole == "host" then
    StopRejoin()
  elseif sRole == "client" and Bridge.IsPeerConnected() then
    if s.tRejoin ~= nil then
      Bridge.Log("reconnect: back in the room")
    end
    s.tRejoin, s.tLiveJoin = nil, s.tLastJoin
  end
  if sRole ~= "none" then
    return
  end
  local sWhy = tSession.sDisconnectReason or tSession.sError
  if s.tLiveJoin ~= nil and sWhy ~= nil then
    if sWhy == "connection_lost" then
      s.tRejoin = {tArgs = s.tLiveJoin, nLeft = c_nRejoinFor, nWait = c_nRejoinWait, nIn = c_nRejoinWait}
      Bridge.Log("reconnect: connection lost, trying the same room for " .. c_nRejoinFor .. " s")
    end
    s.tLiveJoin = nil
  end
  local t = s.tRejoin
  if t == nil or not Bridge.IsStartScreenActive() then
    return
  end
  local sError = tSession.sError
  t.nLeft = t.nLeft - _nDt
  if c_tRejoinStop[sError] or t.nLeft <= 0 then
    s.tRejoin = nil
    Bridge.Log("reconnect: given up (" .. (c_tRejoinStop[sError] and sError or "time is up") .. ")")
    if Bridge.SetDisconnectReason ~= nil then
      Bridge.SetDisconnectReason(c_tRejoinStop[sError] and sError or "connection_lost")
    end
    return
  end
  if tSession.bPending == true then
    return
  end
  t.nIn = t.nIn - _nDt
  if t.nIn <= 0 then
    t.nWait = math.min(t.nWait * 2, c_nRejoinWaitMax)
    t.nIn = t.nWait
    Bridge.Log(string.format("reconnect: joining again, %d s left", math.floor(t.nLeft)))
    StartJoin(t.tArgs)
  end
end

local SendForPlayer = function(_sCmd, _sId)
  if string.match(_sId or "", "^%d+$") then
    Bridge.GetSession().sError = nil
    Bridge.SendCommand(_sCmd, {id = _sId})
  end
end

-- Validated QOL settings (persisted by the DLL in coop_prefs.txt).
local c_tEnumOptions = {
  cam_view = {last = true, first = true, third = true},
  cam_shoulder = {right = true, center = true, left = true},
  name_tags = {always = true, onfoot = true, off = true},
  hud_ping = {off = true, warn = true, always = true},
  notifications = {all = true, important = true, off = true},
  default_privacy = {friends = true, public = true},
  default_role = {friends_builder = true, all_builder = true, all_viewer = true},
  speed_control = {everyone = true, builders = true, host = true},
  sky_control = {everyone = true, builders = true, host = true},
}
local c_tBoolOptions = {
  veh_free_roam = true,
  veh_auto_gates = true,
  sprint_fov = true,
  mob_sync = true,
  host_hide_tags = true,
  guest_drive = true,
}
local c_tVisitorCaps = {[0] = true, [50] = true, [100] = true, [200] = true}

local ApplySetting = function(_sArg)
  local sKey, sVal = string.match(_sArg or "", "^([%w_]+)=([%w_]+)$")
  if sKey == nil or sVal == nil then
    return
  end
  local tPrefs = Bridge.GetPrefs and Bridge.GetPrefs()
  if tPrefs == nil then
    return
  end
  local sWire = nil
  if c_tBoolOptions[sKey] then
    if sVal == "on" or sVal == "1" or sVal == "true" then
      tPrefs[sKey] = true
      sWire = "1"
    elseif sVal == "off" or sVal == "0" or sVal == "false" then
      tPrefs[sKey] = false
      sWire = "0"
    end
  elseif c_tEnumOptions[sKey] ~= nil then
    if c_tEnumOptions[sKey][sVal] then
      tPrefs[sKey] = sVal
      sWire = sVal
    end
  elseif sKey == "veh_speed" or sKey == "walk_speed" then
    local n = tonumber(sVal)
    if n ~= nil and n == n and n ~= math.huge and n ~= -math.huge then
      n = math.max(50, math.min(250, math.floor(n / 5 + 0.5) * 5))
      tPrefs[sKey] = n
      sWire = tostring(n)
    end
  elseif sKey == "step_height" then
    local n = tonumber(sVal)
    if n ~= nil and n == n and n ~= math.huge and n ~= -math.huge then
      n = math.max(20, math.min(100, math.floor(n + 0.5)))
      tPrefs[sKey] = n
      sWire = tostring(n)
    end
  elseif sKey == "jump_gravity" then
    local n = tonumber(sVal)
    if n ~= nil and n == n and n ~= math.huge and n ~= -math.huge then
      n = math.max(25, math.min(200, math.floor(n / 5 + 0.5) * 5))
      tPrefs[sKey] = n
      sWire = tostring(n)
    end
  elseif sKey == "visitor_cap" then
    local n = tonumber(sVal)
    if n ~= nil and c_tVisitorCaps[n] then
      tPrefs[sKey] = n
      sWire = tostring(n)
    end
  end
  if sWire ~= nil then
    Bridge.SendCommand("prefs", {[sKey] = sWire})
    if sKey == "veh_free_roam" then
      local Vehicles = GetVehicles()
      if Vehicles ~= nil and Vehicles.SyncFreeRoamSetting ~= nil then
        Vehicles.SyncFreeRoamSetting()
      end
    elseif sKey == "veh_speed" then
      local Vehicles = GetVehicles()
      if Vehicles ~= nil and Vehicles.SyncSpeedSetting ~= nil then
        Vehicles.SyncSpeedSetting()
      end
    end
  end
end

-- Kept by the DLL across game starts; also set here at once so the room code never shows for another moment.
local SetPref = function(_sKey, _sField, _sArg)
  if _sArg == "on" or _sArg == "off" then
    Bridge.GetSession()[_sField] = _sArg == "on"
    Bridge.SendCommand("prefs", {[_sKey] = _sArg == "on" and "1" or "0"})
  end
end

-- Arguments come from the UI's text box, so each is checked before it reaches the DLL.
local c_tCommands = {
  open = function()
    s.bScreenOpen = true
    s.nStatusTimer = c_nStatusInterval
    s.nFriendsTimer = c_nFriendsInterval
    RequestRefresh(true)
  end,
  close = function()
    s.bScreenOpen = false
  end,
  refresh = function()
    RequestRefresh(true)
  end,
  host = function()
    if Bridge.IsSyncedPark() and Bridge.GetRole() == "none" then
      s.bBusy = true
      s.nBusySince = s.nClock
      Bridge.GetSession().sError = nil
      Bridge.SendCommand("host")
    end
  end,
  join = function(_sArg)
    local sCode = string.match(_sArg or "", "^%s*([%w%-]+)%s*$")
    if sCode == nil or #sCode > 12 then
      Bridge.GetSession().sError = "invalid_room_code"
      return
    end
    if CanJoin() then
      StartJoin({code = sCode})
    end
  end,
  joinlobby = function(_sArg)
    if string.match(_sArg or "", "^%d+$") and CanJoin() then
      StartJoin({lobby = _sArg})
    end
  end,
  -- Main menu card mounted/unmounted: poll friends so its "N Online" pill stays current.
  watch = function(_sArg)
    s.bWatching = _sArg == "on"
    if s.bWatching then
      s.nFriendsTimer = 0
    end
  end,
  leave = function()
    StopRejoin()
    s.bBusy = false
    Bridge.SendCommand("leave")
  end,
  invite = function(_sArg)
    if string.match(_sArg or "", "^%d+$") then
      Bridge.SendCommand("invite", {id = _sArg})
    end
  end,
  privacy = function(_sArg)
    if _sArg == "friends" or _sArg == "public" then
      Bridge.SendCommand("privacy", {type = _sArg})
    end
  end,
  -- Solo test mode, offered only in dev builds while hosting with nobody connected.
  loopback = function(_sArg)
    local bMetaOk, tMeta = pcall(require, "PZ2Coop.Build_Meta")
    if bMetaOk and type(tMeta) == "table" and tMeta.IS_DEV == false then
      return
    end
    if _sArg == "on" and Bridge.GetRole() == "host" and not Bridge.IsPeerConnected() then
      Bridge.SetLoopback(true)
    elseif _sArg == "off" then
      Bridge.SetLoopback(false)
    end
  end,
  testjoin = function()
    local bMetaOk, tMeta = pcall(require, "PZ2Coop.Build_Meta")
    if bMetaOk and type(tMeta) == "table" and tMeta.IS_DEV == false then
      return
    end
    if Bridge.IsLoopback() then
      Bridge.RequestTestJoin()
    end
  end,
  -- Walking together & camera jump (pz2coop.presence.lua).
  gotofriend = function(_sArg)
    local Presence = GetPresence()
    if Presence ~= nil then
      Presence.RequestGoToFriend(tonumber(_sArg))
    end
  end,
  viewfriend = function(_sArg)
    local Presence = GetPresence()
    if Presence ~= nil and Presence.RequestViewFriend ~= nil then
      Presence.RequestViewFriend(tonumber(_sArg))
    end
  end,
  returnentrance = function()
    local Presence = GetPresence()
    if Presence ~= nil and Presence.TeleportToEntrance ~= nil then
      Presence.TeleportToEntrance()
    end
  end,
  movefriend = function(_sArg)
    local Presence = GetPresence()
    if Presence ~= nil and Presence.StartDragGuest ~= nil then
      Presence.StartDragGuest(tonumber(_sArg))
    end
  end,
  -- A Steam ID, or nothing for every guest.
  resync = function(_sArg)
    if _sArg == "" or string.match(_sArg or "", "^%d+$") then
      Bridge.RequestResync(_sArg ~= "" and _sArg or nil)
    end
  end,
  -- Guest: ask the host for a fresh snapshot (the host throttles it to once per 5 s).
  requestresync = function()
    Bridge.RequestHostResync()
  end,
  -- Host only (the DLL checks): players are named by Steam ID, a slot may change owner while a dialog is open.
  setrole = function(_sArg)
    local sId, sRole = string.match(_sArg or "", "^(%d+):(%a+)$")
    if sRole == "builder" or sRole == "viewer" then
      Bridge.SendCommand("set_role", {id = sId, role = sRole})
    end
  end,
  kick = function(_sArg)
    SendForPlayer("kick", _sArg)
  end,
  ban = function(_sArg)
    SendForPlayer("ban", _sArg)
  end,
  unban = function(_sArg)
    SendForPlayer("unban", _sArg)
  end,
  streamer = function(_sArg)
    SetPref("streamer", "bStreamer", _sArg)
  end,
  hudcode = function(_sArg)
    SetPref("hud_code", "bHudCode", _sArg)
  end,
  setting = function(_sArg)
    ApplySetting(_sArg)
  end,
  resetprefs = function()
    if Bridge.ResetPrefsLocal ~= nil then
      Bridge.ResetPrefsLocal()
    end
    Bridge.SendCommand("prefs", {reset = "1"})
    local Vehicles = GetVehicles()
    if Vehicles ~= nil and Vehicles.SyncFreeRoamSetting ~= nil then
      Vehicles.SyncFreeRoamSetting()
    end
    if Vehicles ~= nil and Vehicles.SyncSpeedSetting ~= nil then
      Vehicles.SyncSpeedSetting()
    end
  end,
  -- Main menu update popup (JoinFriends.js): version.dll fetches once per game run and answers each ask.
  update_check = function()
    Bridge.SendCommand("update_check")
  end,
  open_update = function()
    Bridge.SendCommand("open_update")
  end,
  -- User-initiated bug/crash report helper (opens local logs folder, copies scrubbed summary, opens GitHub issue).
  report_bug = function()
    Bridge.SendCommand("report_bug")
  end,
  -- In-game Issue Reporter (BugReporter.js): version.dll lists screenshots / uploads the report on worker threads
  -- (bug_report.cpp) and answers with report_info / report_result events (pz2coop.bridge.lua).
  report_info = function()
    local tSession = Bridge.GetSession()
    tSession.tReportInfo = nil
    tSession.tReportResult = nil
    -- Taken when the reporter opens: the game still looks the way the player wants to report it.
    pcall(function() require("PZ2Coop.SelfCheck").Snapshot("bug report") end)
    Bridge.SendCommand("report_info")
  end,
  -- Arg: encodeURIComponent'd "category|title|description|shot,shot|crash|logs" (no quotes or
  -- backslashes survive it).
  report_submit = function(_sArg)
    if type(_sArg) ~= "string" or #_sArg > 60000 or string.find(_sArg, "[\"\\]") ~= nil then
      return
    end
    local tSession = Bridge.GetSession()
    tSession.tReportResult = {sending = true}
    Bridge.SendCommand("report_submit", {data = _sArg})
  end,
  report_close = function()
    local tSession = Bridge.GetSession()
    tSession.tReportInfo = nil
    tSession.tReportResult = nil
    tSession.tReportClip = nil
  end,
  -- Issue Reporter Ctrl+C/X (UI-05): the game's web view has no clipboard; version.dll writes the Windows one.
  -- Arg: encodeURIComponent'd selection (no quotes or backslashes survive it). Logs the size only, never the text.
  report_clip_set = function(_sArg)
    if type(_sArg) ~= "string" or _sArg == "" or #_sArg > 30000 or string.find(_sArg, "[\"\\]") ~= nil then
      return
    end
    Bridge.Log("reporter: clipboard copy " .. #_sArg .. " bytes")
    Bridge.SendCommand("report_clip_set", {text = _sArg})
  end,
  -- Ctrl+V: version.dll answers with a report_clip event (pz2coop.bridge.lua) -> pz2coopState.reportClip.
  report_clip_get = function()
    Bridge.Log("reporter: clipboard paste asked")
    Bridge.SendCommand("report_clip_get")
  end,
  report_reset = function()
    Bridge.GetSession().tReportResult = nil
  end,
  report_screenshot = function()
    Bridge.SendCommand("report_screenshot")
  end,
  report_open = function()
    Bridge.SendCommand("report_open")
  end,
  report_copy = function()
    Bridge.SendCommand("report_copy")
  end,
  dismiss_crash = function(_sArg)
    local tSession = Bridge.GetSession()
    local sFile = (type(_sArg) == "string" and _sArg ~= "") and _sArg or tSession.sRecentCrash
    tSession.sRecentCrash = nil
    tSession.sRecentCrashSummary = nil
    if type(sFile) == "string" and string.match(sFile, "^crash_[%d_]+%.log$") ~= nil then
      Bridge.SendCommand("dismiss_crash", {file = sFile})
    end
  end,
  copy = function()
    local sCode = Bridge.GetSession().sCode
    if sCode ~= nil then
      Bridge.SendCommand("clipboard", {text = sCode})
    end
  end,
  dismiss_disconnect = function()
    if Bridge.ClearDisconnectReason ~= nil then
      Bridge.ClearDisconnectReason()
    end
  end,
  -- Radial Emote & Prop Wheel (pz2coop.actions.lua).
  emote = function(_sArg)
    local Actions = GetActions()
    if Actions ~= nil and type(_sArg) == "string" and _sArg ~= "" then
      Actions.PlayEmote(_sArg)
    end
  end,
  emotepage = function(_sArg)
    local Actions = GetActions()
    if Actions ~= nil then
      Actions.SetWheelPage(_sArg)
    end
  end,
  emoteclose = function()
    local Actions = GetActions()
    if Actions ~= nil then
      Actions.SetWheelOpen(false)
    end
  end,
  -- Research Vehicle recall command from the Co-op Esc menu (pz2coop.vehicles.lua).
  vrecall = function(_sArg)
    local Vehicles = GetVehicles()
    if Vehicles ~= nil and Vehicles.QueueUICommand ~= nil then
      Vehicles.QueueUICommand("vrecall", _sArg)
    end
  end,
}

local OnSelect = function(_sEvent)
  -- One click can reach Lua twice (double click, gamepad repeat): identical events within 0.3 s are one.
  if _sEvent == s.sLastEvent and s.nClock - s.nLastEventTime < c_nDebounce then
    return
  end
  s.sLastEvent = _sEvent
  s.nLastEventTime = s.nClock
  local sCmd, sArg = string.match(_sEvent, "^pz2coop_([%a_]+):?(.*)$")
  local fnCommand = sCmd and c_tCommands[sCmd]
  if fnCommand == nil then
    Bridge.Log("pause menu: unknown co-op command " .. _sEvent)
    return
  end
  if sCmd ~= "open" and sCmd ~= "close" and sCmd ~= "refresh" and sCmd ~= "watch" then
    Bridge.Log("co-op command " .. sCmd)
  end
  fnCommand(sArg)
  s.nPublishTimer = 0
end

-- Re-checked every frame, like the environment hook, in case the game reloads the module.
local InstallMenuHook = function()
  local bOk, MainHUD = pcall(require, "Windows.MainHUD")
  if not bOk or type(MainHUD) ~= "table" or rawget(MainHUD, "__PZ2CoopOriginalSelect") ~= nil then
    return
  end
  local fnOriginal = MainHUD.OnPauseMenuUISelect
  if fnOriginal == nil then
    return
  end
  rawset(MainHUD, "__PZ2CoopOriginalSelect", fnOriginal)
  MainHUD.OnPauseMenuUISelect = function(self, _sEvent, ...)
    if type(_sEvent) == "string" and string.sub(_sEvent, 1, 8) == "pz2coop_" then
      local bHandled, sError = pcall(OnSelect, _sEvent)
      if not bHandled then
        Bridge.Log("co-op command error: " .. tostring(sError))
      end
      return
    end
    return fnOriginal(self, _sEvent, ...)
  end
  Bridge.Log("pause menu hook installed")
end

-- Main menu: StartScreenHUD registers its Frontend view listeners through FrontEndUI.AddListener_* calls
-- (startscreen.shared.startscreenhud.lua), so wrapping one of them hands us each new Frontend view.
-- The listener lives as long as that view (ViewWrapper.Shutdown drops it).
local InstallFrontendHook = function()
  local bOk, FrontEndUI = pcall(require, "UI.Controllers.FrontEndUI")
  if not bOk or type(FrontEndUI) ~= "table" or rawget(FrontEndUI, "__PZ2CoopOriginalResume") ~= nil then
    return
  end
  local fnOriginal = FrontEndUI.AddListener_Frontend_Resume
  if fnOriginal == nil then
    return
  end
  rawset(FrontEndUI, "__PZ2CoopOriginalResume", fnOriginal)
  FrontEndUI.AddListener_Frontend_Resume = function(self, ...)
    -- A non-nil callback argument comes back first, so the event string is always the 2nd value.
    local bAdded, sError = pcall(self.AddEventListener, self, "PZ2Coop_Select", 1, function(_, _sEvent)
      if type(_sEvent) == "string" and string.sub(_sEvent, 1, 8) == "pz2coop_" then
        local bHandled, sCmdError = pcall(OnSelect, _sEvent)
        if not bHandled then
          Bridge.Log("co-op command error: " .. tostring(sCmdError))
        end
      end
    end, s)
    s.bMenuListenerAdded = bAdded == true
    Bridge.Log("main menu co-op listener: " .. (bAdded and "added" or tostring(sError)))
    -- The Join Friends card mounts before this listener exists, so its own update_check is lost on first boot.
    Bridge.SendCommand("update_check")
    return fnOriginal(self, ...)
  end
  Bridge.Log("main menu hook installed")
end

-- Guest joined from the main menu: load the host's zoo in the host's reported game mode & scenario settings.
local LoadFromMenu = function(_sFile)
  local tEnvironment = Bridge.GetStartScreenEnvironment()
  if tEnvironment == nil then
    Bridge.Log("menu join: host zoo arrived but the start screen is gone, aborting load of " .. tostring(_sFile))
    Bridge.GetSession().sError = "zoo_transfer_failed"
    Bridge.SendCommand("leave")
    return false
  end
  local sMode = Bridge.GetHostGameMode and Bridge.GetHostGameMode() or "Sandbox"
  local sScenario = Bridge.GetHostScenarioCode and Bridge.GetHostScenarioCode() or nil
  local sDiff = Bridge.GetHostDifficulty and Bridge.GetHostDifficulty() or nil
  local bWild = Bridge.GetHostIsWildArea and Bridge.GetHostIsWildArea() == true or false
  if Bridge.SetGuestWorld ~= nil then
    Bridge.SetGuestWorld(true)
  end
  local SaveGuard = GetSaveGuard()
  if SaveGuard ~= nil then
    SaveGuard.Install()
    SaveGuard.SyncAutosaveState()
  end
  local tGameEnv = (api.game ~= nil and api.game.GetEnvironment ~= nil and api.game.GetEnvironment()) or tEnvironment
  local bOk, bLoaded, sError = pcall(function()
    local nextWorld = tGameEnv:RequireInterface("Interfaces.INextWorldDataManager")
    nextWorld:SetIsWildArea(bWild)
    nextWorld:SetGameMode(sMode)
    if nextWorld.SetScenarioCode ~= nil then
      nextWorld:SetScenarioCode(sScenario) -- explicitly clears stale scenario code (nil) for Sandbox
    end
    if sScenario == nil and nextWorld.SetIsCareerExport ~= nil then
      nextWorld:SetIsCareerExport(false)
    end
    if sDiff ~= nil and nextWorld.SetGameDifficulty ~= nil then
      nextWorld:SetGameDifficulty(sDiff)
    end
    return tGameEnv:RequireInterface("Interfaces.IParkLoadSaveManager"):RequestLoadParkFromFile(_sFile)
  end)
  Bridge.Log("menu join: loading host zoo (" .. sMode ..
    (sScenario and (" scenario=" .. sScenario) or "") ..
    (sDiff and (" diff=" .. sDiff) or "") ..
    " wild=" .. tostring(bWild) .. ") " .. tostring(_sFile) .. ": ok=" .. tostring(bOk) .. " loaded=" ..
    tostring(bLoaded) .. " err=" .. tostring(sError))
  if not bOk or bLoaded == false then
    Bridge.GetSession().sError = "zoo_transfer_failed"
    Bridge.SendCommand("leave")
    return false
  end
  return true
end

-- ---- state for the JS side -----------------------------------------------------------------------
-- Which step of a session the player is waiting on, so the screen can show it with a running timer.
local JoinPhase = function(_tSession, _sRole, _bBusy)
  local tZoo = _tSession.tZoo
  if _sRole == "client" then
    local bTransfer = Bridge.IsTransferring ~= nil and Bridge.IsTransferring() or false
    local bResyncReq = Bridge.IsGuestResyncPending ~= nil and Bridge.IsGuestResyncPending() or false
    local bLoading = Bridge.IsLoading ~= nil and Bridge.IsLoading() or false
    if not Bridge.IsPeerConnected() then
      return "joining"
    elseif tZoo ~= nil and not tZoo.bReceived then
      return "download"
    elseif bTransfer or bResyncReq or tZoo == nil then
      return "waitzoo"
    elseif (Bridge.IsStartScreenActive and Bridge.IsStartScreenActive()) or bLoading then
      return "loading"
    end
    return "joined"
  end
  return _bBusy and "connecting" or _sRole
end

local c_tWaitPhases = {connecting = true, joining = true, waitzoo = true, download = true, loading = true}

-- Everybody in the room by slot, the host first.
local BuildPlayers = function(_Presence)
  local tOut = setmetatable({}, api.json.GetArrayMetatable())
  local tPlayers, nSelf = Bridge.GetPlayers()
  for nSlot = 0, 31 do
    local t = tPlayers[nSlot]
    if t ~= nil then
      local tJoin = nSelf == 0 and Bridge.GetHostJoinStage ~= nil and Bridge.GetHostJoinStage(nSlot) or nil
      table.insert(tOut, {slot = nSlot, id = t.sId, name = t.sName, role = t.sRole, me = nSlot == nSelf,
        repair = nSelf == 0 and Bridge.NeedsRepair ~= nil and Bridge.NeedsRepair(nSlot) or nil,
        pose = nSlot ~= nSelf and _Presence ~= nil and _Presence.HasFriend(nSlot) or nil,
        walking = nSlot ~= nSelf and _Presence ~= nil and _Presence.IsFriendWalking ~= nil and _Presence.IsFriendWalking(nSlot) or nil,
        joinStage = tJoin and tJoin.sStage or nil,
        joinPct = tJoin and tJoin.nPct or nil,
        joinSecs = tJoin and math.floor(tJoin.nAge or 0) or nil})
    end
  end
  return tOut
end

-- "Ann, Bob": whose edits this host lacks, or nil.
local HostMissingText = function()
  local tNames, tSeen = {}, {}
  for _, t in ipairs(Bridge.GetHostMissing()) do
    if not tSeen[t.sName] then
      tSeen[t.sName] = true
      table.insert(tNames, t.sName)
    end
  end
  return #tNames > 0 and global.table.concat(tNames, ", ") or nil
end

local BuildBans = function(_tSession)
  local tOut = setmetatable({}, api.json.GetArrayMetatable())
  for _, t in ipairs(_tSession.tBans or {}) do
    table.insert(tOut, {id = tostring(t.id), name = tostring(t.name)})
  end
  return tOut
end

local BuildState = function()
  local tSession = Bridge.GetSession()
  local sRole = Bridge.GetRole()
  if sRole ~= "none" or tSession.sError ~= nil then
    s.bBusy = false -- the DLL answered (room/lobby or an error)
  elseif s.bBusy and s.nClock - s.nBusySince > c_nBusyTimeout then
    s.bBusy = false
    tSession.sError = "no_response"
    Bridge.Log("co-op: no answer from version.dll within " .. c_nBusyTimeout .. " s")
  end
  local tFriends = setmetatable({}, api.json.GetArrayMetatable())
  for _, tFriend in ipairs(tSession.tFriends or {}) do
    table.insert(tFriends, {
      id = tostring(tFriend.id),
      name = tostring(tFriend.name),
      playing = tFriend.playing == true,
      lobby = tFriend.lobby ~= "" and tFriend.lobby or nil,
      invited = tSession.tInvited[tostring(tFriend.id)] == true,
    })
  end
  local bBusy = s.bBusy or tSession.bPending == true or s.tRejoin ~= nil
  local sPhase = JoinPhase(tSession, sRole, bBusy)
  if sPhase ~= s.sPhase then
    s.sPhase = sPhase
    s.nPhaseSince = s.nClock
    s.bMenuLoadTimedOut = false
    Bridge.Log("co-op phase: " .. sPhase)
  elseif sPhase == "loading" and Bridge.IsStartScreenActive and Bridge.IsStartScreenActive() and
      not s.bMenuLoadTimedOut and s.nClock - s.nPhaseSince > c_nMenuLoadTimeout then
    s.bMenuLoadTimedOut = true
    tSession.sError = "zoo_load_failed"
    Bridge.Log("menu join: host zoo did not start loading within " .. c_nMenuLoadTimeout .. " s, leaving session")
    Bridge.SendCommand("leave")
  end
  local tZoo = tSession.tZoo
  local Presence = GetPresence()
  local Vehicles = GetVehicles()
  -- Streamer mode: a hidden room code never reaches the UI (Copy reads it from the session).
  local bStreamer = tSession.bStreamer == true
  local bShowCode = not bStreamer or tSession.bHudCode == true
  return {
    players = BuildPlayers(Presence),
    maxPlayers = tSession.nMaxPlayers,
    maxBuilders = tSession.nMaxBuilders,
    hostMissing = sRole == "host" and Bridge.GetHostMissing ~= nil and HostMissingText() or nil,
    hostJoin = sRole == "host" and Bridge.GetActiveHostJoin ~= nil and Bridge.GetActiveHostJoin() or nil,
    disconnectReason = s.tRejoin == nil and tSession.sDisconnectReason or nil,
    bans = s.bScreenOpen and BuildBans(tSession) or nil,
    streamer = bStreamer,
    hudCode = tSession.bHudCode == true,
    prefs = Bridge.GetPrefs and Bridge.GetPrefs() or nil,
    hasCode = tSession.sCode ~= nil,
    friendPose = Presence ~= nil and Presence.HasFriend() or nil,
    hasVehicle = Vehicles ~= nil and Vehicles.HasVehicle ~= nil and Vehicles.HasVehicle() or nil,
    allowed = Bridge.IsSyncedPark(),
    canJoin = CanJoin(),
    role = sRole,
    guestWorld = Bridge.IsGuestWorld and Bridge.IsGuestWorld() or (sRole == "client"),
    connected = Bridge.IsPeerConnected(),
    busy = bBusy,
    phase = sPhase,
    -- Only while waiting: a ticking value republishes the JSON every second.
    phaseSecs = c_tWaitPhases[sPhase] and math.floor(s.nClock - s.nPhaseSince) or nil,
    zooGot = tZoo and tZoo.nGot,
    zooTotal = tZoo and tZoo.nTotal,
    zooBytes = tZoo and tZoo.nBytes,
    code = bShowCode and tSession.sCode or nil,
    privacy = tSession.sPrivacy,
    self = tSession.sSelf,
    selfId = tSession.sSelfId,
    partnerId = tSession.sPartnerId,
    avatars = s.tAvatarsPublished,
    partner = tSession.sPartner,
    ping = tSession.nPing,
    weakLink = tSession.bWeakLink == true or nil,
    rejoining = s.tRejoin ~= nil or nil,
    error = s.tRejoin == nil and tSession.sError or nil,
    version = Bridge.GetModVersion and Bridge.GetModVersion() or nil,
    versionMismatch = Bridge.GetVersionMismatch and Bridge.GetVersionMismatch() or nil,
    -- Hidden during autotests so popups never cover a scripted run.
    latestVersion = rawget(global, "__PZ2CoopAutotestState") == nil and tSession.sLatestVersion or nil,
    recentCrash = rawget(global, "__PZ2CoopAutotestState") == nil and tSession.sRecentCrash or nil,
    recentCrashSummary = rawget(global, "__PZ2CoopAutotestState") == nil and tSession.sRecentCrashSummary or nil,
    reportInfo = tSession.tReportInfo,
    reportResult = tSession.tReportResult,
    reportClip = tSession.tReportClip,
    friendsAvailable = tSession.bFriendsAvailable,
    friends = tFriends,
    dev = (function()
      local bMetaOk, tMeta = pcall(require, "PZ2Coop.Build_Meta")
      return not (bMetaOk and type(tMeta) == "table" and tMeta.IS_DEV == false)
    end)(),
    loopback = (function()
      local bMetaOk, tMeta = pcall(require, "PZ2Coop.Build_Meta")
      if bMetaOk and type(tMeta) == "table" and tMeta.IS_DEV == false then
        return false
      end
      return Bridge.IsLoopback()
    end)(),
  }
end

-- Pictures go to their own data-store keys (pz2coopAv_<steamid> = "<size>:<base64 RGB>"), once each,
-- so the frequently republished state JSON stays small.
local PublishAvatars = function(_context)
  for sId, tAvatar in pairs(Bridge.GetSession().tAvatars) do
    if not s.tAvatarsPublished[sId] then
      api.ui2.SetDataStoreElement(_context, "pz2coopAv_" .. sId, tostring(tAvatar.nSize) .. ":" .. tAvatar.sRgb)
      s.tAvatarsPublished[sId] = true
    end
  end
end

local PublishEmoteWheel = function()
  local Actions = GetActions()
  if Actions == nil or not Actions.ConsumeWheelDirty() then
    return
  end
  local bOk, sJson = api.json.Stringify(Actions.GetWheelState())
  if not bOk or sJson == s.sEmotePublished then
    return
  end
  local bSet = pcall(function()
    api.ui2.SetDataStoreElement(api.ui2.GetDataStoreContext("ui"), "pz2coopEmoteWheel", sJson)
  end)
  if bSet then
    s.sEmotePublished = sJson
  end
end

local Publish = function()
  pcall(function()
    PublishAvatars(api.ui2.GetDataStoreContext("ui"))
  end)
  pcall(PublishEmoteWheel)
  local bOk, sJson = api.json.Stringify(BuildState())
  if not bOk or sJson == s.sPublished then
    return
  end
  local bSet, sError = pcall(function()
    api.ui2.SetDataStoreElement(api.ui2.GetDataStoreContext("ui"), "pz2coopState", sJson)
  end)
  if bSet then
    s.sPublished = sJson
  elseif s.sPublished ~= false then
    s.sPublished = false
    Bridge.Log("ui data store publish failed: " .. tostring(sError))
  end
end

UI.IsScreenOpen = function()
  return s.bScreenOpen
end

UI.LoadFromMenu = LoadFromMenu
UI.BuildState = BuildState

-- Called every frame from the GameScript.OnAdvance wrap (menu and parks).
UI.Update = function(_nDeltaTime)
  s.nClock = s.nClock + _nDeltaTime
  UpdateOverlay()
  InstallMenuHook()
  InstallFrontendHook()
  local SaveGuard = GetSaveGuard()
  if SaveGuard ~= nil then
    SaveGuard.Install()
    SaveGuard.SyncAutosaveState()
  end
  local sMenuLoad = Bridge.TakeMenuLoad()
  if sMenuLoad ~= nil then
    LoadFromMenu(sMenuLoad)
  end
  TickRejoin(_nDeltaTime)
  if Bridge.TakePendingInviteLobby ~= nil and Bridge.IsStartScreenActive() and Bridge.GetRole() == "none" and CanJoin() then
    local sInviteLobby = Bridge.TakePendingInviteLobby()
    if sInviteLobby ~= nil then
      Bridge.Log("steam invite: auto-joining lobby " .. sInviteLobby .. " from start screen")
      if Bridge.ClearDisconnectReason ~= nil then
        Bridge.ClearDisconnectReason()
      end
      Bridge.GetSession().sError = nil
      s.bBusy = true
      s.nBusySince = s.nClock
      s.nPublishTimer = 0
      StopRejoin()
      s.tLastJoin = {lobby = sInviteLobby}
      Bridge.SendCommand("join", s.tLastJoin)
    end
  end
  local sAutotest = Bridge.TakeAutotestPlan and Bridge.TakeAutotestPlan() or nil
  if sAutotest ~= nil then
    local bAutoOk, Autotest = pcall(require, "PZ2Coop.Autotest")
    if bAutoOk and type(Autotest) == "table" then
      Autotest.Start(sAutotest)
    end
  end
  if rawget(global, "__PZ2CoopAutotestState") ~= nil then
    local bAutoOk, Autotest = pcall(require, "PZ2Coop.Autotest")
    if bAutoOk and type(Autotest) == "table" then
      Autotest.Update(_nDeltaTime)
    end
  end
  if s.bScreenOpen or (s.bWatching and Bridge.IsStartScreenActive()) then
    s.nStatusTimer = s.nStatusTimer - _nDeltaTime
    s.nFriendsTimer = s.nFriendsTimer - _nDeltaTime
    if s.nStatusTimer <= 0 then
      s.nStatusTimer = c_nStatusInterval
      Bridge.SendCommand("status")
    end
    if s.nFriendsTimer <= 0 then
      s.nFriendsTimer = c_nFriendsInterval
      RequestFriends()
    end
  end
  pcall(PublishEmoteWheel)
  s.nPublishTimer = s.nPublishTimer - _nDeltaTime
  if s.nPublishTimer <= 0 then
    s.nPublishTimer = c_nPublishInterval
    Publish()
  end
end
