-- PZ2-Coop park manager: save handshake, host ledger, build sync, message probe.
-- Registered into DarwinEnvironment by database.pz2coopluadatabase.lua. The bridge itself (and the
-- session state: role, peer connected) lives for the whole process and is pumped by a background task
-- spawned at boot; this manager only exists while a park is loaded and receives messages via a handler.
-- Session control comes from the Co-op screen in the Esc menu (pz2coop.ui.lua).
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local next = global.next
local pairs = global.pairs
local ipairs = global.ipairs
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local coroutine = global.coroutine
local require = global.require
local pcall = global.pcall
local Mutators = require("Environment.ModuleMutators")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")
local RegionSync = require("PZ2Coop.RegionSync")
local WaterSync = require("PZ2Coop.WaterSync")
local TerrainSync = require("PZ2Coop.TerrainSync")
local ConflictSync = require("PZ2Coop.ConflictSync")
local DriftSync = require("PZ2Coop.DriftSync")
local SelfCheck = require("PZ2Coop.SelfCheck")
local StaffSync = require("PZ2Coop.StaffSync")
local AnimalSync = require("PZ2Coop.AnimalSync")
local MobSync = require("PZ2Coop.MobSync")
local VisitorSync = require("PZ2Coop.VisitorSync")
local PhysicsSync = require("PZ2Coop.PhysicsSync")
local ResearchSync = require("PZ2Coop.ResearchSync")
local OpenSync = require("PZ2Coop.OpenSync")
local ParkSync = require("PZ2Coop.ParkSync")
local EducationSync = require("PZ2Coop.EducationSync")
local CareerSync = require("PZ2Coop.CareerSync")
local Presence = require("PZ2Coop.Presence")
local Actions = require("PZ2Coop.Actions")
local Vehicles = require("PZ2Coop.Vehicles")
local SaveGuard = require("PZ2Coop.SaveGuard")

local PZ2CoopManager = module(..., (Mutators.Manager)())

local rawget = global.rawget
local rawset = global.rawset

-- One park (and so one running manager) at a time; the vanilla-method wraps below reach it through this.
local s_tActive = nil
-- Host's reputation table, laid over the guest's own ParkRatingManager result (nil = no overlay).
local s_tHostRep = nil

PZ2CoopManager.GetActive = function()
  return s_tActive
end

local OverlayHostRep = function(_tZooReputation)
  if s_tHostRep == nil or type(_tZooReputation) ~= "table" then
    return
  end
  for k, v in pairs(s_tHostRep) do
    _tZooReputation[k] = v
  end
end

-- Pause / speed buttons, hotkeys and vanilla mode changes all route through MainHUD.ChangeSimulationSpeedSettings
-- (windows.mainhud.lua), looked up through the class on each call, so the module field is wrapped. Reputation is
-- recomputed from the local sim by ParkRatingManager._CalculateReputation (managers.parkratingmanager.lua) every
-- 5 s; there is no setter, so a guest lays the host's values over the result. Re-checked every frame.
local InstallVanillaHooks = function()
  local bOkHud, TodHUD = pcall(require, "Windows.MainHUD")
  if bOkHud and type(TodHUD) == "table" and rawget(TodHUD, "__PZ2CoopTodHook") == nil then
    local fnOriginal = rawget(TodHUD, "_UpdateApparentTimeOverride")
    if type(fnOriginal) == "function" then
      rawset(TodHUD, "__PZ2CoopTodHook", true)
      rawset(TodHUD, "_UpdateApparentTimeOverride", function(self, ...)
        local tResults = table.pack(fnOriginal(self, ...))
        local tMgr = s_tActive
        if tMgr ~= nil then
          local bOkNote, sError = pcall(tMgr._OnLocalTodChange, tMgr, self)
          if not bOkNote then
            tMgr:_LogError("tod hook", sError)
          end
        end
        return table.unpack(tResults, 1, tResults.n)
      end)
      Bridge.Log("time: time-of-day hook installed")
    end
  end
  -- The weather panel's weather buttons and season slider (SIM-04): {function, packet field, value chosen}.
  for _, tHook in ipairs({
    {"_SetWeatherOverride", "wx", function(self, _, nDay, nNight) if self.ParkAPI:IsDay() then return nDay end return nNight end},
    {"_ClearWeatherOverride", "wx", function() return false end},
    {"_UpdateApparentSeasonOverride", "season", function(self) return self.bApparentSeasonEnabled and self.nApparentSeason or false end},
  }) do
    local sName, sField, fnValue = tHook[1], tHook[2], tHook[3]
    local fnOriginal = bOkHud and type(TodHUD) == "table" and rawget(TodHUD, sName) or nil
    if type(fnOriginal) == "function" and rawget(TodHUD, "__PZ2CoopHook" .. sName) == nil then
      rawset(TodHUD, "__PZ2CoopHook" .. sName, true)
      rawset(TodHUD, sName, function(self, ...)
        local tResults = table.pack(fnOriginal(self, ...))
        local tMgr = s_tActive
        if tMgr ~= nil then
          local bOkNote, sError = pcall(function(...)
            tMgr:_OnLocalSkyChange(sField, fnValue(self, ...))
          end, ...)
          if not bOkNote then
            tMgr:_LogError("sky hook", sError)
          end
        end
        return table.unpack(tResults, 1, tResults.n)
      end)
    end
  end
  local bOk, MainHUD = pcall(require, "Windows.MainHUD")
  if bOk and type(MainHUD) == "table" and rawget(MainHUD, "__PZ2CoopSpeedHook") == nil then
    local fnOriginal = rawget(MainHUD, "ChangeSimulationSpeedSettings")
    if type(fnOriginal) == "function" then
      rawset(MainHUD, "__PZ2CoopSpeedHook", true)
      rawset(MainHUD, "ChangeSimulationSpeedSettings", function(self, ...)
        local tResults = table.pack(fnOriginal(self, ...))
        local tMgr = s_tActive
        if tMgr ~= nil then
          local bOkNote, sError = pcall(tMgr._OnLocalSpeedChange, tMgr)
          if not bOkNote then
            tMgr:_LogError("speed hook", sError)
          end
        end
        return table.unpack(tResults, 1, tResults.n)
      end)
      Bridge.Log("time: game speed hook installed")
    end
  end
  local bOkRating, ParkRatingManager = pcall(require, "Managers.ParkRatingManager")
  if bOkRating and type(ParkRatingManager) == "table" and rawget(ParkRatingManager, "__PZ2CoopRepHook") == nil then
    local fnOriginal = rawget(ParkRatingManager, "_CalculateReputation")
    if type(fnOriginal) == "function" then
      rawset(ParkRatingManager, "__PZ2CoopRepHook", true)
      rawset(ParkRatingManager, "_CalculateReputation", function(self, ...)
        local tResults = table.pack(fnOriginal(self, ...))
        OverlayHostRep(self.tZooReputation)
        return table.unpack(tResults, 1, tResults.n)
      end)
      Bridge.Log("reputation: calculate hook installed")
    end
  end
end

local GetMainHUD = function()
  local worldScript = api.world.GetScript(api.world.GetActive())
  return worldScript and worldScript.GetHUD and worldScript:GetHUD()
end

local c_nHandshakeHello = 0x01
local c_nSaveChunkData = 0x02
local c_nLoadWait = 3.0 -- s a guest waits for its own last edits to be sent before it loads the host's zoo
local c_nJoinWaitNotice = 5.0 -- s until the host is told that somebody waits to join
local c_nRepairNotice = 30 -- seconds between "a change could not be shared" notices
local c_nJoinWaitLimit = 120.0 -- s a save waits for edits still to be applied or sent
local c_nSaveLoadCommit = 0x03
local c_nLedgerSync = 0x11
local c_nMaxCredits = 1000000000
local c_nLedgerInterval = 1.0
local c_nSessionPacket = 0x12 -- PRESENCE_AVATAR, k = "session": speed requests, reputation, host left world
local c_nRepEvery = 5 -- ledgers per reputation send (ParkRatingManager recalculates every 5 s)
local c_nSpeedRequestHold = 2.5 -- s a guest keeps its own speed change before the host ledger wins again
local c_tRepFields = {"nReputation", "nHusbandryRating", "nSustainabilityRating", "nEducationRating",
  "nSceneryRating", "nSceneryTotalScore", "nSceneryTotalScoreCap", "nExperienceRating", "nWelfareRating",
  "nFlourishingBonus", "nSpeciesDiversity", "nGuestHappiness"}
local c_sBaselineName = "PZ2Coop_Baseline"
local c_nProbeLimit = 10
local c_nProbeLineMax = 900
local c_nHeartbeatInterval = 30.0

-- Flight recorder (docs/MEGA_TEST.md): the first messages of each type go to diag.log with their payload,
-- so sync for paths, habitats, terrain, water, animals, staff and research can be written from facts.
local c_tProbeTypes = {
  "MsgType_PlacementPartCommittedMessage",
  "MsgType_UndoRedoCompletedMessage",
  "MsgType_HabitatBoundaryUpdatedMessage",
  "MsgType_HabitatBoundingBoxChangedMessage",
  "MsgType_HabitatGateCreatedMessage",
  "MsgType_ExhibitAddedMessage",
  "MsgType_SpatialVolumeChangedMessage",
  "MsgType_TerrainEditStatsMessage",
  "MsgType_LakeUpdateMessage",
  "MsgType_StaffCreatedOrDestroyedMessage",
  "MsgType_AnimalPurchasedMessage",
  "MsgType_AnimalAddedToZooMessage",
  "MsgType_ExhibitAnimalAddedToZooMessage",
  "MsgType_AnimalBornMessage",
  "MsgType_AnimalDiedMessage",
  "MsgType_ExhibitAnimalAddedMessage",
  "MsgType_ExhibitAnimalRemovedMessage",
  "MsgType_AnimalAssignedHabitatChangedMessage",
  "MsgType_CashSpentMessage",
  "MsgType_ResearchUpdatedMessage",
  "MsgType_ParkZoneCreatedOrDeletedMessage",
  "MsgType_RideEditedMessage",
}

-- Every remote edit is applied and every own edit was sent, so a save taken now matches the edit stream.
local IsSettled = function()
  return not Bridge.IsApplying() and BuildSync.IsIdle() and RegionSync.IsIdle() and WaterSync.IsIdle() and
    TerrainSync.IsIdle() and StaffSync.IsIdle()
end

