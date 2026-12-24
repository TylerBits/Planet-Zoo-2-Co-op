"""Offline smoke test for the main menu Join Friends path in src/ovl_mod/pz2coop.ui.lua
(run: python tools/test_menujoin.py). Needs: pip install lupa.

Loads the real UI module in a stock Lua with a fake Bridge and fake FrontEndUI, then checks:
the Frontend view gets a PZ2Coop_Select listener when StartScreenHUD registers Frontend_Resume; a join from
the menu reaches the DLL; a join is refused when neither a synced park nor the start screen is up
(Franchise); the card's watch keeps friends polled only on the menu; a host zoo that arrives with no park
manager is loaded through the start screen as Sandbox.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
UI_SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.ui.lua").read_text(encoding="utf-8")

HARNESS = r"""
sent, logs, calls, listeners = {}, {}, {}, {}
local role, synced, menuLoad = "none", false, nil
local peerConnected = false
local hostMode, hostScenario, hostDiff, hostWild, guestWorld = "Sandbox", nil, nil, false, false
session = {tFriends = {}, tInvited = {}, tAvatars = {}}
startEnv = {RequireInterface = function(_, sName)
  if sName == "Interfaces.INextWorldDataManager" then
    return {
      SetIsWildArea = function(_, b) table.insert(calls, "wild=" .. tostring(b)) end,
      SetGameMode = function(_, m) table.insert(calls, "mode=" .. m) end,
      SetScenarioCode = function(_, c) table.insert(calls, "scenario=" .. tostring(c)) end,
      SetGameDifficulty = function(_, d) table.insert(calls, "diff=" .. tostring(d)) end,
    }
  end
  return {RequestLoadParkFromFile = function(_, f) table.insert(calls, "load=" .. f) return true end}
end}
local menuEnv = startEnv
Bridge = {
  Log = function(s) table.insert(logs, s) end,
  SendCommand = function(cmd, t) table.insert(sent, cmd .. (t and (":" .. tostring(t.lobby or t.code or t.reset or t.id or t.streamer or t.hud_code) .. (t.role or "")) or "")) end,
  GetRole = function() return role end,
  IsSyncedPark = function() return synced end,
  GetStartScreenEnvironment = function() return menuEnv end,
  IsStartScreenActive = function() return menuEnv ~= nil end,
  TakeMenuLoad = function() local f = menuLoad menuLoad = nil return f end,
  GetSession = function() return session end,
  IsPeerConnected = function() return peerConnected end,
  SetDisconnectReason = function(r) session.sDisconnectReason = r end,
  GetHostMissing = function() return {{sName = "Ann", sWhat = "path"}, {sName = "Ann", sWhat = "fence"}, {sName = "Bob", sWhat = "path"}} end,
  NeedsRepair = function(n) return n == 2 end,
  RequestResync = function(sId) table.insert(sent, "resync:" .. tostring(sId)) end,
  GetPlayers = function() return {[0] = {sId = "9", sName = "H", sRole = "host"}, [2] = {sId = "8", sName = "B", sRole = "viewer"}}, 0 end,
  IsLoopback = function() return false end,
  GetHostGameMode = function() return hostMode end,
  GetHostScenarioCode = function() return hostScenario end,
  GetHostDifficulty = function() return hostDiff end,
  GetHostIsWildArea = function() return hostWild end,
  SetGuestWorld = function(b) guestWorld = b == true end,
  IsGuestWorld = function() return role == "client" or guestWorld end,
  ClearDisconnectReason = function() session.sDisconnectReason = nil end,
}
function setMenu(b) menuEnv = b and startEnv or nil end
function setMenuLoad(f) menuLoad = f end
function setRole(r) role = r end
function setPeer(b) peerConnected = b end
function setSynced(b) synced = b end
function setHostMeta(m, sc, df, w) hostMode, hostScenario, hostDiff, hostWild = m, sc, df, w end
function clearCalls() calls = {} end
function isGuestWorld() return guestWorld end
local FrontEndUI = {AddListener_Frontend_Resume = function() return "vanilla" end}
local view = {AddEventListener = function(self, sName, n, fn, arg)
  listeners[sName] = function(sEvent) fn(arg, sEvent) end
  return 1
end}
setmetatable(view, {__index = FrontEndUI})
function registerFrontend() return view:AddListener_Frontend_Resume() end
api = {
  ui2 = {LoadOverlay = function() end, IsOverlayLoaded = function() return false end,
    GetDataStoreContext = function() return {} end, SetDataStoreElement = function() end},
  json = {Stringify = function(t) state = t return true, "{}" end, GetArrayMetatable = function() return {} end},
}
module = function() captured = {} return captured end
local modules = {["PZ2Coop.Bridge"] = Bridge, ["UI.Controllers.FrontEndUI"] = FrontEndUI}
require = function(name)
  if modules[name] then return modules[name] end
  error("no module " .. name)
