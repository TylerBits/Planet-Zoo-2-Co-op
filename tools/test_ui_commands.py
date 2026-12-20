"""Offline test for the co-op screen commands and state in src/ovl_mod/pz2coop.ui.lua
(run: python tools/test_ui_commands.py). tools/test_menujoin.py covers the main menu join path, player controls,
streamer mode and the JS -> Lua command list; this covers the rest:

  1) Overlay: LoadOverlay -> IsOverlayLoaded -> MapResources once; ReleaseOverlay unmaps, waits (bounded) and unloads.
  2) Esc menu hook: pz2coop_ events are taken, every other event reaches the original handler; installed once.
  3) Settings: bool/enum/number values checked, speeds clamped to 50-250 in steps of 5, visitor cap from a fixed list;
     vehicle settings re-synced; resetprefs.
  4) Room code, host, invite, privacy, copy: arguments checked before anything reaches the DLL.
  5) A repeated click within 0.3 s is one; another command or a later click is not.
  6) Busy: no DLL answer in 20 s -> error "no_response"; join phases (joining/waitzoo/download/joined), timer only
     while waiting.
  7) Dev-only loopback/testjoin refused in release builds.
  8) A Steam invite auto-joins only from the start screen with no session.
  9) A failed menu load (start screen gone, load refused) leaves with "zoo_transfer_failed".
 10) Publish: an unchanged state and an already sent avatar are not sent again; update popup hidden in autotests.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
UI_SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.ui.lua").read_text(encoding="utf-8")

HARNESS = r"""
sent, logs, store, overlay, vehicleSyncs, hudEvents = {}, {}, {}, {}, {}, {}
role, synced, menu, connected, loopback, prefs, uiOverlayStatus = "none", true, true, false, false, {}, 0
transferring, resyncPending, loading = false, false, false
inviteLobby, menuLoad, loadOk, emotes = nil, nil, true, {}
session = {tFriends = {}, tInvited = {}, tAvatars = {}}
Bridge = {
  Log = function(s) table.insert(logs, s) end,
  Flush = function() end,
  SendCommand = function(cmd, t)
    local parts = {}
    for k, v in pairs(t or {}) do table.insert(parts, k .. "=" .. tostring(v)) end
    table.sort(parts)
    table.insert(sent, cmd .. (#parts > 0 and (" " .. table.concat(parts, " ")) or ""))
  end,
  GetRole = function() return role end,
  IsSyncedPark = function() return synced end,
  IsStartScreenActive = function() return menu end,
  GetStartScreenEnvironment = function() return menu and env or nil end,
  TakeMenuLoad = function() local f = menuLoad menuLoad = nil return f end,
  TakePendingInviteLobby = function() local l = inviteLobby inviteLobby = nil return l end,
  GetSession = function() return session end,
  GetPrefs = function() return prefs end,
  ResetPrefsLocal = function() prefs = {} end,
  IsPeerConnected = function() return connected end,
  IsTransferring = function() return transferring end,
  IsGuestResyncPending = function() return resyncPending end,
  IsLoading = function() return loading end,
  IsLoopback = function() return loopback end,
  SetLoopback = function(b) loopback = b end,
  RequestTestJoin = function() table.insert(sent, "testjoin") end,
  GetPlayers = function() return {}, 0 end,
  ClearDisconnectReason = function() session.sDisconnectReason = nil end,
  GetUiOverlayStatus = function() return uiOverlayStatus end,
}
env = {RequireInterface = function(_, sName)
  if sName == "Interfaces.INextWorldDataManager" then
    return {SetIsWildArea = function() end, SetGameMode = function() end}
  end
  return {RequestLoadParkFromFile = function() return loadOk end}
end}
local function Inc(k) overlay[k] = (overlay[k] or 0) + 1 end
overlayLoaded, unmapped = false, false
api = {
  ui2 = {
    LoadOverlay = function() Inc("load") end,
    IsOverlayLoaded = function() return overlayLoaded end,
    MapResources = function() Inc("map") end,
    UnmapResources = function() Inc("unmap") end,
    AreResourcesUnmapped = function() return unmapped end,
    UnloadOverlay = function() Inc("unload") end,
    GetDataStoreContext = function() return "ui" end,
    SetDataStoreElement = function(_, k, v) table.insert(store, k) end,
  },
  json = {
    GetArrayMetatable = function() return {} end,
    Stringify = function(t)
      state = t
      local parts = {}
      for k, v in pairs(t) do if type(v) ~= "table" then table.insert(parts, k .. "=" .. tostring(v)) end end
      table.sort(parts)
      return true, table.concat(parts, ",")
    end,
  },
}
MainHUD = {OnPauseMenuUISelect = function(self, sEvent) table.insert(hudEvents, sEvent) end}
meta = nil -- PZ2Coop.Build_Meta; nil = a dev build
local modules = {
  ["PZ2Coop.Bridge"] = Bridge,
  ["Windows.MainHUD"] = MainHUD,
  ["PZ2Coop.Vehicles"] = {
    SyncFreeRoamSetting = function() table.insert(vehicleSyncs, "roam") end,
    SyncSpeedSetting = function() table.insert(vehicleSyncs, "speed") end,
  },
  ["PZ2Coop.Actions"] = {
    PlayEmote = function(s) table.insert(emotes, s) end,
    ConsumeWheelDirty = function() return false end,
  },
}
module = function() UI = {} return UI end
require = function(name)
  if name == "PZ2Coop.Build_Meta" and meta ~= nil then return meta end
  if modules[name] then return modules[name] end
  error("no module " .. name)
end
"""

CHECKS = r"""
local function tick(n) UI.Update(n or 1.0) end
local function cmd(ev) tick() MainHUD.OnPauseMenuUISelect(MainHUD, "pz2coop_" .. ev) end
local function last() return sent[#sent] end
local function count(prefix)
  local n = 0
  for _, s in ipairs(sent) do if s:sub(1, #prefix) == prefix then n = n + 1 end end
  return n
end

-- 1) overlay load and release (must wait for version.dll ready status; never crash-load when missing/failed)
tick(0.1) tick(0.1)
assert(overlay.load == nil and overlay.map == nil, "overlay loaded while version.dll status is still pending (0)")
uiOverlayStatus = -1
tick(0.1)
assert(overlay.load == nil and _G.__PZ2CoopUIState.sOverlay == "failed", "failed overlay build must disable overlay without calling LoadOverlay")
_G.__PZ2CoopUIState.sOverlay = "idle"
uiOverlayStatus = 1
tick(0.1) tick(0.1)
assert(overlay.load == 1 and overlay.map == nil, "overlay mapped before it loaded")
overlayLoaded = true
tick(0.1) tick(0.1)
assert(overlay.load == 1 and overlay.map == 1, "overlay not loaded and mapped exactly once")
local co = coroutine.create(UI.ReleaseOverlay)
coroutine.resume(co)
assert(overlay.unmap == 1 and overlay.unload == nil, "unloaded before its resources were unmapped")
unmapped = true
coroutine.resume(co)
assert(coroutine.status(co) == "dead" and overlay.unload == 1, "overlay not unloaded after unmap")
UI.ReleaseOverlay()
assert(overlay.unload == 1, "a released overlay was released again")

-- 2) Esc menu hook
local wrapped = MainHUD.OnPauseMenuUISelect
tick()
assert(MainHUD.OnPauseMenuUISelect == wrapped and rawget(MainHUD, "__PZ2CoopOriginalSelect") ~= nil, "hook not installed once")
MainHUD.OnPauseMenuUISelect(MainHUD, "SaveGame")
assert(hudEvents[1] == "SaveGame", "a vanilla event did not reach the original handler")
MainHUD.OnPauseMenuUISelect(MainHUD, "pz2coop_nosuch")
assert(#hudEvents == 1, "a co-op event reached vanilla")

-- 3) settings
sent = {}
for _, ev in ipairs({"mob_sync=on", "sprint_fov=0", "mob_sync=maybe", "cam_view=first", "cam_view=sideways",
    "veh_speed=37", "walk_speed=123", "veh_speed=999", "veh_speed=fast", "visitor_cap=50", "visitor_cap=75",
    "nosuch=1", "cam_view=first=x", "veh_free_roam=true"}) do
  cmd("setting:" .. ev)
end
local want = {"prefs mob_sync=1", "prefs sprint_fov=0", "prefs cam_view=first", "prefs veh_speed=50",
  "prefs walk_speed=125", "prefs veh_speed=250", "prefs visitor_cap=50", "prefs veh_free_roam=1"}
assert(#sent == #want, "settings sent: " .. table.concat(sent, " | "))
for i, s in ipairs(want) do assert(sent[i] == s, "setting " .. i .. ": " .. sent[i] .. " ~= " .. s) end
assert(prefs.mob_sync == true and prefs.sprint_fov == false and prefs.cam_view == "first" and prefs.veh_speed == 250 and
  prefs.walk_speed == 125 and prefs.visitor_cap == 50, "local prefs not set")
assert(table.concat(vehicleSyncs, ",") == "speed,speed,roam", "vehicle settings not re-synced: " .. table.concat(vehicleSyncs, ","))
cmd("resetprefs")
assert(last() == "prefs reset=1" and next(prefs) == nil, "resetprefs")

-- 4) room code, host, invite, privacy, copy
sent = {}
cmd("join:  PZ-ab12  ")
assert(last() == "join code=PZ-ab12", "a padded room code was not trimmed")
session.sError, role = nil, "none"
for _, bad in ipairs({"PZ ab", "PZ-abcdefghijk", "", "PZ;rm"}) do
  session.sError = nil
  local n = #sent
  cmd("join:" .. bad)
  assert(#sent == n and session.sError == "invalid_room_code", "bad room code '" .. bad .. "' was not refused")
end
session.sError = nil
role = "client"
cmd("join:PZ-ab13")
cmd("host")
assert(count("join code=PZ-ab13") == 0 and count("host") == 0, "join/host sent while in a session")
role, synced = "none", false
cmd("host")
assert(count("host") == 0, "host sent outside a synced park (Franchise)")
synced = true
cmd("host")
assert(last() == "host", "host not sent")
cmd("invite:76561198000000001")
cmd("invite:7656x")
cmd("privacy:public")
cmd("privacy:everyone")
assert(count("invite") == 1 and count("privacy") == 1 and last() == "privacy type=public", "invite/privacy not checked")
session.sCode = nil
cmd("copy")
assert(count("clipboard") == 0, "copied without a room code")
session.sCode = "PZ-xyz"
cmd("copy")
assert(last() == "clipboard text=PZ-xyz", "room code not copied")
cmd("emote:")
cmd("emote:wave")
assert(#emotes == 1 and emotes[1] == "wave", "emote argument not checked")

-- 5) debounce
sent = {}
tick()
MainHUD.OnPauseMenuUISelect(MainHUD, "pz2coop_invite:1")
UI.Update(0.1)
MainHUD.OnPauseMenuUISelect(MainHUD, "pz2coop_invite:1")
MainHUD.OnPauseMenuUISelect(MainHUD, "pz2coop_invite:2")
UI.Update(0.4)
MainHUD.OnPauseMenuUISelect(MainHUD, "pz2coop_invite:2")
assert(count("invite") == 3, "debounce: " .. table.concat(sent, " | "))

-- 6) busy timeout and join phases
session.sError, session.sCode = nil, nil
cmd("joinlobby:42")
tick(0.3)
assert(state.busy == true and state.phase == "connecting" and state.phaseSecs ~= nil, "joining not shown as busy")
for _ = 1, 21 do tick() end
assert(state.busy == false and state.error == "no_response", "no timeout after 20 s: " .. tostring(state.error))
session.sError = nil
role = "client"
tick(0.3)
assert(state.phase == "joining", "client without a peer: " .. state.phase)
connected = true
tick(0.3)
assert(state.phase == "waitzoo", "connected client without a zoo: " .. state.phase)
session.tZoo = {nGot = 3, nTotal = 10, bReceived = false}
tick(0.3)
assert(state.phase == "download" and state.zooGot == 3 and state.zooTotal == 10, "download not shown")
session.tZoo.bReceived = true
menu = true
tick(0.3)
assert(state.phase == "loading" and state.phaseSecs ~= nil, "NET-03: menu received zoo must show loading phase, got " .. tostring(state.phase))
-- 15 s stall on StartScreenEnvironment triggers zoo_load_failed + leave (NET-03)
sent = {}
for _ = 1, 16 do tick() end
assert(state.error == "zoo_load_failed" and count("leave") == 1,
  "NET-03: stalled menu load did not error/leave: err=" .. tostring(state.error) .. " leaves=" .. count("leave"))
session.sError = nil
menu = false
tick(0.3)
assert(state.phase == "joined" and state.phaseSecs == nil, "joined still ticking")
role, connected, session.tZoo = "none", false, nil

-- 7) dev-only commands
role = "host"
meta = {IS_DEV = false}
cmd("loopback:on")
assert(loopback == false, "loopback turned on in a release build")
tick()
assert(state.dev == false and state.loopback == false, "release build shown as dev")
meta = nil
connected = true
cmd("loopback:on")
assert(loopback == false, "loopback turned on with a peer connected")
connected = false
cmd("loopback:on")
assert(loopback == true, "loopback not turned on in a dev build")
meta = {IS_DEV = false}
sent = {}
cmd("testjoin")
assert(count("testjoin") == 0, "testjoin in a release build")
meta = nil
cmd("testjoin")
assert(count("testjoin") == 1, "testjoin in a dev build")
cmd("loopback:off")
assert(loopback == false, "loopback not turned off")
role = "none"

-- 8) Steam invite
sent = {}
menu, inviteLobby = false, "777"
tick()
assert(count("join") == 0, "invite auto-joined outside the start screen")
menu, inviteLobby, role = true, "777", "host"
tick()
assert(count("join") == 0, "invite auto-joined during a session")
role, inviteLobby, session.sDisconnectReason = "none", "777", "banned"
tick()
assert(last() == "join lobby=777" and session.sDisconnectReason == nil, "invite not auto-joined from the start screen")