PZ2CoopManager.Init = function(self, _tProperties, _tEnvironment)
  Bridge.Log("park manager Init")
  if Bridge.Trace ~= nil then
    Bridge.Trace("zoo loading")
  end
  Bridge.SendCommand("zoo_loading", {on = "0"})
  self.tEnvironment = _tEnvironment -- the park's environment; api.game.GetEnvironment() is the game-level one
  self.tLoggedErrors = {}
  self.bDisabled = false
  self.bStarted = false
  self.nLedgerTimer = 0
  self.bLedgerDirty = false
  self.saveJob = nil
  self.sLoadFile = nil
  self.tBaselineTo = nil -- slots waiting for the next save: slot -> Steam ID
  self.tProbeCounts = {}
  self.tReceivers = {}
  self.sGameMode = "Sandbox"
  self.sScenarioCode = nil
  self.sGameDifficulty = nil
  self.bIsWildArea = false
  self.nHostSpeed = nil
  self.nSpeedRequestHold = 0
  self.nTodRequestHold = 0
  self.bTodOverride = false
  self.nAppliedWx, self.nAppliedSeason = nil, nil
  self.nLedgerCount = 0
  self.bMismatchNotified = false
  self.nAutoBaselineTimer = nil
  self.nReturnToMenuTimer = nil
  self.nReturnAttempts = 0
end

PZ2CoopManager.Shutdown = function(self)
  if s_tActive == self then
    s_tActive = nil
  end
  s_tHostRep = nil
  Bridge.SetHandler(nil)
  self:_EndSaveJob() -- it dies with this manager
  -- The bridge outlives the park; these would keep its objects alive.
  Bridge.SetWaitingQuery(nil)
  Bridge.SetEditListener(nil)
  Bridge.SetForgetListener(nil)
  BuildSync.SetRepairListener(nil)
  if BuildSync.SetUndoBlockedListener ~= nil then
    BuildSync.SetUndoBlockedListener(nil)
  end
  Bridge.SetForgetListener(nil)
  if Bridge.SetResyncRequestListener ~= nil then
    Bridge.SetResyncRequestListener(nil)
  end
  ConflictSync.SetReportListener(nil)
  ConflictSync.Reset()
  DriftSync.Reset()
  SelfCheck.Reset()
  self.nAutoBaselineTimer = nil
  self.nReturnToMenuTimer = nil
  for nType, fnReceiver in pairs(self.tReceivers) do
    api.messaging.UnregisterReceiver(nType, fnReceiver)
  end
  self.tReceivers = {}
  Vehicles.Uninstall()
  Actions.Uninstall()
  Presence.Shutdown()
  CareerSync.Uninstall()
  ResearchSync.Uninstall()
  OpenSync.Uninstall()
  ParkSync.Uninstall()
  EducationSync.Uninstall()
  PhysicsSync.Uninstall()
  VisitorSync.Uninstall()
  MobSync.Uninstall()
  AnimalSync.Uninstall()
  StaffSync.Uninstall()
  TerrainSync.Uninstall()
  WaterSync.Uninstall()
  RegionSync.Uninstall()
  BuildSync.Uninstall()
  SaveGuard.Shutdown()
  Bridge.SetSyncedPark(false)
  -- The next zoo loads now, which can stop Lua for minutes (freeze watchdog, mem_bridge.hpp).
  Bridge.SendCommand("zoo_loading", {on = "1"})
  if Bridge.Trace ~= nil then
    Bridge.Trace("zoo closed")
  end
  Bridge.Log("park manager shut down")
end

-- CLAUDE.md rules 6 & 8: sync only in offline/local parks (Sandbox, Challenge, ScenarioCareer,
-- ScenarioChallenge, WildArea). Franchise is strictly excluded (Frontier's servers own that state),
-- and so is anything else such as ScenarioEdit or the main menu's background park.
PZ2CoopManager._GetScenarioManager = function(self)
  return self.tEnvironment and self.tEnvironment:RequestInterface("Interfaces.IScenarioManager") or nil
end

PZ2CoopManager._GetGameMode = function(self)
  local scenarioManager = self:_GetScenarioManager()
  if scenarioManager == nil then
    return "none"
  end
  return tostring(scenarioManager:GetGameMode())
end

PZ2CoopManager._ReadScenarioMeta = function(self, _scenarioManager)
  local sCode, sDiff, bWild = nil, nil, false
  if _scenarioManager ~= nil then
    local bOkCode, vCode = pcall(function()
      return _scenarioManager.GetScenarioCode and _scenarioManager:GetScenarioCode()
    end)
    if bOkCode and type(vCode) == "string" and vCode ~= "" then
      sCode = vCode
    end
    local bOkDiff, vDiff = pcall(function()
      return _scenarioManager.GetGameDifficulty and _scenarioManager:GetGameDifficulty()
    end)
    if bOkDiff and type(vDiff) == "string" and vDiff ~= "" then
      sDiff = vDiff
    end
  end
  pcall(function()
    local wt = api.world and api.world.GetWorldAPIs and api.world.GetWorldAPIs().wildterritory
    if wt ~= nil and wt.IsWildTerritoryCreationEnabled ~= nil then
      bWild = wt:IsWildTerritoryCreationEnabled() == true
    end
  end)
  return sCode, sDiff, bWild
end

-- Deferred to the first Advance: all managers (ScenarioManager included) are initialised by then.
PZ2CoopManager._Start = function(self)
  self.bStarted = true
  local scenarioManager = self:_GetScenarioManager()
  local sMode = scenarioManager ~= nil and tostring(scenarioManager:GetGameMode()) or "none"
  if not Bridge.IsAllowedGameMode(sMode) then
    self.bDisabled = true
    Bridge.SetSyncedPark(false)
    Bridge.Log("park manager idle: game mode " .. sMode .. " is not synced")
    return
  end
  -- Respect vanilla DLC ownership checks (CLAUDE.md rule 8: never unlock or bypass DLC checks).
  local bDlcBlocked = false
  pcall(function()
    if scenarioManager.IsDLCBlockingParkLoad ~= nil and scenarioManager:IsDLCBlockingParkLoad() == true then
      bDlcBlocked = true
    end
  end)
  if bDlcBlocked then
    self.bDisabled = true
    Bridge.SetSyncedPark(false)
    self:_Notify("Missing required DLC for this scenario", "Red")
    Bridge.Log("park manager idle: DLC blocks park load for mode " .. sMode)
    return
  end
  self.sGameMode = sMode
  self.sScenarioCode, self.sGameDifficulty, self.bIsWildArea = self:_ReadScenarioMeta(scenarioManager)
  Bridge.SetSyncedPark(true)
  s_tActive = self
  self.bDeactivated = false
  if Bridge.SetCrashContext ~= nil then
    Bridge.SetCrashContext({
      ver = Bridge.GetModVersion and Bridge.GetModVersion() or "",
      mode = sMode or "",
      scenario = self.sScenarioCode or "",
      tool = "",
    })
  end
  SaveGuard.OnParkStart()
  self.fnBridgeHandler = function(_tMsg)
    BuildSync.SetSender(_tMsg.nSender, type(_tMsg.tData) == "table" and _tMsg.tData.q or nil)
    local bOk, sError
    if Bridge.Xpcall ~= nil then
      bOk, sError = Bridge.Xpcall("message:" .. tostring(_tMsg.nType or (_tMsg.tData and _tMsg.tData.event)),
        self._OnMessage, self, _tMsg)
    else
      bOk, sError = pcall(self._OnMessage, self, _tMsg)
    end
    BuildSync.SetSender(nil)
    if not bOk then
      self:_LogError("message " .. tostring(_tMsg.nType or (_tMsg.tData and _tMsg.tData.event)), sError)
    end
  end
  Bridge.SetHandler(self.fnBridgeHandler)
  BuildSync.Install(function()
    self.bLedgerDirty = true
  end)
  BuildSync.SetRepairListener(function(_sWhat, _nSender, _bOwn, _tArea)
    self:_OnRepairNeeded(_sWhat, _nSender, _bOwn, _tArea)
  end)
  if BuildSync.SetUndoBlockedListener ~= nil then
    BuildSync.SetUndoBlockedListener(function(_sMsg)
      self:_NotifyRepair("undo", _sMsg)
    end)
  end
  Bridge.SetWaitingQuery(function(_nSlot)
    local a, b = BuildSync.LowestWaiting(_nSlot), TerrainSync.LowestWaiting(_nSlot)
    return a ~= nil and b ~= nil and math.min(a, b) or a or b
  end)
  ConflictSync.Reset()
  DriftSync.Reset()
  Bridge.SetEditListener(function(_nSlot, _nType, _d)
    ConflictSync.OnEdit(_nSlot, _nType, _d)
    if type(_d.x0) == "number" then
      DriftSync.NoteArea(_d)
    elseif type(_d.x) == "number" then
      DriftSync.NoteArea({x0 = _d.x, x1 = _d.x, z0 = _d.z, z1 = _d.z})
    end
  end)
  Bridge.SetForgetListener(function(_nSlot)
    ConflictSync.ForgetSlot(_nSlot)
    DriftSync.ForgetSlot(_nSlot)
  end)
  self.fnResyncRequestListener = function()
    local nDropped = BuildSync.ResetTransient ~= nil and BuildSync.ResetTransient() or 0
    if RegionSync.ResetTransient ~= nil then
      RegionSync.ResetTransient()
    end
    if nDropped > 0 then
      Bridge.Log("resync: dropped " .. tostring(nDropped) .. " queued pre-resync job(s) on guest request")
    end
  end
  if Bridge.SetResyncRequestListener ~= nil then
    Bridge.SetResyncRequestListener(self.fnResyncRequestListener)
  end
  ConflictSync.SetReportListener(function(_tSlots, _sWhat)
    self:_OnDifference(_tSlots, _sWhat)
  end)
  RegionSync.Install()
  WaterSync.Install()
  TerrainSync.Install()
  StaffSync.Install()
  AnimalSync.Install()
  MobSync.Install()
  VisitorSync.Install()
  PhysicsSync.Install()
  ResearchSync.Install()
  OpenSync.Install()
  ParkSync.Install()
  EducationSync.Install()
  CareerSync.Install(self.tEnvironment)
  Presence.Install()
  Actions.Install()
  Vehicles.Install()
  self:_RegisterProbes()
  -- Host switched to a new park (e.g. next Career campaign zoo from the Conservation Map) while a peer is
  -- still connected: re-send handshake metadata + baseline save once the new park settles so the friend follows.
  if Bridge.GetRole() == "host" and Bridge.IsPeerConnected() then
    self.nAutoBaselineTimer = 1.5
  elseif Bridge.GetRole() == "client" and Bridge.IsPeerConnected() then
    Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "guest_ready"})
    if Bridge.IsStrictGuest ~= nil and Bridge.IsStrictGuest() then
      self.nGuestSpawnDelay = 0.4
    end
  end
  Bridge.Log("park manager started (" .. sMode ..
    (self.sScenarioCode and (" scenario=" .. self.sScenarioCode) or "") ..
    (self.bIsWildArea and " wild=true" or "") ..
    "), role=" .. Bridge.GetRole() .. " connected=" .. tostring(Bridge.IsPeerConnected()) ..
    " guestWorld=" .. tostring(Bridge.IsGuestWorld()))