end
"""


def main() -> int:
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    lua.execute(HARNESS)
    lua.eval("function(s) assert(load(s, 'pz2coop.ui.lua'))() end")(UI_SOURCE)
    g = lua.globals()
    UI = g.captured
    failures = []

    def check(cond, what):
        print(("ok   " if cond else "FAIL ") + what)
        if not cond:
            failures.append(what)

    def sent():
        return list(g.sent.values())

    UI.Update(0.016)
    check(g.registerFrontend() == "vanilla", "vanilla Frontend_Resume listener still registered")
    check(g.listeners["PZ2Coop_Select"] is not None, "PZ2Coop_Select listener added on the Frontend view")
    select = g.listeners["PZ2Coop_Select"]

    select("pz2coop_watch:on")
    UI.Update(0.016)
    check(any(s.startswith("friends") for s in sent()), "card watch polls friends on the menu")

    select("pz2coop_joinlobby:12345")
    check("join:12345" in sent(), "join from the main menu reaches the DLL")

    g.setMenu(False)
    g.setSynced(False)
    before = len(sent())
    UI.Update(1.0)  # past the debounce window
    select("pz2coop_joinlobby:999")
    check("join:999" not in sent(), "join refused outside menu and synced parks (Franchise)")
    UI.Update(6.0)
    check(not any(s.startswith("friends") for s in sent()[before:]), "card watch stops polling once the menu is gone")

    g.setMenu(True)
    g.setMenuLoad("/pz2coop/rx_baseline.bin")
    UI.Update(0.016)
    calls = list(g.calls.values())
    check(calls == ["wild=false", "mode=Sandbox", "scenario=nil", "load=/pz2coop/rx_baseline.bin"],
          f"host zoo loads through the start screen as Sandbox and clears scenario ({calls})")
    check(g.isGuestWorld() is True, "menu join marks loaded host zoo as guestWorld")

    g.clearCalls()
    g.setHostMeta("ScenarioCareer", "Scenario_01", "Hard", True)
    g.setMenuLoad("/pz2coop/rx_career.bin")
    UI.Update(0.016)
    calls = list(g.calls.values())
    check(calls == ["wild=true", "mode=ScenarioCareer", "scenario=Scenario_01", "diff=Hard", "load=/pz2coop/rx_career.bin"],
          f"ScenarioCareer host zoo loads with scenario/diff/wild metadata ({calls})")

    # Player controls, bans and streamer mode.
    g.session.sCode = "PZ-abc123"
    for ev in ("setrole:8:viewer", "setrole:8:king", "setrole:x:viewer", "kick:8", "ban:8", "ban:8;x", "unban:8"):
        UI.Update(1.0)
        select("pz2coop_" + ev)
    got = [s for s in sent() if s.split(":")[0] in ("set_role", "kick", "ban", "unban")]
    check(got == ["set_role:8viewer", "kick:8", "ban:8", "unban:8"], f"player commands checked and sent ({got})")
    for ev in ("resync", "resync:8", "resync:8;x", "resync:all"):
        UI.Update(1.0)
        select("pz2coop_" + ev)
    got = [s for s in sent() if s.startswith("resync")]
    check(got == ["resync:nil", "resync:8"], f"resync takes one player or everyone ({got})")
    UI.Update(1.0)
    st = g.state
    check(st.code == "PZ-abc123" and not st.streamer, "room code shown without streamer mode")
    check([p.repair for p in st.players.values()] == [False, True] or [p.repair for p in st.players.values()] == [None, True], "repair shown per player")
    check(st.hostMissing is None, "only a host lists them")
    g.setRole("host")
    UI.Update(1.0)
    check(g.state.hostMissing == "Ann, Bob", "the host sees whose changes it lacks")
    g.setRole("none")
    UI.Update(1.0)
    check([(p.slot, p.role, p.me) for p in st.players.values()] == [(0, "host", True), (2, "viewer", False)], "players by slot")
    select("pz2coop_streamer:on")
    UI.Update(1.0)
    st = g.state
    check("prefs:1" in sent() and st.streamer and st.code is None and st.hasCode, "streamer mode: hidden code never reaches the UI")
    select("pz2coop_hudcode:on")
    UI.Update(1.0)
    check(g.state.code == "PZ-abc123" and g.state.hudCode, "streamer mode: code shown when chosen")
    select("pz2coop_streamer:maybe")
    check(sum(s.startswith("prefs") for s in sent()) == 2, "bad preference value refused")

    # Disconnect / banned modal (JoinFriends.js shows it while state.disconnectReason is set; OK and close send
    # dismiss_disconnect). A command name with "_" was once cut at the "_" and dropped as unknown: softlock.
    for reason in ("banned", "connection_lost"):
        g.session.sDisconnectReason = reason
        UI.Update(1.0)
        check(g.state.disconnectReason == reason, f"{reason} modal shown")
        nLogs = len(g.logs)
        select("pz2coop_dismiss_disconnect")
        UI.Update(1.0)
        newLogs = list(g.logs.values())[nLogs:]
        check(not any("unknown co-op command" in s for s in newLogs), f"dismiss_disconnect parsed ({newLogs})")
        check(g.session.sDisconnectReason is None, f"{reason}: ClearDisconnectReason called")
        check(g.state.disconnectReason is None, f"{reason} modal closed")

    # Automatic reconnect: only after a real connection dropped, only at the main menu, never after a kick or Cancel.
    def joins():
        return sum(s == "join:777" for s in sent())

    def live_then_lost(reason):
        g.session.sError = None
        g.session.sDisconnectReason = None
        UI.Update(1.0)
        select("pz2coop_joinlobby:777")
        g.setRole("client")
        g.setPeer(True)
        UI.Update(1.0)
        g.setPeer(False)
        g.setRole("none")
        g.session.sDisconnectReason = reason
        g.session.sError = reason

    g.setMenu(True)
    live_then_lost("connection_lost")
    g.setMenu(False)
    n = joins()
    for _ in range(10):
        UI.Update(1.0)
    check(joins() == n, "reconnect waits for the main menu")
    g.setMenu(True)
    for _ in range(4):
        UI.Update(1.0)
    check(joins() == n + 1, f"reconnect joins the same room once after 3 s ({joins() - n})")
    check(g.state.busy is True and g.state.disconnectReason is None, "reconnecting shows as joining, without the lost modal")
    g.session.sError = "connect_failed"
    for _ in range(7):
        UI.Update(1.0)
    check(joins() == n + 2, f"a failed attempt is repeated, later ({joins() - n})")
    g.setRole("client")
    g.setPeer(True)
    UI.Update(1.0)
    n = joins()
    for _ in range(30):
        UI.Update(1.0)
    check(joins() == n, "no more attempts once connected")
    g.setPeer(False)
    g.setRole("none")
    g.session.sError = "connection_lost"
    UI.Update(1.0)
    select("pz2coop_leave")
    n = joins()
    for _ in range(30):
        UI.Update(1.0)
    check(joins() == n, "Cancel ends the reconnect")
    for reason in ("kicked", "banned", "host_left", "version_mismatch"):
        live_then_lost(reason)
        n = joins()
        for _ in range(30):
            UI.Update(1.0)
        check(joins() == n, f"no reconnect after {reason}")
    live_then_lost("connection_lost")
    n = joins()
    for _ in range(150):
        UI.Update(1.0)
        g.session.sError = "connect_failed"
    tries = joins() - n
    check(5 <= tries <= 12, f"attempts are spaced out ({tries} in 120 s)")
    check(g.session.sDisconnectReason == "connection_lost", "the lost modal comes back when reconnecting gives up")
    g.session.sDisconnectReason = None
    g.session.sError = None

    # Every command the UI JS sends must reach a Lua handler (runs last: the commands change state).
    import re
    ui_js = "".join(p.read_text(encoding="utf-8") for p in (ROOT / "src" / "ovl_ui").glob("*.js"))
    cmds = set(re.findall(r"send\('([^']+)'", ui_js)) | set(re.findall(r"pz2coop_([A-Za-z_]+)", ui_js))
    check("dismiss_disconnect" in cmds, "JS command scan finds dismiss_disconnect")
    unknown = []
    for cmd in sorted(cmds):
        UI.Update(1.0)
        nLogs = len(g.logs)
        select("pz2coop_" + cmd)
        if any("unknown co-op command" in s for s in list(g.logs.values())[nLogs:]):
            unknown.append(cmd)
    check(not unknown, f"every UI JS command has a Lua handler (unknown: {unknown})")

    print("all passed" if not failures else f"{len(failures)} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