-- 9) failed menu loads
sent, session.sError = {}, nil
menu, menuLoad = false, "/pz2coop/rx_baseline.bin"
tick()
assert(session.sError == "zoo_transfer_failed" and last() == "leave", "no leave when the start screen was gone")
sent, session.sError = {}, nil
menu, menuLoad, loadOk = true, "/pz2coop/rx_baseline.bin", false
tick()
assert(session.sError == "zoo_transfer_failed" and last() == "leave", "no leave when the load was refused")
session.sError, loadOk = nil, true

-- 10) publish
tick()
store = {}
tick() tick()
assert(#store == 0, "an unchanged state was published again: " .. table.concat(store, ","))
session.tAvatars["5"] = {nSize = 2, sRgb = "AAAA"}
tick() tick()
assert(#store == 1 and store[1] == "pz2coopAv_5", "avatar not sent exactly once: " .. table.concat(store, ","))
session.sLatestVersion = "9.9.9"
session.sRecentCrash = "crash_20261208_093007.log"
session.sRecentCrashSummary = "0xC0000005 at PlanetZoo2.exe+0x36DA7D"
tick()
assert(state.latestVersion == "9.9.9", "update popup version missing")
assert(state.recentCrash == "crash_20261208_093007.log", "recentCrash missing from published state")
__PZ2CoopAutotestState = {}
tick()
assert(state.latestVersion == nil and state.recentCrash == nil, "update/crash popup shown during an autotest")
__PZ2CoopAutotestState = nil

-- 11) user-initiated bug/crash report helper + dismiss_crash validation
sent = {}
cmd("report_bug")
assert(last() == "report_bug", "report_bug command not forwarded to version.dll")
cmd("dismiss_crash:../evil.log")
assert(count("dismiss_crash") == 0, "unsafe crash log filename accepted")
session.sRecentCrash = "crash_20261208_093007.log"
cmd("dismiss_crash:crash_20261208_093007.log")
assert(last() == "dismiss_crash file=crash_20261208_093007.log" and session.sRecentCrash == nil,
  "dismiss_crash did not clear session and forward safe filename")

-- 12) FEAT-01: step_height setting validation & clamping (20..100 cm)
sent = {}
cmd("setting:step_height=64")
assert(prefs.step_height == 64 and last() == "prefs step_height=64", "step_height valid cm failed")
cmd("setting:step_height=5")
assert(prefs.step_height == 20 and last() == "prefs step_height=20", "step_height low clamp failed")
cmd("setting:step_height=999")
assert(prefs.step_height == 100 and last() == "prefs step_height=100", "step_height high clamp failed")
sent = {}
cmd("setting:step_height=abc")
assert(#sent == 0 and prefs.step_height == 100, "invalid step_height must be ignored")

-- 12b) FEAT-03: jump_gravity setting validation & clamping (25..200 %)
cmd("setting:jump_gravity=50")
assert(prefs.jump_gravity == 50 and last() == "prefs jump_gravity=50", "jump_gravity valid percent failed")
cmd("setting:jump_gravity=1")
assert(prefs.jump_gravity == 25, "jump_gravity low clamp failed")
cmd("setting:jump_gravity=999")
assert(prefs.jump_gravity == 200, "jump_gravity high clamp failed")
sent = {}
cmd("setting:jump_gravity=abc")
assert(#sent == 0 and prefs.jump_gravity == 200, "invalid jump_gravity must be ignored")

-- 13) UI-02: in-world resync transitions waitzoo -> download -> loading -> joined without StartScreen load timeout
role, connected, menu = "client", true, false
session.tZoo = {nGot = 10, nTotal = 10, nBytes = 1024, bReceived = true}
transferring, resyncPending, loading = false, false, false
tick(0.5)
assert(state.phase == "joined", "expected joined before resync, got " .. tostring(state.phase))
resyncPending = true
tick(0.5)
assert(state.phase == "waitzoo", "expected waitzoo while guest resync pending, got " .. tostring(state.phase))
resyncPending, transferring = false, true
tick(0.5)
assert(state.phase == "waitzoo", "expected waitzoo while host saving snapshot, got " .. tostring(state.phase))
session.tZoo = {nGot = 3, nTotal = 10, nBytes = 300, bReceived = false}
tick(0.5)
assert(state.phase == "download", "expected download while chunks arrive, got " .. tostring(state.phase))
session.tZoo.bReceived = true
transferring, loading = false, true
sent = {}
for _ = 1, 20 do tick(1.0) end
assert(state.phase == "loading" and count("leave") == 0, "in-world loading must stay loading and never trigger menu timeout")
loading = false
tick(0.5)
assert(state.phase == "joined", "expected joined after reload completes, got " .. tostring(state.phase))

-- 14) NET-02: invite auto-join publishes connecting phase immediately on the same tick
role, connected, menu, inviteLobby = "none", false, true, "888"
_G.__PZ2CoopUIState.nPublishTimer = 10.0
tick(0.016)
assert(state.phase == "connecting" and state.busy == true, "NET-02: invite auto-join must publish connecting phase immediately")
return "ok: ui commands"
"""


def main() -> int:
    lua = lupa.LuaRuntime()
    lua.execute(HARNESS)
    try:
        lua.eval("function(s) assert(load(s, 'pz2coop.ui.lua'))() end")(UI_SOURCE)
        print(lua.execute(CHECKS))
    except lupa.LuaError as error:
        print("FAIL:", error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