end

-- PZ2 keeps one park environment and loads parks into it (the menu background is a park too), so these
-- lifecycle calls mark park changes. A newly loaded park needs a fresh build snapshot.
PZ2CoopManager.Activate = function(self)
  Bridge.Log("park manager Activate")
  if self.bDeactivated and self.fnBridgeHandler ~= nil then
    self.bDeactivated = false
    local scenarioManager = self:_GetScenarioManager()
    local sMode = scenarioManager ~= nil and tostring(scenarioManager:GetGameMode()) or "none"
    if not Bridge.IsAllowedGameMode(sMode) then
      self.bDisabled = true
      Bridge.SetSyncedPark(false)
      Bridge.Log("park manager Activate idle: game mode " .. sMode .. " is not synced")
      return
    end
    self.bDisabled = false
    self.sScenarioCode, self.sGameDifficulty, self.bIsWildArea = self:_ReadScenarioMeta(scenarioManager)
    if Bridge.SetCrashContext ~= nil then
      Bridge.SetCrashContext({
        ver = Bridge.GetModVersion and Bridge.GetModVersion() or "",
        mode = sMode or "",
        scenario = self.sScenarioCode or "",
        tool = "",
      })
    end
    s_tActive = self
    Bridge.SetSyncedPark(true)
    SaveGuard.OnParkStart()
    SaveGuard.SyncAutosaveState()
    Bridge.SetHandler(self.fnBridgeHandler)
    if Bridge.SetResyncRequestListener ~= nil and self.fnResyncRequestListener ~= nil then
      Bridge.SetResyncRequestListener(self.fnResyncRequestListener)
    end
    -- Returning from an in-zoo hub (Trade Center / Animal Market / Research / Conservation Map) re-activates
    -- the exact same live park: never force a baseline save resend or teleport the guest (NET-06).
    local bFromHub = Bridge.WasLastResumeFromHub ~= nil and Bridge.WasLastResumeFromHub()
    if Presence.OnParkActivate ~= nil then
      Presence.OnParkActivate(bFromHub)
    end
    if bFromHub then
      Bridge.Log("park manager Activate: resumed from in-zoo hub (same park, no baseline resend)")
    elseif Bridge.GetRole() == "host" and Bridge.IsPeerConnected() then
      self.nAutoBaselineTimer = 1.5
    elseif Bridge.GetRole() == "client" and Bridge.IsPeerConnected() then
      Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "guest_ready"})
      if Bridge.IsStrictGuest ~= nil and Bridge.IsStrictGuest() then
        self.nGuestSpawnDelay = 0.4
      end
    end
  end
end

PZ2CoopManager.Deactivate = function(self)
  Bridge.Log("park manager Deactivate")
  -- Returning to StartScreenEnvironment only deactivates DarwinEnvironment (no Shutdown): release
  -- Bridge's park handler so a subsequent main-menu rejoin routes the host's save via sMenuLoad (NET-03/CAR-01).
  self.bDeactivated = true
  self.sLoadFile = nil
  self.nLoadAge = 0
  self.nReturnToMenuTimer = nil
  if self.saveJob ~= nil then
    self:_EndSaveJob()
  end
  VisitorSync.ResetSnapshot()
  MobSync.ResetSnapshot()
  if s_tActive == self then
    s_tActive = nil
  end
  Bridge.SetHandler(nil)
  if Bridge.SetResyncRequestListener ~= nil then
    Bridge.SetResyncRequestListener(nil)
  end
  Bridge.SetSyncedPark(false)
end

PZ2CoopManager.ParkReset = function(self)
  Bridge.Log("park manager ParkReset")
  BuildSync.ResetSnapshot()
  if BuildSync.ResetTransient ~= nil then
    BuildSync.ResetTransient()
  end
  if RegionSync.ResetSnapshot ~= nil then
    RegionSync.ResetSnapshot()
  elseif RegionSync.ResetTransient ~= nil then
    RegionSync.ResetTransient()
  end
  WaterSync.ResetSnapshot()
  TerrainSync.ResetSnapshot()
  MobSync.ResetSnapshot()
  VisitorSync.ResetSnapshot()
  PhysicsSync.ResetSnapshot()
  StaffSync.ResetSnapshot()
  AnimalSync.ResetSnapshot()
  ResearchSync.ResetSnapshot()
  OpenSync.ResetSnapshot()
  ParkSync.ResetSnapshot()
  EducationSync.ResetSnapshot()
  CareerSync.ResetSnapshot()
end

PZ2CoopManager.WorldLoad = function(self, _tLoad, _nLoadedVersion)
  Bridge.Log("park manager WorldLoad version=" .. tostring(_nLoadedVersion))
  BuildSync.ResetSnapshot()
  if BuildSync.ResetTransient ~= nil then
    BuildSync.ResetTransient()
  end
  if RegionSync.ResetSnapshot ~= nil then
    RegionSync.ResetSnapshot()
  elseif RegionSync.ResetTransient ~= nil then
    RegionSync.ResetTransient()
  end
  WaterSync.ResetSnapshot()
  TerrainSync.ResetSnapshot()
  MobSync.ResetSnapshot()
  VisitorSync.ResetSnapshot()
  PhysicsSync.ResetSnapshot()
  StaffSync.ResetSnapshot()
  AnimalSync.ResetSnapshot()
  ResearchSync.ResetSnapshot()
  OpenSync.ResetSnapshot()
  ParkSync.ResetSnapshot()
  EducationSync.ResetSnapshot()
  CareerSync.ResetSnapshot()
  Presence.Reset()
  Actions.Reset()
  Vehicles.Reset()
end

-- Errors inside environment phases are otherwise invisible in retail; each distinct one is logged once.
PZ2CoopManager._LogError = function(self, _sWhere, _sError)
  local sKey = _sWhere .. tostring(_sError)
  if not self.tLoggedErrors[sKey] then
    self.tLoggedErrors[sKey] = true
    Bridge.Log("error in " .. _sWhere .. ": " .. tostring(_sError))
  end
end

PZ2CoopManager.Advance = function(self, _nDeltaTime)
  if not self.bAdvanceSeen then
    self.bAdvanceSeen = true
    Bridge.Log("park manager first Advance")
  end
  if self.bDisabled then
    return
  end
  local bOk, sError = pcall(self._Advance, self)
  if not bOk then
    self:_LogError("Advance", sError)
  end
end

PZ2CoopManager._Advance = function(self)
  if not self.bStarted then
    if Bridge.IsStartScreenActive() then
      if not self.bLoggedMenu then
        self.bLoggedMenu = true
        Bridge.Log("park manager waiting: start screen is up (menu background park)")
      end
      return
    end
    self:_Start()
    return
  end
  local nDt = api.time.GetDeltaTimeUnscaled()
  -- Proves the manager is still running, so a silent diag.log means "nothing happened", not "mod stopped".
  self.nHeartbeat = (self.nHeartbeat or 0) + nDt
  if self.nHeartbeat >= c_nHeartbeatInterval then
    self.nHeartbeat = 0
    Bridge.Log("alive: role=" .. Bridge.GetRole() .. " " .. BuildSync.Summary())
  end
  if Bridge.SetCrashContext ~= nil and BuildSync.GetTool ~= nil then
    Bridge.SetCrashContext({tool = tostring(BuildSync.GetTool() or "")})
  end
  SaveGuard.SyncAutosaveState()
  InstallVanillaHooks()
  if self.nSpeedRequestHold > 0 then
    self.nSpeedRequestHold = self.nSpeedRequestHold - nDt
  end
  if (self.nTodRequestHold or 0) > 0 then
    self.nTodRequestHold = self.nTodRequestHold - nDt
  end
  BuildSync.Update(nDt, Bridge.GetRole() ~= "none")
  RegionSync.Update(nDt, Bridge.GetRole() ~= "none")
  WaterSync.Update(nDt, Bridge.GetRole() ~= "none")
  TerrainSync.Update(nDt, Bridge.GetRole() ~= "none")
  ConflictSync.Update(nDt)
  DriftSync.Update(nDt)
  local tPromoted = Bridge.TakePromotedEditors and Bridge.TakePromotedEditors()
  if tPromoted then
    self:_OnDifference(tPromoted, "built as a guest")
  end
  StaffSync.Update(nDt, Bridge.GetRole() ~= "none")
  AnimalSync.Update(nDt, Bridge.GetRole() ~= "none")
  MobSync.Update(nDt)
  VisitorSync.Update(nDt)
  PhysicsSync.Update(nDt)
  ResearchSync.Update(nDt, Bridge.GetRole() ~= "none")
  OpenSync.Update(nDt, Bridge.GetRole() ~= "none")
  ParkSync.Update(nDt, Bridge.GetRole() ~= "none")
  EducationSync.Update(nDt, Bridge.GetRole() ~= "none")
  CareerSync.Update(nDt, Bridge.GetRole() ~= "none")
  Presence.Update(nDt, Bridge.GetRole() ~= "none")
  Actions.Update(nDt, Bridge.GetRole() ~= "none")
  Vehicles.Update(nDt, Bridge.GetRole() ~= "none")
  SelfCheck.Update(nDt)
  if self.nGuestSpawnDelay ~= nil then
    if Bridge.IsStrictGuest == nil or not Bridge.IsStrictGuest() then
      self.nGuestSpawnDelay = nil
    else
      self.nGuestSpawnDelay = self.nGuestSpawnDelay - nDt
      if self.nGuestSpawnDelay <= 0 then
        self.nGuestSpawnDelay = nil
        if Presence.EnforceStrictGuestMode ~= nil then
          pcall(Presence.EnforceStrictGuestMode, true)
        end
      end
    end
  end
  if self.nAutoBaselineTimer ~= nil then
    if Bridge.GetRole() ~= "host" or not Bridge.IsPeerConnected() then
      self.nAutoBaselineTimer = nil
    else
      self.nAutoBaselineTimer = self.nAutoBaselineTimer - nDt
      if self.nAutoBaselineTimer <= 0 then
        self.nAutoBaselineTimer = nil
        Bridge.Log("host switched park while connected: sending handshake + baseline to friend")
        self:_SendHandshakeHello()
        self:_SendBaseline()
      end
    end
  end
  if self.nReturnToMenuTimer ~= nil then
    if not Bridge.IsGuestWorld() or Bridge.IsLoopback() or Bridge.IsStartScreenActive() then
      self.nReturnToMenuTimer = nil
    else
      self.nReturnToMenuTimer = self.nReturnToMenuTimer - nDt
      if self.nReturnToMenuTimer <= 0 then
        self.nReturnToMenuTimer = nil
        self:_ReturnGuestToStartScreen()
      end
    end
  end
  -- Solo test (Co-op menu "Test join"): the baseline is saved and looped back as if a friend had joined.
  if Bridge.TakeTestJoin() then
    Bridge.Log("test join: saving this zoo as the baseline a joining friend would receive")
    self:_SendBaseline()
  end
  local tResync = Bridge.TakeResync and Bridge.TakeResync()
  if tResync then
    local tNames = {}
    for nSlot, tPlayer in pairs(tResync) do
      table.insert(tNames, tPlayer.sName)
      self:_SendBaseline(nSlot)
    end
    self:_Notify("Resyncing zoo for " .. table.concat(tNames, ", ") .. "...", "Green")
    Bridge.Log("resync: host requested fresh baseline send")
  end
  self:_UpdateSaveJob(nDt)
  if self.sLoadFile ~= nil then
    self.nLoadAge = self.nLoadAge + nDt
    if IsSettled() or self.nLoadAge >= c_nLoadWait then
      local sFile = self.sLoadFile
      self.sLoadFile = nil
      Bridge.BeginLoad()
      self:_LoadBaseline(sFile)
    end
  end
  self:_UpdateLedger(nDt)
end

-- In-game HUD pop-out toast via NotificationManager.tTimelinePopOutQueue (managers.notificationmanager.lua:665).
PZ2CoopManager._Notify = function(self, _sText, _sColour)
  local sSafe = string.gsub(tostring(_sText or ""), "[|%[%]]", "")
  if sSafe == "" then
    return
  end
  Bridge.Log("notify (" .. tostring(_sColour or "default") .. "): " .. sSafe)
  local tPrefs = Bridge.GetPrefs and Bridge.GetPrefs()
  local sNotifMode = tPrefs and tPrefs.notifications or "all"
  if sNotifMode == "off" or (sNotifMode == "important" and _sColour == nil) then
    return
  end
  pcall(function()
    local nm = self.tEnvironment and self.tEnvironment:RequestInterface("Interfaces.INotificationManager")
    if nm ~= nil and type(nm.tTimelinePopOutQueue) == "table" then
      table.insert(nm.tTimelinePopOutQueue, {
        nTimeShown = 0,
        bActionable = false,
        sColour = _sColour,
        tEntry = {
          sTimelineEntryName = "VIPEntered",
          sNotificationString = "[STRING_LITERAL:Value=|" .. sSafe .. "|]",
        },
      })
    end
  end)
end

PZ2CoopManager._SendHandshakeHello = function(self)
  local tHello = {
    mode = self.sGameMode,
    scenario = self.sScenarioCode,
    diff = self.sGameDifficulty,
    wild = self.bIsWildArea == true,
    ver = Bridge.GetModVersion and Bridge.GetModVersion() or "0.6.8",
  }
  if Bridge.GetRole() == "host" or Bridge.IsLoopback() then
    local tPrefs = Bridge.GetPrefs and Bridge.GetPrefs() or nil
    tHello.htags = tPrefs ~= nil and tPrefs.host_hide_tags == true
    tHello.wspd = math.max(50, math.min(250, math.floor((tonumber(tPrefs and tPrefs.walk_speed) or 100) + 0.5)))
    tHello.sth = math.max(20, math.min(100, math.floor((tonumber(tPrefs and tPrefs.step_height) or 32) + 0.5)))
  end
  Bridge.SendPacket(c_nHandshakeHello, nil, tHello)
end

PZ2CoopManager._ScheduleReturnToMenu = function(self, _nDelaySecs, _sReason)
  if self.nReturnToMenuTimer ~= nil then
    return
  end
  self.nReturnToMenuTimer = _nDelaySecs or 2.0
  Bridge.Log("guest world disconnect (" .. tostring(_sReason) .. "): returning to main menu in " ..
    tostring(self.nReturnToMenuTimer) .. " s")
end

-- Returns a disconnected guest to the Start Screen without saving the host's zoo.
PZ2CoopManager._ReturnGuestToStartScreen = function(self)
  if not Bridge.IsGuestWorld() or Bridge.IsLoopback() or Bridge.IsStartScreenActive() then
    return
  end
  self.nReturnAttempts = self.nReturnAttempts + 1
  Bridge.Log("returning guest to start screen (host left world), attempt " .. self.nReturnAttempts)
  local bTriggered = false
  -- SaveAgent only queues a coroutine and silently does nothing while another one (coAction) is running
  -- (windows.saveagent.lua), so it is tried once; retries go straight to RequestReturnToStart.
  if self.nReturnAttempts == 1 then
    pcall(function()
      local mainHUD = GetMainHUD()
      local saveAgent = mainHUD and mainHUD.saveAgent
      if saveAgent ~= nil and saveAgent.OnPauseMenu_ReturnToStartScreen ~= nil and saveAgent.coAction == nil then
        saveAgent:OnPauseMenu_ReturnToStartScreen(mainHUD, true, false)
        bTriggered = true
      end
    end)
  end
  -- Checked again later: still in the host's world means this attempt did not take.
  if self.nReturnAttempts < 3 then
    self.nReturnToMenuTimer = 8.0
  end
  if not bTriggered then
    pcall(function()
      local tGameEnv = api.game and api.game.GetEnvironment and api.game.GetEnvironment()
      local bg = tGameEnv and tGameEnv.RequestInterface and tGameEnv:RequestInterface("Interfaces.IBackgroundWorldDataManager")
      if bg ~= nil and bg.SetupHUDForReturnToStartScreen ~= nil then
        bg:SetupHUDForReturnToStartScreen()
      end
      if api.game ~= nil and api.game.RequestReturnToStart ~= nil then
        api.game.RequestReturnToStart()
        bTriggered = true
      elseif api.world ~= nil and api.world.Activate ~= nil then
        api.world.Activate("StartScreenGlobe", false)
        bTriggered = true
      end
    end)
  end
  if not bTriggered then
    Bridge.Log("could not automatically return guest to start screen (no SaveAgent or RequestReturnToStart)")
  end
end

PZ2CoopManager._OnSessionEvent = function(self, _tEvent)
  local sEvent = _tEvent.event
  local sName = type(_tEvent.name) == "string" and _tEvent.name ~= "" and _tEvent.name or nil
  if sEvent == "peer_connected" then
    self.bMismatchNotified = false
    self.nHostSpeed = nil
    self.nReturnToMenuTimer = nil
    self:_SendHandshakeHello()
    CareerSync.OnPeerConnected()
    Vehicles.OnPeerConnected()
    SaveGuard.SyncAutosaveState()
    if Bridge.GetRole() == "host" then
      if Presence.FlushHostFlags ~= nil then
        Presence.FlushHostFlags()
      end
      self:_Notify((sName or "A friend") .. " joined your zoo", "Green")
      self:_SendBaseline(tonumber(_tEvent.slot) or -1)
    else
      self:_Notify(sName and ("Connected to " .. sName .. "'s zoo") or "Connected to host's zoo", "Green")
    end
  elseif sEvent == "peer_disconnected" then
    if _tEvent.connected == true then
      local nLeftSlot = tonumber(_tEvent.slot) or -1
      Vehicles.OnPeerDisconnected(nLeftSlot) -- the other guests are still here
      if Presence.OnPeerDisconnected ~= nil then
        Presence.OnPeerDisconnected(nLeftSlot)
      end
    else
      Vehicles.OnPeerDisconnected()
      if Presence.OnPeerDisconnected ~= nil then
        Presence.OnPeerDisconnected()
      end
      self:_ClearHostOverrides()
      self.bMismatchNotified = false
      SaveGuard.SyncAutosaveState()
    end
    local sReason = type(_tEvent.reason) == "string" and _tEvent.reason ~= "" and _tEvent.reason or nil
    local sRemoved = sReason == "banned" and "banned" or (sReason == "kicked" and "removed" or nil)
    local sRemovedSelf = sRemoved ~= nil and Bridge.GetRole() == "client" and ("The host " .. sRemoved .. " you") or nil
    if Bridge.IsGuestWorld() and not Bridge.IsLoopback() then
      local sPersist = sReason or "connection_lost"
      if Bridge.SetDisconnectReason ~= nil then
        Bridge.SetDisconnectReason(sPersist)
      end
      local sMsg = sRemovedSelf or (sReason == "host_left" and "Host left the co-op session" or "Connection to host lost")
      self:_Notify(sMsg .. " — returning to main menu", "Red")
      self:_ScheduleReturnToMenu(2.0, sPersist)
    elseif sRemovedSelf ~= nil then
      self:_Notify(sRemovedSelf, "Red")
    else
      self:_Notify((sName or "Your friend") .. (sRemoved and (" was " .. sRemoved .. " from your zoo") or " left the co-op session"), "Red")
    end
  elseif sEvent == "role_changed" then
    if _tEvent.role == "viewer" then
      self.nGuestSpawnDelay = nil
      if Presence.EnforceStrictGuestMode ~= nil then
        pcall(Presence.EnforceStrictGuestMode, false)
      end
      self:_Notify("Role changed to Guest", "Red")
    else
      self.nGuestSpawnDelay = nil
      self:_Notify("Role changed to Builder — free-cam & building unlocked", "Green")
    end
  elseif sEvent == "viewer_edit" then
    self:_Notify("You are a guest: what you build is not shared", "Red")
  elseif sEvent == "left" then
    Vehicles.OnPeerDisconnected()
    if Presence.OnPeerDisconnected ~= nil then
      Presence.OnPeerDisconnected()
    end
    self:_ClearHostOverrides()
    self.bMismatchNotified = false
    SaveGuard.SyncAutosaveState()
  elseif sEvent == "error" then
    local sCode = tostring(_tEvent.code)
    if sCode == "connection_lost" or sCode == "host_left" then
      if Bridge.IsGuestWorld() and not Bridge.IsLoopback() then
        if Bridge.SetDisconnectReason ~= nil then
          Bridge.SetDisconnectReason(sCode)
        end
        if self.nReturnToMenuTimer == nil then
          local sMsg = sCode == "host_left" and "Host left the co-op session" or "Connection to host lost"
          self:_Notify(sMsg .. " — returning to main menu", "Red")
          self:_ScheduleReturnToMenu(2.0, sCode)
        end
      else
        self:_Notify(sCode == "host_left" and "Host left the co-op session" or "Connection to host lost", "Red")
      end
    elseif sCode == "connect_failed" or sCode == "connect_timeout" then
      self:_Notify("Could not connect to host", "Red")
    elseif sCode == "zoo_transfer_failed" or sCode == "host_save_timeout" or sCode == "download_stalled" then
      if Bridge.HasHostZoo() then
        if Bridge.SetDisconnectReason ~= nil then
          Bridge.SetDisconnectReason(sCode)
        end
        self:_ScheduleReturnToMenu(2.0, sCode)
      end
      self:_Notify("Host zoo download failed", "Red")
    elseif sCode == "save_send_failed" then
      self:_Notify("Could not send your zoo to your friend", "Red")
    end
  end
end

PZ2CoopManager._OnMessage = function(self, _tMsg)
  if _tMsg.sKind == "event" then
    self:_OnSessionEvent(_tMsg.tData)
    return
  end
  if _tMsg.nType == c_nHandshakeHello then
    local sMismatch = Bridge.GetVersionMismatch and Bridge.GetVersionMismatch()
    if sMismatch ~= nil and not self.bMismatchNotified then
      self.bMismatchNotified = true
      self:_Notify("Mod version mismatch (" .. sMismatch .. ")", "Red")
    end
    return
  end
  if _tMsg.nType == c_nSaveLoadCommit and _tMsg.sFile ~= nil then
    self.sLoadFile, self.nLoadAge = _tMsg.sFile, 0
    if Bridge.IsGuestResyncPending ~= nil and Bridge.IsGuestResyncPending() then
      local nDropped = BuildSync.ResetTransient ~= nil and BuildSync.ResetTransient() or 0
      if RegionSync.ResetTransient ~= nil then
        RegionSync.ResetTransient()
      end
      if nDropped > 0 then
        Bridge.Log("resync: dropped " .. tostring(nDropped) .. " queued pre-resync job(s) on snapshot commit")
      end
    end
  elseif _tMsg.nType == c_nLedgerSync then
    self:_ApplyLedger(_tMsg.tData)
  elseif _tMsg.nType == c_nSessionPacket and type(_tMsg.tData) == "table" and _tMsg.tData.k == "session" then
    self:_OnSessionPacket(_tMsg.tData, _tMsg.nSender)
  elseif Vehicles.OnPacket(_tMsg) then
    return
  elseif Presence.OnPacket(_tMsg) then
    return
  elseif Actions.OnPacket(_tMsg) then
    return
  elseif WaterSync.OnPacket(_tMsg) then
    return
  elseif TerrainSync.OnPacket(_tMsg) then
    return
  elseif MobSync.OnPacket(_tMsg) then
    return
  elseif VisitorSync.OnPacket(_tMsg) then
    return
  elseif PhysicsSync.OnPacket(_tMsg) then
    return
  elseif StaffSync.OnPacket(_tMsg) then
    return
  elseif ResearchSync.OnPacket(_tMsg) then
    return
  elseif OpenSync.OnPacket(_tMsg) or ParkSync.OnPacket(_tMsg) or EducationSync.OnPacket(_tMsg) then
    return
  elseif CareerSync.OnPacket(_tMsg) then
    return
  elseif AnimalSync.OnPacket(_tMsg) then
    return
  elseif DriftSync.OnPacket(_tMsg) then
    return
  elseif not RegionSync.OnPacket(_tMsg) then
    BuildSync.OnPacket(_tMsg)
  end
end

-- ---- save handshake (ARCHITECTURE.md §3.A, LUA_API_MAP.md §6) ---------------------------------------
-- ponytail: assumes SaveParkToFile / RequestLoadParkFromFile accept Bridge.GetPrefix() paths and land in
-- the DLL's folder. diag.log's file hook shows the real path on first use.
-- Asks for a save for one guest (nil = all of them). Requests made while one is being written share the next one.
PZ2CoopManager._SendBaseline = function(self, _nSlot)
  self.tBaselineTo = self.tBaselineTo or {}
  for nSlot, tPlayer in pairs((Bridge.GetPlayers())) do
    if nSlot > 0 and (_nSlot == nil or _nSlot == nSlot) then
      self.tBaselineTo[nSlot] = tPlayer.sId
    end
  end
end

PZ2CoopManager._StartSaveJob = function(self)
  local tTo = self.tBaselineTo
  self.tBaselineTo = nil
  if next(tTo) == nil and not Bridge.IsLoopback() then
    Bridge.Log("baseline save not needed: no guest to send it to")
    return
  end
  -- Recipients still here, as a mask (bit n = slot n), and their names.
  local Recipients = function()
    local nTo, tNames = 0, {}
    local tPlayers = Bridge.GetPlayers()
    for nSlot, sId in pairs(tTo) do
      if tPlayers[nSlot] ~= nil and tPlayers[nSlot].sId == sId then
        nTo = nTo + (1 << nSlot)
        table.insert(tNames, tPlayers[nSlot].sName)
      end
    end
    return nTo, table.concat(tNames, ", ")
  end
  self.nSaveTo = Recipients()
  self.nSaveAge = 0
  if self.nSaveTo == 0 and not Bridge.IsLoopback() then
    return -- left again
  end
  self.saveJob = coroutine.create(function()
    Bridge.Log("join: StartSaveJob begin mask=" .. tostring(self.nSaveTo))
    if Bridge.SetHostJoinStage ~= nil then
      Bridge.SetHostJoinStage(self.nSaveTo, "waiting_settle", true)
    end
    Bridge.StartFence(self.nSaveTo)
    local bNotified = false
    while not (Bridge.IsFenced() and IsSettled()) do
      local nTo, sNames = Recipients()
      if nTo == 0 and not Bridge.IsLoopback() then
        Bridge.Log("baseline save not needed: the guest left")
        return
      end
      if self.nSaveAge >= c_nJoinWaitLimit then
        self:_Notify("Could not send your zoo to " .. sNames .. ": edits were still waiting", "Red")
        Bridge.Log("baseline save given up after " .. c_nJoinWaitLimit .. " s: fenced=" .. tostring(Bridge.IsFenced()))
        return
      end
      if not bNotified and self.nSaveAge >= c_nJoinWaitNotice then
        bNotified = true
        self:_Notify(sNames .. " is waiting for your zoo: finish what you are placing", nil)
      end
      coroutine.yield()
    end
    local parkLoadSaveManager = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
    if Bridge.SetHostJoinStage ~= nil then
      Bridge.SetHostJoinStage(self.nSaveTo, "saving", true)
    end
    Bridge.Log("join: saving baseline park for mask=" .. tostring(self.nSaveTo))
    Bridge.HoldEdits()
    local tBase = Bridge.GetBase()
    local bOk, sResult = parkLoadSaveManager:SaveParkToFile(Bridge.GetPrefix() .. c_sBaselineName, false, true)
    Bridge.Log("baseline save ok=" .. tostring(bOk) .. " result=" .. tostring(sResult))
    if bOk then
      local nTo = Recipients() -- may have left while saving
      if nTo ~= 0 or Bridge.IsLoopback() then
        if Bridge.SetHostJoinStage ~= nil then
          Bridge.SetHostJoinStage(nTo, "sending", true, 0, 0)
        end
        Bridge.Log("join: sending baseline park to mask=" .. tostring(nTo))
        Bridge.SendPacket(c_nSaveChunkData, c_sBaselineName .. ".bin", {to = nTo})
        -- Which edits that save holds, and the host's vehicle speed multiplier (a setting, not in the save).
        local tPrefs = Bridge.GetPrefs()
        local nVspd = tonumber(tPrefs and tPrefs.veh_speed) or 100
        -- Room flags too (also re-sent every second as "hostflags"), so the guest has them from its first frame.
        local bTags = tPrefs ~= nil and tPrefs.host_hide_tags == true
        local nWspd = math.max(50, math.min(250, math.floor((tonumber(tPrefs and tPrefs.walk_speed) or 100) + 0.5)))
        local nSth = math.max(20, math.min(100, math.floor((tonumber(tPrefs and tPrefs.step_height) or 32) + 0.5)))
        for nSlot in pairs(tTo) do
          Bridge.SendPacket(c_nSessionPacket, nil,
            {k = "session", op = "base", slot = nSlot, b = tBase, vspd = nVspd, htags = bTags, wspd = nWspd, sth = nSth})
        end
        if Bridge.IsLoopback() then -- solo test: the looped-back "guest" takes the multiplier as a guest would
          Bridge.SendPacket(c_nSessionPacket, nil,
            {k = "session", op = "base", slot = 0, vspd = nVspd, htags = bTags, wspd = nWspd, sth = nSth})
        end
        self.bLedgerDirty = true
        self.nSaveTo = 0 -- sent: nothing to take back
        local bAll = true
        for nSlot in pairs((Bridge.GetPlayers())) do
          bAll = bAll and (nSlot == 0 or tTo[nSlot] ~= nil)
        end
        for nSlot in pairs(tTo) do
          Bridge.ClearRepair(nSlot)
          DriftSync.ForgetSlot(nSlot)
        end
        if bAll then
          Bridge.ClearHostMissing() -- nobody has those edits any more
          DriftSync.ClearSkips()
        end
      end
    end
  end)
end

-- Also when the save failed or the park closes: everything that waited goes on, and the recipients learn of a failure.
PZ2CoopManager._EndSaveJob = function(self)
  local bRan = self.saveJob ~= nil
  self.saveJob = nil
  if bRan and (self.nSaveTo or 0) ~= 0 then
    if Bridge.SetHostJoinStage ~= nil then
      Bridge.SetHostJoinStage(self.nSaveTo, nil, true)
    end
    Bridge.SendCommand("save_fail", {to = self.nSaveTo})
  end
  self.nSaveTo = 0
  Bridge.ReleaseEdits() -- after the save packet
  if bRan then
    Bridge.EndFence()
  end
end

PZ2CoopManager._UpdateSaveJob = function(self, _nDt)
  if self.saveJob == nil and self.tBaselineTo ~= nil then
    self:_StartSaveJob()
  end
  if self.saveJob == nil then
    return
  end
  self.nSaveAge = self.nSaveAge + _nDt
  local bOk, sError = coroutine.resume(self.saveJob)
  if not bOk then
    Bridge.Log("baseline job failed: " .. tostring(sError))
  end
  if not bOk or coroutine.status(self.saveJob) == "dead" then
    self:_EndSaveJob()
  end
end

-- Client: the host's park replaces ours. The world transition restarts this manager; the bridge and
-- the Steam session (in version.dll) survive it.
PZ2CoopManager._LoadBaseline = function(self, _sFile)
  if Bridge.GetRole() ~= "client" and not Bridge.IsLoopback() then
    return
  end
  local bRealClient = Bridge.GetRole() == "client" and not Bridge.IsLoopback()
  if bRealClient then
    Bridge.SetGuestWorld(true)
    SaveGuard.SyncAutosaveState()
  end
  local tGameEnv = api.game.GetEnvironment()
  local sMode = Bridge.GetHostGameMode and Bridge.GetHostGameMode() or "Sandbox"
  local sScenario = Bridge.GetHostScenarioCode and Bridge.GetHostScenarioCode() or nil
  local sDiff = Bridge.GetHostDifficulty and Bridge.GetHostDifficulty() or nil
  local bWild = Bridge.GetHostIsWildArea and Bridge.GetHostIsWildArea() == true or false
  if bRealClient then
    pcall(function()
      local nextWorld = (tGameEnv.RequestInterface ~= nil and tGameEnv:RequestInterface("Interfaces.INextWorldDataManager"))
        or tGameEnv:RequireInterface("Interfaces.INextWorldDataManager")
      if nextWorld ~= nil then
        if nextWorld.SetIsWildArea ~= nil then
          nextWorld:SetIsWildArea(bWild)
        end
        if nextWorld.SetGameMode ~= nil then
          nextWorld:SetGameMode(sMode)
        end
        if sScenario ~= nil and nextWorld.SetScenarioCode ~= nil then
          nextWorld:SetScenarioCode(sScenario)
        end
        if sDiff ~= nil and nextWorld.SetGameDifficulty ~= nil then
          nextWorld:SetGameDifficulty(sDiff)
        end
      end
    end)
  end
  if BuildSync.ResetTransient ~= nil then
    BuildSync.ResetTransient()
  end
  if RegionSync.ResetTransient ~= nil then
    RegionSync.ResetTransient()
  end
  local parkLoadSaveManager = tGameEnv:RequireInterface("Interfaces.IParkLoadSaveManager")
  local bOk, sError = parkLoadSaveManager:RequestLoadParkFromFile(_sFile)
  Bridge.Log("loading host baseline (" .. sMode ..
    (sScenario and (" scenario=" .. sScenario) or "") .. ") " .. tostring(_sFile) .. ": " ..
    tostring(bOk) .. " " .. tostring(sError))
end

-- ---- host-authoritative ledger + simulation speed (CLAUDE.md rule 5, LUA_API_MAP.md §7) -------------
PZ2CoopManager._ReadSimSpeedAndTod = function(self)
  local nSpeed = 1
  local nTod = 0
  pcall(function()
    local worldScript = api.world.GetScript(api.world.GetActive())
    local mainHUD = worldScript and worldScript.GetHUD and worldScript:GetHUD()
    if mainHUD ~= nil and mainHUD.GetSimulationTimeSettings ~= nil then
      local tSim = mainHUD:GetSimulationTimeSettings()
      if type(tSim) == "table" then
        if tSim.bPaused then
          nSpeed = 0
        else
          nSpeed = math.max(1, math.min(3, math.floor(tonumber(tSim.nTimeScaleIndex) or 1)))
        end
      end
    end
  end)
  pcall(function()
    local park = api.world.GetWorldAPIs().park
    if park ~= nil and park.GetTimeOfDay ~= nil then
      -- What the host sees: its weather-panel time override when set, else the sim clock.
      local nHour, nMinute
      if park.IsApparentTimeOfDayOverridden ~= nil and park:IsApparentTimeOfDayOverridden() and not self.bTodOverride then
        nHour, nMinute = park:GetApparentTimeOfDay()
      else
        nHour, nMinute = park:GetTimeOfDay()
      end
      if type(nHour) == "number" then
        nTod = math.max(0, math.min(23.99, nHour + (type(nMinute) == "number" and nMinute or 0) / 60.0))
      end
    end
  end)
  return nSpeed, nTod
end

PZ2CoopManager._UpdateLedger = function(self, _nDt)
  if Bridge.GetRole() ~= "host" or not (Bridge.IsPeerConnected() or Bridge.IsLoopback()) then
    return
  end
  self.nLedgerTimer = self.nLedgerTimer - _nDt
  if self.nLedgerTimer > 0 and not self.bLedgerDirty then
    return
  end
  self.nLedgerTimer = c_nLedgerInterval
  self.bLedgerDirty = false
  local money = api.world.GetWorldAPIs().money
  -- Solo test: the first looped-back ledger claims 1.00 more cash than this zoo has, so the client-side
  -- overwrite (ModifyCash delta) is exercised once; later ledgers carry the real value and change nothing.
  local nTestExtra = 0
  if Bridge.IsLoopback() and not self.bLedgerTested then
    self.bLedgerTested = true
    nTestExtra = 100
  end
  local nSpeed, nTod = self:_ReadSimSpeedAndTod()
  Bridge.SendPacket(c_nLedgerSync, nil, {
    cash = math.floor(money:GetCash() * 100 + 0.5) + nTestExtra,
    cc = math.floor(money:GetConservationCredits() + 0.5),
    speed = nSpeed,
    tod = nTod,
    t = nTestExtra > 0 and 1 or nil,
  })
  self.nLedgerCount = self.nLedgerCount + 1
  self.nLastSentSpeed = nSpeed
  local bFull = self.nLedgerCount % c_nRepEvery == 1
  if bFull then
    self:_SendReputation()
  end
  -- SIM-06: not in the ledger, the DLL packs that into a fixed struct (cash, cc, speed, tod) and drops other fields.
  local nWx, nSeason = self:_ReadSky()
  if bFull or nWx ~= self.nSentWx or math.abs((nSeason or 0) - (self.nSentSeason or 0)) > 0.02 then
    self.nSentWx, self.nSentSeason = nWx, nSeason
    Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "hostsky", wx = nWx, season = nSeason})
  end
end

-- ---- reputation (SIM-03): no setter; ParkRatingManager is Lua, the guest lays host values over its result --
PZ2CoopManager._GetRatingManager = function(self)
  return self.tEnvironment and self.tEnvironment:RequestInterface("Interfaces.IParkRatingManager") or nil
end

PZ2CoopManager._SendReputation = function(self)
  local prm = self:_GetRatingManager()
  local tRep = prm ~= nil and prm.GetReputationCategories ~= nil and prm:GetReputationCategories() or nil
  if type(tRep) ~= "table" then
    return
  end
  local tOut = {k = "session", op = "rep", est = tRep.bEstablished == true}
  for _, sField in ipairs(c_tRepFields) do
    if type(tRep[sField]) == "number" then
      tOut[sField] = tRep[sField]
    end
  end
  Bridge.SendPacket(c_nSessionPacket, nil, tOut)
end

-- _bTest: solo check, laid over this zoo although it is the host (cleared again by the autotest).
PZ2CoopManager._ApplyReputation = function(self, _tData, _bTest)
  if Bridge.GetRole() ~= "client" and not _bTest then
    return
  end
  local tRep = {bEstablished = _tData.est == true}
  for _, sField in ipairs(c_tRepFields) do
    local v = _tData[sField]
    -- Finite, sane magnitudes only (a NaN would trip vanilla's NaN repair every 5 s).
    if type(v) == "number" and v == v and v > -1e6 and v < 1e6 then
      tRep[sField] = v
    end
  end
  if tRep.nReputation == nil then
    return
  end
  if s_tHostRep == nil or _bTest then
    Bridge.Log(string.format("reputation: following host (%.3f)%s", tRep.nReputation, _bTest and " [solo test]" or ""))
  end
  s_tHostRep = tRep
  local prm = self:_GetRatingManager()
  local tLive = prm ~= nil and prm.GetReputationCategories ~= nil and prm:GetReputationCategories() or nil
  OverlayHostRep(tLive)
end

-- ---- weather + season (SIM-04, LUA_API_MAP.md §7.2): each PC rolls its own, so a guest overrides to the host's ----
local c_tWeatherTypes = {"HotSun", "TemperateSun", "ClearNight", "Cloudy", "CloudyNight", "Rain", "RainNight", "Snow",
  "SnowNight"}

-- Shown weather type and season as 0..4 through the year; nil for what this park cannot report.
PZ2CoopManager._ReadSky = function(self)
  local nWx, nSeason
  pcall(function()
    local weather = api.world.GetWorldAPIs().weather
    nWx = weather:GetCurrentWeatherTypeForUI()
  end)
  pcall(function()
    local oMonth = api.world.GetWorldAPIs().park:GetApparentTimeOfMonth()
    nSeason = oMonth:Season() + oMonth:SeasonProp()
  end)
  return nWx, nSeason
end

-- Values from the wire: false clears the override, nil leaves it alone, anything unknown is ignored.
PZ2CoopManager._SetSky = function(self, _vWx, _vSeason)
  local tAPIs = api.world.GetWorldAPIs()
  local weather, park = tAPIs.weather, tAPIs.park
  if weather ~= nil and weather.SetWeatherOverride ~= nil then
    if _vWx == false then
      weather:ClearWeatherOverride()
    elseif _vWx ~= nil then
      for _, sType in ipairs(c_tWeatherTypes) do
        if weather["WeatherType_" .. sType] == _vWx then
          weather:SetWeatherOverride(_vWx)
          break
        end
      end
    end
  end
  if park ~= nil and park.OverrideApparentTimeOfMonthFromYearProp ~= nil then
    if _vSeason == false then
      park:OverrideApparentTimeOfMonth(false)
    elseif type(_vSeason) == "number" and _vSeason >= 0 and _vSeason <= 4 then
      park:OverrideApparentTimeOfMonthFromYearProp(true, math.min(_vSeason, 3.999) / 4)
    end
  end
end

-- Guest: re-applied only on a host change or a lost override, so weather transitions are not restarted every second.
PZ2CoopManager._ApplySky = function(self, _nWx, _nSeason)
  local tAPIs = api.world.GetWorldAPIs()
  local weather, park = tAPIs.weather, tAPIs.park
  local vWx, vSeason
  if type(_nWx) == "number" and weather ~= nil and weather.IsWeatherOverriden ~= nil and
    (_nWx ~= self.nAppliedWx or not weather:IsWeatherOverriden()) then
    vWx, self.nAppliedWx = _nWx, _nWx
    Bridge.Log("sky: following host weather type " .. tostring(_nWx))
  end
  if type(_nSeason) == "number" and park ~= nil and park.IsApparentTimeOfMonthOverridden ~= nil and
    (self.nAppliedSeason == nil or math.abs(_nSeason - self.nAppliedSeason) > 0.02 or
    not park:IsApparentTimeOfMonthOverridden()) then
    vSeason, self.nAppliedSeason = _nSeason, _nSeason
    Bridge.Log("sky: following host season " .. string.format("%.2f", _nSeason))
  end
  if vWx ~= nil or vSeason ~= nil then
    Bridge.BeginApply()
    local bOk, sError = pcall(self._SetSky, self, vWx, vSeason)
    Bridge.EndApply()
    if not bOk then
      self:_LogError("sky", sError)
    end
  end
end

-- A change in the weather panel. Host: broadcast now. Friend: ask the host, or the next ledger would undo it.
PZ2CoopManager._OnLocalSkyChange = function(self, _sField, _vValue)
  if Bridge.IsApplying() or not self.bStarted or self.bDisabled then
    return
  end
  local sRole = Bridge.GetRole()
  if sRole == "host" then
    self.bLedgerDirty = true
    Bridge.Log("sky: host changed " .. _sField .. " " .. tostring(_vValue) .. ", ledger queued")
  elseif sRole == "client" and Bridge.IsPeerConnected() then
    self.nTodRequestHold = c_nSpeedRequestHold
    self.nAppliedWx, self.nAppliedSeason = nil, nil -- take the host's answer even if it equals the last one
    Bridge.Log("sky: asking host for " .. _sField .. " " .. tostring(_vValue))
    Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "sky", [_sField] = _vValue})
  end
end

PZ2CoopManager._ClearHostOverrides = function(self)
  self.tHostSky = nil
  if self.nAppliedWx ~= nil or self.nAppliedSeason ~= nil then
    self.nAppliedWx, self.nAppliedSeason = nil, nil
    pcall(self._SetSky, self, false, false)
  end
  self.nHostSpeed = nil
  s_tHostRep = nil
  if self.bTodOverride then
    self.bTodOverride = false
    pcall(function()
      api.world.GetWorldAPIs().park:OverrideApparentTimeOfDay(false)
    end)
  end
end

-- ---- game speed + time of day (SIM-01 / SIM-02) ------------------------------------------------------
-- 0 = paused, 1..3 = MainHUD time-scale index.
PZ2CoopManager._SetSimSpeed = function(self, _nSpeed)
  local mainHUD = GetMainHUD()
  if mainHUD == nil or mainHUD.ChangeSimulationSpeedSettings == nil then
    return false
  end
  Bridge.BeginApply()
  local bOk, sError = pcall(function()
    if _nSpeed == 0 then
      mainHUD:ChangeSimulationSpeedSettings(true, nil)
    else
      mainHUD:ChangeSimulationSpeedSettings(false, _nSpeed)
    end
  end)
  Bridge.EndApply()
  if not bOk then
    self:_LogError("set speed", sError)
  end
  return bOk
end

-- Any local pause / speed change (hook above). Host: broadcast now instead of within 1 s. Guest: ask the host,
-- whose next ledger then carries it to both; the guest keeps its own choice meanwhile.
PZ2CoopManager._OnLocalSpeedChange = function(self)
  if Bridge.IsApplying() or not self.bStarted or self.bDisabled then
    return
  end
  local sRole = Bridge.GetRole()
  if sRole == "host" then
    self.bLedgerDirty = true
  elseif sRole == "client" and Bridge.IsPeerConnected() then
    local nSpeed = self:_ReadSimSpeedAndTod()
    if nSpeed ~= self.nHostSpeed then
      self.nSpeedRequestHold = c_nSpeedRequestHold
      Bridge.Log("time: asking host for game speed " .. nSpeed)
      Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "speed", speed = nSpeed})
    end
  end
end

-- The weather panel's time-of-day control (MainHUD._UpdateApparentTimeOverride). A friend's change goes to the
-- host, or the next ledger would put the lighting straight back (SIM-05).
PZ2CoopManager._OnLocalTodChange = function(self, _tHud)
  if Bridge.IsApplying() or not self.bStarted or self.bDisabled then
    return
  end
  local sRole = Bridge.GetRole()
  if sRole == "host" then
    self.bLedgerDirty = true
  elseif sRole == "client" and Bridge.IsPeerConnected() then
    local nTod = false
    if _tHud.bApparentEnabled then
      nTod = (_tHud.nApparentHour or 0) + (_tHud.nApparentMinute or 0) / 60
    end
    self.nTodRequestHold = c_nSpeedRequestHold
    Bridge.Log("time: asking host for time of day " .. tostring(nTod))
    Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "tod", tod = nTod})
  end
end

-- No vanilla Lua sets the sim clock (only OverrideApparentTimeOfDay, the weather panel's lighting override), so
-- the guest's lighting follows the host while its HUD clock and sim schedule stay its own.
PZ2CoopManager._ApplyTimeOfDay = function(self, _nTod)
  local park = api.world.GetWorldAPIs().park
  if park == nil or park.OverrideApparentTimeOfDay == nil then
    return false
  end
  park:OverrideApparentTimeOfDay(true, _nTod / 24.0)
  if not self.bTodOverride then
    self.bTodOverride = true
    Bridge.Log(string.format("time: lighting follows host time of day (%.2f h)", _nTod))
  end
  return true
end

-- At most one per c_nRepairNotice seconds and kind.
PZ2CoopManager._NotifyRepair = function(self, _sKind, _sText)
  self.tRepairNoticeAt = self.tRepairNoticeAt or {}
  local nNow = api.time.GetTotalTimeUnscaled()
  if nNow - (self.tRepairNoticeAt[_sKind] or -1e9) >= c_nRepairNotice then
    self.tRepairNoticeAt[_sKind] = nNow
    self:_Notify(_sText, "Red")
  end
end

-- This zoo lacks an edit of player _nSender, or (_bOwn) one made here could not be sent. Resync copies the host's zoo, so
-- it repairs only what the host has: an edit the host lacks stays where it is, and both players are told.
PZ2CoopManager._OnRepairNeeded = function(self, _sWhat, _nSender, _bOwn, _tArea)
  local sRole = Bridge.GetRole()
  if sRole == "none" or Bridge.IsLoopback() then
    return
  end
  if _bOwn then
    self:_NotifyRepair("own", "Your change could not be shared (" .. _sWhat .. "): undo it and make it again")
    if sRole == "host" then
      Bridge.MarkRepair(nil)
    else
      Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "unsent", w = _sWhat})
    end
  elseif sRole == "client" then
    Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "repair", w = _sWhat})
    self:_NotifyRepair("lacks", "A change is missing here (" .. _sWhat .. "): ask the host to resync you")
  else
    Bridge.NoteHostMissing(_nSender, _sWhat)
    DriftSync.SkipArea(_tArea) -- known: a Resync there would remove the guests' edit
    Bridge.SendPacket(c_nSessionPacket, nil, {k = "session", op = "host_missing", slot = _nSender or 0, w = _sWhat})
    self:_NotifyRepair("host", (Bridge.GetPlayerName(_nSender or -1) or "A friend") .. "'s change could not be made here (" ..
      _sWhat .. "). A Resync would remove it for them")
  end
end

-- Host: the zoos of these players differ from its own in a way only a Resync mends.
PZ2CoopManager._OnDifference = function(self, _tSlots, _sWhat)
  for nSlot in pairs(_tSlots) do
    if nSlot > 0 and Bridge.GetPlayers()[nSlot] ~= nil then
      local bKnown = Bridge.NeedsRepair(nSlot)
      Bridge.MarkRepair(nSlot)
      if not bKnown then
        self:_Notify((Bridge.GetPlayerName(nSlot) or "A friend") .. "'s zoo differs from yours (" .. _sWhat ..
          "): resync them in the Co-op menu", "Red")
      end
    end
  end
end

local SafeWhat = function(_w)
  return type(_w) == "string" and #_w <= 40 and string.match(_w, "^[%w %(%)]+$") or "edit"
end

PZ2CoopManager._OnSessionPacket = function(self, _tData, _nSender)
  local sOp = _tData.op
  if sOp == "repair" then
    local nSlot = _nSender or 0
    if Bridge.GetRole() ~= "host" or nSlot <= 0 then
      return
    end
    local bKnown = Bridge.NeedsRepair(nSlot)
    Bridge.MarkRepair(nSlot)
    if not bKnown then -- one notice per player until it is resynced
      self:_Notify((Bridge.GetPlayerName(nSlot) or "A friend") .. " misses a change: resync them in the Co-op menu", "Red")
    end
    return
  end
  if sOp == "drift" then
    DriftSync.OnReport(_tData, _nSender, function(_tSlots, _sWhat)
      self:_OnDifference(_tSlots, _sWhat)
    end)
    return
  elseif sOp == "viewer_edit" then
    if Bridge.GetRole() == "host" and (_nSender or 0) > 0 then
      Bridge.NoteViewerEdit(_nSender)
    end
    return
  elseif sOp == "guest_ready" then
    if Bridge.GetRole() == "host" and (_nSender or 0) > 0 then
      if Bridge.SetHostJoinStage ~= nil then
        Bridge.SetHostJoinStage(_nSender, nil, false)
      end
      Bridge.Log("join: guest slot " .. tostring(_nSender) .. " is ready in zoo")
    end
    return
  elseif sOp == "resync_request" then
    -- Guest Co-op menu "Resync": the join-time snapshot again, at most once per 5 s per guest.
    local nSlot = _nSender or 0
    if Bridge.GetRole() ~= "host" or (nSlot <= 0 and not Bridge.IsLoopback()) then
      return
    end
    if not Bridge.AllowGuestResync(nSlot, api.time.GetTotalTimeUnscaled()) then
      Bridge.Log("resync: guest slot " .. nSlot .. " asked again within 5 s, ignored")
      return
    end
    self:_Notify((Bridge.GetPlayerName(nSlot) or "A friend") .. " asked for a resync: sending your zoo...", "Green")
    Bridge.Log("resync: guest slot " .. nSlot .. " asked for a fresh baseline")
    self:_SendBaseline(nSlot)
    return
  end
  if sOp == "unsent" then
    if Bridge.GetRole() == "host" and (_nSender or 0) > 0 then
      Bridge.NoteHostMissing(_nSender, SafeWhat(_tData.w))
      self:_NotifyRepair("host", (Bridge.GetPlayerName(_nSender) or "A friend") .. " has a change that is missing here (" ..
        SafeWhat(_tData.w) .. "). A Resync would remove it for them")
    end
    return
  elseif sOp == "host_missing" then
    local _, nSelf = Bridge.GetPlayers()
    if Bridge.GetRole() == "client" and nSelf ~= nil and tonumber(_tData.slot) == nSelf then
      self:_NotifyRepair("missing", "The host could not make your change (" .. SafeWhat(_tData.w) ..
        "). A Resync removes it: undo it and make it again")
    end
    return
  end
  if sOp == "speed" or sOp == "tod" or sOp == "sky" then
    -- Guest -> host request (host's speed_control, or sky_control for time/weather).
    if Bridge.GetRole() ~= "host" then
      return
    end
    local tPrefs = Bridge.GetPrefs and Bridge.GetPrefs()
    local sControl = tPrefs and tPrefs[sOp == "speed" and "speed_control" or "sky_control"] or "builders"
    if sControl == "host" and (_nSender or 0) > 0 then
      return
    end
    if sControl == "builders" and (_nSender or 0) > 0 then
      local tPlayers = Bridge.GetPlayers and Bridge.GetPlayers()
      local tSender = tPlayers and tPlayers[_nSender]
      if tSender ~= nil and tSender.sRole == "viewer" then
        return
      end
    end
    if sOp == "sky" then
      Bridge.Log("sky: friend set weather " .. tostring(_tData.wx) .. " season " .. tostring(_tData.season))
      Bridge.BeginApply()
      local bOk, sError = pcall(self._SetSky, self, _tData.wx, _tData.season)
      Bridge.EndApply()
      if not bOk then
        self:_LogError("sky", sError)
      end
      self.bLedgerDirty = true
      return
    end
    if sOp == "tod" then
      local nTod = tonumber(_tData.tod)
      local park = api.world.GetWorldAPIs().park
      if park == nil or park.OverrideApparentTimeOfDay == nil or
        (_tData.tod ~= false and (nTod == nil or nTod < 0 or nTod >= 24)) then
        return
      end
      Bridge.Log("time: friend set time of day " .. tostring(_tData.tod))
      Bridge.BeginApply()
      if nTod == nil then
        pcall(park.OverrideApparentTimeOfDay, park, false)
      else
        pcall(park.OverrideApparentTimeOfDay, park, true, nTod / 24.0)
      end
      Bridge.EndApply()
      self.bLedgerDirty = true
      return
    end
    local nSpeed = tonumber(_tData.speed)
    if nSpeed == nil then
      return
    end
    nSpeed = math.floor(nSpeed + 0.5)
    if nSpeed < 0 or nSpeed > 3 then
      return
    end
    Bridge.Log("time: friend set game speed " .. nSpeed)
    self:_SetSimSpeed(nSpeed)
    self.bLedgerDirty = true
  elseif sOp == "rep" then
    self:_ApplyReputation(_tData, false)
  elseif sOp == "hostsky" then
    self.tHostSky = {wx = _tData.wx, season = _tData.season} -- applied with the next ledger (1 Hz)
  elseif sOp == "relocate" then
    local _, nSelf = Bridge.GetPlayers()
    local nTargetSlot = tonumber(_tData.slot)
    local bForMe = (Bridge.GetRole() == "client" and nSelf ~= nil and nTargetSlot == nSelf) or
      (Bridge.IsLoopback() and (nTargetSlot == nil or nTargetSlot == 0 or nTargetSlot == nSelf))
    if not bForMe then
      return
    end
    local nX = tonumber(_tData.x)
    local nY = tonumber(_tData.y)
    local nZ = tonumber(_tData.z)
    local nYaw = tonumber(_tData.yaw) or 0
    if nX == nil or nY == nil or nZ == nil then
      return
    end
    nX, nY, nZ = nX / 100.0, nY / 100.0, nZ / 100.0
    nYaw = nYaw / 1000.0
    if nX ~= nX or nY ~= nY or nZ ~= nZ or nYaw ~= nYaw or
      math.abs(nX) > 1000 or math.abs(nY) > 1000 or math.abs(nZ) > 1000 then
      return
    end
    -- Race guard: ignore safely if currently in a vehicle.
    if Vehicles.IsLocalInVehicle ~= nil and Vehicles.IsLocalInVehicle() then
      Bridge.Log("relocate ignored: local player is in a vehicle")
      return
    end
    -- Stand up cleanly if seated.
    if Actions.GetActiveSeat ~= nil and Actions.GetActiveSeat() ~= nil then
      pcall(Actions.StandUp, true)
    end
    if Presence.TeleportToPoint ~= nil and Presence.TeleportToPoint(nX, nY, nZ, nYaw) then
      self:_Notify("Host moved you")
    end
    return
  elseif sOp == "host_left_world" then
    if Bridge.IsGuestWorld() and not Bridge.IsLoopback() then
      self:_ClearHostOverrides()
      self:_Notify("Host returned to the main menu — returning to main menu", "Red")
      self:_ScheduleReturnToMenu(2.0, "host left world")
    end
  end
end

-- Conservation Credits are whole numbers with a setter (windows.sandboxoptionsmenu.lua:745, components.vipdatamanager.lua:191).
PZ2CoopManager._ApplyCredits = function(self, _money, _nCredits)
  if type(_nCredits) ~= "number" or _nCredits ~= _nCredits or _nCredits < 0 or _nCredits > c_nMaxCredits or
      _money.SetConservationCredits == nil then
    return
  end
  local nWant = math.floor(_nCredits + 0.5)
  local nBefore = math.floor(_money:GetConservationCredits() + 0.5)
  if nBefore == nWant then
    return
  end
  Bridge.BeginApply()
  local bOk, sError = pcall(_money.SetConservationCredits, _money, nWant)
  Bridge.EndApply()
  if not self.bCreditsLogged then
    self.bCreditsLogged = true
    Bridge.Log(string.format("ledger: credits overwritten %d -> %d%s", nBefore, nWant, bOk and "" or (" FAILED: " .. tostring(sError))))
  end
end

-- There is no SetCash, so the client converges with a delta. Game speed mirrors host (0=paused, 1..3=1x/2x/5x).
PZ2CoopManager._ApplyLedger = function(self, _tData)
  if (Bridge.GetRole() ~= "client" and not Bridge.IsLoopback()) or type(_tData.cash) ~= "number" then
    return
  end
  local tWorldAPIs = api.world.GetWorldAPIs()
  local money = tWorldAPIs.money
  if not money:HasUnlimitedCash() then
    local nBefore = money:GetCash()
    -- Whole dollars: the game ignores an amount with a fraction (SYNC-04), and its 32-bit Lua numbers cannot hold the
    -- cents of a zoo with more than $167,772, so a rich host's cents arrive up to half a dollar off.
    local nDelta = math.floor(_tData.cash / 100 + 0.5) - math.floor(nBefore + 0.5)
    if nDelta ~= 0 then
      Bridge.BeginApply()
      money:ModifyCash(nDelta, tWorldAPIs.park.ExpenditureCategory_Rewards)
      Bridge.EndApply()
      if _tData.t == 1 or not self.bLedgerLogged then
        self.bLedgerLogged = true
        Bridge.Log(string.format("ledger: cash overwritten %.2f -> %.2f (host says %.2f)%s", nBefore, money:GetCash(),
          _tData.cash / 100, _tData.t == 1 and " [solo test +1.00]" or ""))
      end
    end
  elseif not self.bLedgerLogged then
    self.bLedgerLogged = true
    Bridge.Log("ledger: this zoo has unlimited cash, overwrite skipped (test money in a zoo with a budget)")
  end
  self:_ApplyCredits(money, _tData.cc)
  -- Mirror host simulation speed & time-of-day on real clients (never override locally during solo loopback).
  -- Re-applied whenever the guest differs (not just when the host changes), unless the guest just asked for its own.
  if Bridge.GetRole() == "client" and type(_tData.speed) == "number" then
    local nSpeed = math.floor(_tData.speed + 0.5)
    if nSpeed >= 0 and nSpeed <= 3 then
      self.nHostSpeed = nSpeed
      if self.nSpeedRequestHold <= 0 and self:_ReadSimSpeedAndTod() ~= nSpeed then
        if nSpeed ~= self.nLoggedHostSpeed then
          self.nLoggedHostSpeed = nSpeed
          Bridge.Log("time: following host game speed " .. nSpeed)
        end
        self:_SetSimSpeed(nSpeed)
      end
    end
  end
  if Bridge.GetRole() == "client" and (self.nTodRequestHold or 0) <= 0 and
    type(_tData.tod) == "number" and _tData.tod >= 0 and _tData.tod < 24 then
    local bOk, sError = pcall(self._ApplyTimeOfDay, self, _tData.tod)
    if not bOk then
      self:_LogError("time of day", sError)
    end
  end
  if Bridge.GetRole() == "client" and (self.nTodRequestHold or 0) <= 0 and self.tHostSky ~= nil then
    self:_ApplySky(self.tHostSky.wx, self.tHostSky.season)
  end
end

-- ---- message probe ---------------------------------------------------------------------------------
PZ2CoopManager._RegisterProbes = function(self)
  for _, sName in ipairs(c_tProbeTypes) do
    local nType = api.messaging[sName]
    if nType ~= nil then
      local fnReceiver = function(_tMessages)
        self:_Probe(sName, nType, _tMessages)
      end
      self.tReceivers[nType] = fnReceiver
      api.messaging.RegisterReceiver(nType, fnReceiver)
    end
  end
end

PZ2CoopManager._Probe = function(self, _sName, _nType, _tMessages)
  local nCount = self.tProbeCounts[_sName] or 0
  if nCount >= c_nProbeLimit or type(_tMessages) ~= "table" then
    return
  end
  nCount = nCount + 1
  self.tProbeCounts[_sName] = nCount
  -- PERF-01: unregister high-frequency probe listeners (e.g. MsgType_SpatialVolumeChangedMessage ~1,400/s)
  -- once their sample limit is reached so C++ stops marshaling unused Lua message tables every frame.
  if nCount >= c_nProbeLimit and _nType ~= nil and self.tReceivers[_nType] ~= nil then
    pcall(api.messaging.UnregisterReceiver, _nType, self.tReceivers[_nType])
    self.tReceivers[_nType] = nil
  end
  local tLines = {_sName}
  for i, tMessage in ipairs(_tMessages) do
    if type(tMessage) == "table" then
      for k, v in pairs(tMessage) do
        table.insert(tLines, string.format("[%d] %s = %s (%s)", i, tostring(k), tostring(v), type(v)))
      end
    else
      table.insert(tLines, string.format("[%d] %s", i, tostring(tMessage)))
    end
  end
  local sLine = table.concat(tLines, " | ")
  if #sLine > c_nProbeLineMax then
    sLine = string.sub(sLine, 1, c_nProbeLineMax) .. " ...(" .. #_tMessages .. " messages)"
  end
  Bridge.Log("probe " .. sLine)
end
