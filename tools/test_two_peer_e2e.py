#!/usr/bin/env python3
"""Two-Peer End-to-End Wire Simulator (run: python tools/test_two_peer_e2e.py).

Spins up TWO completely independent Lua VMs (Host and Guest), each running the real mod modules
(Bridge, BuildSync, RegionSync, WaterSync, StaffSync, Presence, PZ2CoopManager), connected over a
simulated Steam P2P wire that enforces:
  - real JSON serialization + deserialization on every packet (catching non-serializable tables/keys),
  - host-only enforcement (0x02, 0x03, 0x04, 0x05, 0x11, 0x31 dropped if sent by guest),
  - echo-guard enforcement (CLAUDE.md rule 2: packets >= 0x20 dropped while applying),
  - zero echo loops across both peers.

Verifies end-to-end across Host <-> Guest:
  1. Session join + in-game notifications (Green on join, Red on disconnect, partner name preserved)
  2. Host-authoritative cash ledger (0x11) overwrites guest cash
  3. Presence (0x10) + Friend Avatar (0x12) both directions with custom colour int-key fixup
  4. Water lake add + remove (0x22) Host -> Guest with zero echo back
  5. Staff hire + fire (0x30) Host -> Guest matched by SyncUUID with zero echo back
  6. Trust-boundary rejection of malformed/malicious packets from a compromised peer
"""
import json
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
MOD_DIR = ROOT / "src" / "ovl_mod"

MODULE_FILES = {
    "PZ2Coop.Bridge": "pz2coop.bridge.lua",
    "PZ2Coop.BuildSync": "pz2coop.buildsync.lua",
    "PZ2Coop.RegionSync": "pz2coop.regionsync.lua",
    "PZ2Coop.RegionSync_Logic": "pz2coop.regionsync_logic.lua",
    "PZ2Coop.WaterSync": "pz2coop.watersync.lua",
    "PZ2Coop.TerrainSync": "pz2coop.terrainsync.lua",
    "PZ2Coop.ConflictSync": "pz2coop.conflictsync.lua",
    "PZ2Coop.DriftSync": "pz2coop.driftsync.lua",
    "PZ2Coop.SelfCheck": "pz2coop.selfcheck.lua",
    "PZ2Coop.StaffSync": "pz2coop.staffsync.lua",
    "PZ2Coop.AnimalSync": "pz2coop.animalsync.lua",
    "PZ2Coop.MobSync": "pz2coop.mobsync.lua",
    "PZ2Coop.VisitorSync": "pz2coop.visitorsync.lua",
    "PZ2Coop.PhysicsSync": "pz2coop.physicssync.lua",
    "PZ2Coop.ResearchSync": "pz2coop.researchsync.lua",
    "PZ2Coop.OpenSync": "pz2coop.opensync.lua",
    "PZ2Coop.ParkSync": "pz2coop.parksync.lua",
    "PZ2Coop.EducationSync": "pz2coop.educationsync.lua",
    "PZ2Coop.CareerSync": "pz2coop.careersync.lua",
    "PZ2Coop.Avatar": "pz2coop.avatar.lua",
    "PZ2Coop.Presence": "pz2coop.presence.lua",
    "PZ2Coop.Seats": "pz2coop.seats.lua",
    "PZ2Coop.Actions": "pz2coop.actions.lua",
    "PZ2Coop.Vehicles": "pz2coop.vehicles.lua",
    "PZ2Coop.SaveGuard": "pz2coop.saveguard.lua",
    "Managers.PZ2CoopManager": "managers.pz2coopmanager.lua",
}

HOST_ONLY = {0x02, 0x03, 0x04, 0x05, 0x11, 0x31}  # docs/NETWORK_PROTOCOL.md section 3


def lua_to_py(val):
    if lupa.lua_type(val) != "table":
        return val
    keys = list(val.keys())
    if keys and all(isinstance(k, int) for k in keys):
        keys_sorted = sorted(keys)
        if keys_sorted == list(range(1, len(keys_sorted) + 1)):
            return [lua_to_py(val[k]) for k in keys_sorted]
    return {str(k): lua_to_py(v) for k, v in val.items()}


def py_to_lua(rt, val):
    if isinstance(val, list):
        t = rt.table()
        for i, item in enumerate(val, 1):
            t[i] = py_to_lua(rt, item)
        return t
    if isinstance(val, dict):
        t = rt.table()
        for k, v in val.items():
            t[k] = py_to_lua(rt, v)
        return t
    return val


PEER_HARNESS = r"""
log, outbox, calls, popouts = {}, {}, {}, {}
local function call(name, ...) table.insert(calls, {name = name, args = {...}}) end
local function vec(x, y, z)
  return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}
end

state = {
  cash = 5000.0,
  cc = 100,
  gameMode = PEER_MODE,
  scenarioCode = PEER_SCENARIO,
  gameDiff = PEER_DIFF,
  isWildArea = PEER_WILD,
  dlcBlocked = PEER_DLC_BLOCKED,
  simPaused = false,
  simSpeedIdx = 1,
  todHour = 14,
  todMinute = 30,
  camMode = "Walking",
  camPos = vec(10, 11.55, 20),
  camYPR = vec(0.5, 0, 0),
  avatarGroup = PEER_GROUP,
  lakes = {},
  staff = {},
  exhibits = {[50] = {pos = vec(40, 0, 50), animals = {}}},
  researchTiers = {Vet_Lion = 0},
  researchMaxTier = {Vet_Lion = 5},
  nextId = 100,
  transforms = {},
  hidden = {},
  autosaveSuspended = false,
  autosaveCleared = 0,
  returnedToStart = 0,
}

local receivers = {}
local tWorldAPIs = {
  money = {
    GetCash = function() return state.cash end,
    GetConservationCredits = function() return state.cc end,
    SetConservationCredits = function(_, n) state.cc = n call("SetConservationCredits", n) end,
    HasUnlimitedCash = function() return false end,
    -- The game ignores an amount with a fraction (ModifyCash(1233.92) changed nothing, two PCs 2026-12-26).
    ModifyCash = function(_, delta) if delta ~= math.floor(delta) then return end state.cash = state.cash + delta call("ModifyCash", delta) end,
  },
  park = {ExpenditureCategory_Rewards = 1, GetTimeOfDay = function() return state.todHour, state.todMinute end,
    OverrideApparentTimeOfDay = function(_, bOn, nProp) state.todOverride = bOn and nProp or nil end,
    IsApparentTimeOfDayOverridden = function() return state.todOverride ~= nil end,
    GetApparentTimeOfDay = function()
      local nMin = math.floor((state.todOverride or 0) * 1440 + 0.5)
      return nMin // 60, nMin % 60
    end,
    OverrideApparentTimeOfMonthFromYearProp = function(_, bOn, nProp) state.seasonOverride = bOn and nProp * 4 or nil end,
    OverrideApparentTimeOfMonth = function(_, bOn) if not bOn then state.seasonOverride = nil end end,
    IsApparentTimeOfMonthOverridden = function() return state.seasonOverride ~= nil end,
    GetApparentTimeOfMonth = function()
      local n = state.seasonOverride or state.season or 0
      return {Season = function() return math.floor(n) end, SeasonProp = function() return n - math.floor(n) end}
    end},
  weather = {
    WeatherType_TemperateSun = 2, WeatherType_Rain = 6, WeatherType_Snow = 8,
    SetWeatherOverride = function(_, nType) state.wxOverride = nType end,
    ClearWeatherOverride = function() state.wxOverride = nil end,
    IsWeatherOverriden = function() return state.wxOverride ~= nil end,
    GetCurrentWeatherTypeForUI = function() return state.wxOverride or state.wxNatural or 2 end,
  },
  wildterritory = {IsWildTerritoryCreationEnabled = function() return state.isWildArea == true end},
  exhibits = {
    AddAnimalToExhibit = function(_, exId, sp, bMale)
      call("AddAnimalToExhibit", exId, sp, bMale)
      if state.exhibits[exId] then
        table.insert(state.exhibits[exId].animals, {species = sp, male = bMale})
      end
    end,
    IsAnimalMale = function() return true end,
  },
  research = {
    GetPinnedResearch = function() return "Vet_Lion" end,
    GetCurrentTier = function(_, topic) return state.researchTiers[topic] or 0 end,
    IsResearchTopic = function(_, topic) return state.researchMaxTier[topic] ~= nil end,
    GetMaxTier = function(_, topic) return state.researchMaxTier[topic] or 0 end,
    SetTierForTopic = function(_, topic, tier)
      state.researchTiers[topic] = tier
      call("SetTierForTopic", topic, tier)
    end,
    ClearNotificationBlip = function(_, topic) call("ClearNotificationBlip", topic) end,
  },
  ModeHelperComponent = {GetCurrentModeName = function() return "WalkingCamera" end},
  InputManager = {GetKeyPressed = function() return false end, GetMouseInput = function() return {RawZAxis = 0} end},
  motiongraph = {SetVariable = function() end},
  bakedanimation = {RequestAllBonesForCalculate = function() end},
  model = {SetHidden = function(_, id, b) state.hidden[id] = b end},
  voxelterrain = {SphereSweep = function() return nil end},
  CameraModeManager = {
    GetVoxelTerrainID = function() return 1 end,
    GetPosYPRZoom = function() return state.camPos, state.camYPR, 10 end,
    GetCurrentModeName = function() return state.camMode end,
    GetCameraDataFinal = function() return {vCentrePos = state.camPos} end,
    RequestMode = function() end,
  },
  transform = {
    HasTransform = function(_, id) return state.transforms[id] ~= nil end,
    SetTransform = function(_, id, t) state.transforms[id] = t end,
    SetPosition = function(_, id, v)
      state.transforms[id] = {pos = v}
      if state.staff[id] then state.staff[id].pos = v end
    end,
    CalculateWorldTransform = function(_, id)
      local st = state.staff[id]
      if st then return {GetPos = function() return st.pos end, Pos = function() return st.pos end} end
      local ex = state.exhibits[id]
      if ex then return {GetPos = function() return ex.pos end, Pos = function() return ex.pos end} end
      return nil
    end,
    GetParent = function() return nil end,
  },
  billboardwidgets = {WidgetType_WidgetLabel = 7},
  spatial = {
    Flag_Path = 1,
    Flag_Exhibit = 2,
    Flag_HabitatBoundary = 524288,
    CylinderQuery = function() return {} end,
    SphereQuery = function(_, vPos, r, nFlag)
      if nFlag == 2 then
        local hits = {}
        for id, ex in pairs(state.exhibits) do
          local dx = ex.pos:GetX() - vPos:GetX()
          local dy = ex.pos:GetY() - vPos:GetY()
          local dz = ex.pos:GetZ() - vPos:GetZ()
          if dx*dx + dy*dy + dz*dz <= r*r then table.insert(hits, id) end
        end
        return hits
      end
      return {}
    end,
  },
  gameterrain = {
    GetAllLakes = function()
      local t = {}
      for id in pairs(state.lakes) do table.insert(t, id) end
      table.sort(t)
      return t
    end,
    FindLakeRefillPoint = function(_, id) return state.lakes[id] and state.lakes[id].fill end,
    GetLakeRespawnProperties = function(_, id) return state.lakes[id] and state.lakes[id].props end,
    PreviewLakeAddition = function(_, vFill, sPrefab, sSurf, sUnder, nClean, nTemp, tCol, tPart)
      state._pendingLake = {fill = vFill, props = {sPrefabName = sPrefab, sSurfaceMaterialName = sSurf,
        sUndersideMaterialName = sUnder, nCleanliness = nClean, nTemperature = nTemp,
        tColourData = tCol, tParticleData = tPart}}
      call("PreviewLakeAddition", vFill, sSurf)
    end,
    IsPreviewLakeAdditionDone = function() return true end,
    IsPreviewLakeAdditionCommitableInTheory = function() return true end,
    IsPreviewLakeAdditionCommitableInPractice = function() return true end,
    CreateLakeAddOperationFromLakePreview = function() return {kind = "add_lake"} end,
    ResetPreviewLakeAddition = function() state._pendingLake = nil end,
    FindLakesWithSphereCheck = function(_, vPos, r)
      local hits = {}
      for id, l in pairs(state.lakes) do
        local dx = l.fill:GetX() - vPos:GetX()
        local dy = l.fill:GetY() - vPos:GetY()
        local dz = l.fill:GetZ() - vPos:GetZ()
        if dx*dx + dy*dy + dz*dz <= r*r then table.insert(hits, id) end
      end
      return hits
    end,
    CreateLakeRemoveOperation = function(_, id) return {kind = "remove_lake", id = id} end,
  },
  staff = {
    GetAllStaffEntities = function()
      local t = {}
      for id in pairs(state.staff) do table.insert(t, id) end
      table.sort(t)
      return t
    end,
    GetStaffMemberType = function(_, id) return state.staff[id] and state.staff[id].type end,
    SetStaffMemberSuspended = function(_, id, b) call("SetStaffMemberSuspended", id, b) end,
    IncreasePriorityOfNearestApplicableJobInRange = function() end,
    FlexiColourStaffType_Keeper = 1,
    GetFlexiColourForStaffType = function() return {Shirt = {{vColour = state.keeperShirt or vec(0, 0, 0)}}} end,
    SetFlexiColourForStaffType = function(_, _, _, v) state.keeperShirt = v call("SetUniform") end,
    FireStaffMember = function(_, id)
      state.staff[id] = nil
      call("FireStaffMember", id)
      for _, fn in ipairs(receivers.MsgType_StaffCreatedOrDestroyedMessage or {}) do
        fn({{staffEntityID = id, bCreated = false}})
      end
    end,
  },
  scenery_group = {TryGetBuildingGroupForPart = function() end, CalculateBuildingGroupAABB = function() end},
  placement = {GetPartResourceName = function() end},
  facilities = {GetAllHabitatsEntityIDs = function() return {} end},
  editors = {CreateUndoOperationsHierarchy = function() return {} end},
}

local notificationManager = {tTimelinePopOutQueue = popouts}
local labelManager = {SetBillboardWidgetUIInfo = function() end, SetBillboardWidgetData = function() end, ClearBillboardWidgetData = function() end}
local scenarioManager = {
  GetGameMode = function() return state.gameMode end,
  GetScenarioCode = function() return state.scenarioCode end,
  GetGameDifficulty = function() return state.gameDiff end,
  IsDLCBlockingParkLoad = function() return state.dlcBlocked == true end,
}
local nextWorldDataManager = {
  SetGameMode = function(_, m) call("SetGameMode", m) end,
  SetIsWildArea = function(_, b) call("SetIsWildArea", b) end,
  SetScenarioCode = function(_, c) call("SetScenarioCode", c) end,
  SetGameDifficulty = function(_, d) call("SetGameDifficulty", d) end,
}
local parkLoadSaveManager = {
  SaveParkToFile = function(_, path) call("SaveParkToFile", path) return true, "ok" end,
  RequestLoadParkFromFile = function(_, path) call("RequestLoadParkFromFile", path) return true, "ok" end,
  ClearAutosaveSlot = function() state.autosaveCleared = state.autosaveCleared + 1 end,
  SaveParkToSlot = function() call("SaveParkToSlot") return true, "ok" end,
  SaveParkToSaveToken = function() call("SaveParkToSaveToken") return true, "ok" end,
  SelectAppropriateAutosaveSlot = function() call("SelectAppropriateAutosaveSlot") end,
}
local mainHUD = {
  GetSimulationTimeSettings = function() return {bPaused = state.simPaused, nTimeScaleIndex = state.simSpeedIdx} end,
  ChangeSimulationSpeedSettings = function(_, bPause, nIdx)
    if bPause ~= nil then state.simPaused = bPause end
    if nIdx ~= nil then state.simSpeedIdx = nIdx end
    call("ChangeSimulationSpeedSettings", state.simPaused, state.simSpeedIdx)
  end,
  saveAgent = {
    OnPauseMenu_ReturnToStartScreen = function(_, _, bSuppress, bShot)
      state.returnedToStart = state.returnedToStart + 1
      call("ReturnToStartScreen", bSuppress, bShot)
    end,
  },
}
ratingRep = {nReputation = (PEER_GROUP == "TM") and 0.62 or 0.1, nEducationRating = 0.3, bEstablished = false}
local ratingManager = {GetReputationCategories = function() return ratingRep end}
local tEnv = {
  RequestInterface = function(_, name)
    if name == "Interfaces.IParkRatingManager" then return ratingManager end
    if name == "Interfaces.INotificationManager" then return notificationManager end
    if name == "Interfaces.IScenarioManager" then return scenarioManager end
    if name == "Interfaces.INextWorldDataManager" then return nextWorldDataManager end
    if name == "Interfaces.IParkLoadSaveManager" then return parkLoadSaveManager end
    return nil
  end,
  RequireInterface = function(_, name)
    if name == "Interfaces.IUIBillboardWidgetsManager" then return labelManager end
    if name == "Interfaces.INextWorldDataManager" then return nextWorldDataManager end
    if name == "Interfaces.IParkLoadSaveManager" then return parkLoadSaveManager end
    return nil
  end,
}

local activePreview = nil
local token = {}
api = {
  world = {GetWorldAPIs = function() return tWorldAPIs end, GetActive = function() return 1 end,
    GetScript = function() return {tEnvironment = tEnv, GetHUD = function() return mainHUD end} end},
  game = {GetEnvironment = function() return tEnv end},
  player = {GetGameOwner = function() return 1 end},
  save = {
    ID_ZooAutosave = 2,
    GetIdentForSaveID = function() return "zooauto" end,
    CreateSaveSuspensionControl = function()
      return {
        SuspendAutosave = function() state.autosaveSuspended = true end,
        ResumeAutosave = function() state.autosaveSuspended = false end,
      }
    end,
  },
  api_anim = nil,
  animationcontrol = {
    SetBaseAnimation = function(id, clip) call("SetBaseAnimation", id, clip) end,
    SetPlaybackRate = function() end,
    QueueOneShotAnimation = function(id, clip) call("QueueOneShot", id, clip) end,
    ClearOneShotQueueAndForceStopOneShot = function() end,
  },
  json = {
    Stringify = function(t) return true, PY_JSON_DUMPS(t) end,
    Parse = function(s) return true, PY_JSON_LOADS(s) end,
    GetArrayMetatable = function() return {} end,
  },
  time = {GetDeltaTimeUnscaled = function() return 0.1 end, GetTotalTimeUnscaled = function() return 1 end},
  entity = {
    CreateRequestCompletionToken = function() return {} end,
    HaveRequestsCompleted = function() return true end,
    InstantiatePrefab = function(prefab, sName, tok, tr, parent, b, tProps)
      state.nextId = state.nextId + 1
      local id = state.nextId
      state.transforms[id] = tr or {}
      if type(prefab) == "string" and (prefab == "Keeper" or prefab == "Mechanic" or prefab == "Vet" or prefab == "Janitor" or prefab == "Vendor" or prefab == "Presenter") then
        state.staff[id] = {type = prefab, pos = vec(0, 0, 0)}
        for _, fn in ipairs(receivers.MsgType_StaffCreatedOrDestroyedMessage or {}) do
          fn({{staffEntityID = id, bCreated = true}})
        end
      end
      call("InstantiatePrefab", prefab, id)
      return id
    end,
    DestroyEntity = function(id) state.transforms[id] = nil end,
    FindEntityByName = function() return nil end,
  },
  undo = {
    PreviewChangeList = function(cl) activePreview = cl return token, token end,
    IsOperationComplete = function() return true end,
    CanCommitPreview = function() return true end,
    CommitPreview = function()
      if type(activePreview) == "table" then
        if activePreview.kind == "add_lake" and state._pendingLake then
          state.nextId = state.nextId + 1
          state.lakes[state.nextId] = state._pendingLake
          for _, fn in ipairs(receivers.MsgType_LakeUpdateMessage or {}) do fn({{nLakeID = state.nextId}}) end
        elseif activePreview.kind == "remove_lake" then
          state.lakes[activePreview.id] = nil
          for _, fn in ipairs(receivers.MsgType_LakeUpdateMessage or {}) do fn({{nLakeID = activePreview.id}}) end
        end
      end
      activePreview = nil
      return token
    end,
    CancelPreview = function() activePreview = nil return token end,
    Checkpoint = function() end,
    ClearHistory = function() end,
    IsPreviewingChangeList = function() return false end,
    IsBusy = function() return false end,
  },
  messaging = setmetatable({
    RegisterReceiver = function(n, fn) receivers[n] = receivers[n] or {} table.insert(receivers[n], fn) end,
    UnregisterReceiver = function() end,
  }, {__index = function(_, k) return k end}),
}

local StaffPlacementMode = {_CommitStaffMember = function() end}
local stubs = {
  Vector3 = {new = function(_, x, y, z) return vec(x, y, z) end},
  TransformQ = {Identity = {WithPos = function(_, v) return {pos = v} end},
    FromOrPos = function(q, v) return {pos = v, yaw = q.yaw} end},
  Quaternion = {Identity = {yaw = 0}, FromYawPitchRoll = function(v) return {yaw = v:GetX()} end},
  ["Environment.ModuleMutators"] = {Manager = function() return function(m) return m end end},
  ["Editors.Scenery.SceneryEditHelper"] = {},
  ["Editors.Scenery.Utils.SceneryUtils"] = {SetInitialBoundingBoxPlacement = function() end},
  ["Editors.Blueprint.BlueprintPlacementMode"] = {
    Init = function() end, Shutdown = function() end,
    OnTryCommitCheck = function() end, OnFailedCommit = function() end, FeaturePlaced = function() end,
    _GetBlueprintFileFromDatabase = function(_, id) return id == 42 and "/run/Blueprints/Test42.bp" or nil end,
  },
  ["Editors.Shared.BaseUIMode"] = {GetModeHelperEntity = function() return 1 end, SetNewMode = function() end},
  ["Editors.Shared.BaseEditMode"] = {GetModeHelperEntity = function() return 1 end, SetNewMode = function() end},
  ["Editors.Staff.StaffPlacementMode"] = StaffPlacementMode,
  ["Helpers.StaffUtils"] = {GetStaffType = function(staffAPI, id) return staffAPI:GetStaffMemberType(id) end},
  ["Components.Cameras.WalkingCamera"] = {GetDefaultWalkingHeight = function() return 1.55 end, Advance = function() end},
  ["Components.Cameras.CameraModeManager"] = {TryRequestWalkingMode = function() return true end},
  ["Editors.Vehicle.DriveVehicleUIMode"] = {SwitchCamera = function() end, TransitionIn = function() end},
  ["Database.GameDatabase"] = {
    GetPlayerKey = function() return 1 end,
    GetPlayer = function() return {GetMainAvatarData = function()
      return {tData = {version = 6, group = state.avatarGroup, actor = 1, voice = 0, variant = 2, skin = 3,
        parts = {Heads = {model = 7, custom = {colours = {[1] = 10, [2] = 20}}}},
        items = {Hats = {prefab = "Hat_Explorer"}}}}
    end} end,
    GetButtonPromptData = function() return nil end,
  },
  ["StartScreen.Shared.StartScreenAvatar"] = {
    AvatarVersionCheck = function(t) return t end,
    new = function() return {Create = function(self, tAvatar, nParent, sType)
      coroutine.yield()
      self.nAnimatedEntityID = api.entity.InstantiatePrefab("Peep_Avatar_StartScreen", "Avatar", {}, nil, nParent, true, {})
      call("AvatarBuilt", tAvatar.group, sType, tAvatar.parts and tAvatar.parts.Heads and tAvatar.parts.Heads.custom.colours[1])
    end} end,
  },
}

-- @EXTRA@
local loaded = {}
require = function(name)
  if stubs[name] then return stubs[name] end
  if loaded[name] then return loaded[name] end
  if SOURCES[name] then
    local mod
    local prevModule = module
    module = function() mod = {} return mod end
    load(SOURCES[name], name)()
    module = prevModule
    loaded[name] = mod
    return mod
  end
  error("module not stubbed: " .. name)
end

Bridge = require("PZ2Coop.Bridge")
if not PEER_REAL_BRIDGE then
  Bridge.Log = function(s) table.insert(log, s) end
end
Bridge.Open()
if not PEER_REAL_BRIDGE then
  Bridge.SendPacket = function(nType, sFile, tData)
    if nType >= 0x20 and Bridge.IsApplying() then return false end
    table.insert(outbox, {nType = nType, sFile = sFile, json = PY_JSON_DUMPS(tData or {})})
    return true
  end
  -- The DLL's fence answer; the real one runs in test_four_peer_e2e.py.
  local StartFence = Bridge.StartFence
  Bridge.StartFence = function() StartFence(0) end
end

ManagerMod = require("Managers.PZ2CoopManager")
mgr = setmetatable({}, {__index = ManagerMod})
mgr:Init({}, tEnv)
mgr:Advance(0.1) -- starts manager

function deliverEvent(tEvent)
  local s = __PZ2CoopBridgeState
  if tEvent.event == "status" then
    s.sRole = tEvent.role or s.sRole
    s.bPeerConnected = tEvent.connected == true
    Bridge.GetSession().sPartner = tEvent.partner_name
    Bridge.GetSession().sPartnerId = tEvent.partner_id
  elseif tEvent.event == "peer_connected" then
    s.bPeerConnected = true
    tEvent.slot = tEvent.slot or (s.sRole == "host" and 1 or 0)
    if tEvent.slot > 0 then -- the host's player list, as the DLL sends it before this event
      s.tPlayers = {[tEvent.slot] = {nSlot = tEvent.slot, sRole = "builder", sId = tEvent.id or "222", sName = tEvent.name or "Friend"}}
    end
  elseif tEvent.event == "peer_disconnected" then
    s.bPeerConnected = false
    s.tPlayers = nil
    Bridge.GetSession().sPartner = nil
  end
  if s.fnHandler ~= nil then
    s.fnHandler({sKind = "event", tData = tEvent})
  end
end

function deliverPacket(nType, sFile, sJson)
  local tData = PY_JSON_LOADS(sJson)
  -- Mirror Bridge.Pump handshake tracking before invoking park handler
  if nType == 0x01 and type(tData) == "table" then
    local s = __PZ2CoopBridgeState
    if Bridge.IsAllowedGameMode(tData.mode) then s.sHostMode = tData.mode end
    if type(tData.scenario) == "string" and #tData.scenario > 0 then s.sHostScenario = tData.scenario end
    if type(tData.diff) == "string" then s.sHostDifficulty = tData.diff end
    if tData.wild ~= nil then s.bHostWildArea = tData.wild == true end
    local localVer = Bridge.GetModVersion and Bridge.GetModVersion() or nil
    if type(tData.ver) == "string" and tData.ver ~= "" and localVer ~= nil and tData.ver ~= localVer then
      s.tVersionMismatch = s.tVersionMismatch or {}
      s.tVersionMismatch[0] = "peer " .. string.sub(tData.ver, 1, 16) .. " vs local " .. localVer
    elseif s.tVersionMismatch ~= nil then
      s.tVersionMismatch[0] = nil
    end
  end
  if __PZ2CoopBridgeState.fnHandler ~= nil then
    __PZ2CoopBridgeState.fnHandler({sKind = "packet", nType = nType, sFile = sFile, tData = tData})
  end
end

function tick(n)
  for _ = 1, n or 1 do mgr:Advance(0.1) end
end

function triggerLocalLakeAdd(x, y, z)
  state.nextId = state.nextId + 1
  local id = state.nextId
  state.lakes[id] = {fill = vec(x, y, z), props = {sPrefabName = "Lake", sSurfaceMaterialName = "CalmWaterSurface",
    sUndersideMaterialName = "CalmWaterUnderside", nCleanliness = 0.9, nTemperature = 22}}
  for _, fn in ipairs(receivers.MsgType_LakeUpdateMessage or {}) do fn({{nLakeID = id}}) end
  return id
end

function triggerLocalLakeRemove(id)
  state.lakes[id] = nil
  for _, fn in ipairs(receivers.MsgType_LakeUpdateMessage or {}) do fn({{nLakeID = id}}) end
end

function triggerLocalStaffHire(sType, x, y, z)
  state.nextId = state.nextId + 1
  local id = state.nextId
  state.staff[id] = {type = sType, pos = vec(x, y, z)}
  for _, fn in ipairs(receivers.MsgType_StaffCreatedOrDestroyedMessage or {}) do
    fn({{staffEntityID = id, bCreated = true}})
  end
  StaffPlacementMode._CommitStaffMember({staffEntityID = id, bCreateNew = true}, vec(x, y, z))
  return id
end

function triggerLocalStaffFire(id)
  state.staff[id] = nil
  for _, fn in ipairs(receivers.MsgType_StaffCreatedOrDestroyedMessage or {}) do
    fn({{staffEntityID = id, bCreated = false}})
  end
end

function triggerLocalResearchUnlock(sTopic, nTier)
  state.researchTiers[sTopic] = nTier
  for _, fn in ipairs(receivers.MsgType_ResearchUpdatedMessage or {}) do
    fn({{sTopic = sTopic, bOnLoad = false}})
  end
end

function triggerLocalExhibitAdd(nExhibitID, sSpecies)
  state.nextId = state.nextId + 1
  local id = state.nextId
  for _, fn in ipairs(receivers.MsgType_ExhibitAnimalAddedMessage or {}) do
    fn({{nAnimalID = id, nParentExhibitEntityID = nExhibitID, sSpecies = sSpecies}})
  end
  return id
end

function triggerLocalEmote(sId)
  local Actions = require("PZ2Coop.Actions")
  return Actions.PlayEmote(sId)
end

function drainOutbox()
  local out = outbox
  outbox = {}
  return out
end

function lakeCount()
  local n = 0
  for _ in pairs(state.lakes) do n = n + 1 end
  return n
end

function staffCount()
  local n = 0
  for _ in pairs(state.staff) do n = n + 1 end
  return n
end
"""


def make_peer(role: str, group: str, mode: str = "Sandbox", scenario=None, diff=None, wild: bool = False, dlc_blocked: bool = False,
              extra: str = "", real_bridge: bool = False):
    rt = lupa.LuaRuntime()
    sources = rt.table()
    for mod_name, filename in MODULE_FILES.items():
        sources[mod_name] = (MOD_DIR / filename).read_text(encoding="utf-8")
    rt.globals().SOURCES = sources
    rt.globals().PEER_GROUP = group
    rt.globals().PEER_MODE = mode
    rt.globals().PEER_SCENARIO = scenario
    rt.globals().PEER_DIFF = diff
    rt.globals().PEER_WILD = wild
    rt.globals().PEER_DLC_BLOCKED = dlc_blocked
    rt.globals().PY_JSON_DUMPS = lambda t: json.dumps(lua_to_py(t))
    rt.globals().PY_JSON_LOADS = lambda s: py_to_lua(rt, json.loads(s))
    rt.globals().PEER_REAL_BRIDGE = real_bridge
    rt.execute(PEER_HARNESS.replace("-- @EXTRA@", extra))
    return rt


def dll_wire(n_type, s_json):
    """The DLL packs 0x11 into LedgerSyncPayload (steam_p2p.hpp): any other ledger field never reaches the peer (SIM-06)."""
    if n_type != 0x11:
        return s_json
    return json.dumps({k: v for k, v in json.loads(s_json).items() if k in ("cash", "cc", "speed", "tod")})


def pump_wire(host, guest, rounds=10):
    sent_h, sent_g = [], []
    for _ in range(rounds):
        host.globals().tick(1)
        guest.globals().tick(1)
        for pkt in list(host.globals().drainOutbox().values()):
            n_type = int(pkt["nType"])
            s_file = pkt["sFile"]
            s_json = dll_wire(n_type, pkt["json"])
            sent_h.append((n_type, s_file, json.loads(s_json)))
            if n_type == 0x02:
                # Simulate DLL reassembling baseline save -> 0x03 load commit
                guest.globals().deliverPacket(0x03, "/run/PZ2Coop/rx_save.bin", "{}")
            else:
                guest.globals().deliverPacket(n_type, s_file and ("/run/PZ2Coop/" + s_file), s_json)
        for pkt in list(guest.globals().drainOutbox().values()):
            n_type = int(pkt["nType"])
            s_file = pkt["sFile"]
            s_json = dll_wire(n_type, pkt["json"])
            if n_type in HOST_ONLY:
                continue  # DLL enforces host-only
            sent_g.append((n_type, s_file, json.loads(s_json)))
            host.globals().deliverPacket(n_type, s_file and ("/run/PZ2Coop/" + s_file), s_json)
    return sent_h, sent_g


def main() -> int:
    host = make_peer("host", "TM")
    guest = make_peer("client", "AF")

    # Advance past 5 s startup windows on both peers
    host.globals().tick(60)
    guest.globals().tick(60)

    # 1. Connect peers: host status + peer_connected -> handshake 0x01 + baseline save + Green notifications + speed sync
    host.globals().state["cash"] = 12345.0
    host.globals().state["cc"] = 275
    host.globals().state["simSpeedIdx"] = 3  # 5x speed
    guest.globals().state["cash"] = 5000.0
    guest.globals().state["simSpeedIdx"] = 1
    host.globals().deliverEvent(py_to_lua(host, {"event": "status", "role": "host", "connected": True, "partner_name": "GuestPlayer", "partner_id": "222"}))
    guest.globals().deliverEvent(py_to_lua(guest, {"event": "status", "role": "client", "connected": True, "partner_name": "HostPlayer", "partner_id": "111"}))
    host.globals().deliverEvent(py_to_lua(host, {"event": "peer_connected", "slot": 1, "id": "222", "name": "GuestPlayer"}))
    guest.globals().deliverEvent(py_to_lua(guest, {"event": "peer_connected", "slot": 0, "id": "111", "name": "HostPlayer"}))

    sent_h, sent_g = pump_wire(host, guest, rounds=15)

    # Check handshake 0x01, notifications, baseline, ledger cash + simulation speed sync
    assert any(t == 0x01 and d.get("mode") == "Sandbox" and d.get("ver") for t, _, d in sent_h), "host handshake 0x01 missing"
    h_pop = lua_to_py(host.globals().popouts)
    g_pop = lua_to_py(guest.globals().popouts)
    assert any("GuestPlayer joined your zoo" in p["tEntry"]["sNotificationString"] for p in h_pop), f"host join notify missing: {h_pop}"
    assert any("Connected to HostPlayer's zoo" in p["tEntry"]["sNotificationString"] for p in g_pop), f"guest join notify missing: {g_pop}"

    assert any(t == 0x02 for t, _, _ in sent_h), "host never sent baseline 0x02"
    assert abs(guest.globals().state["cash"] - 12345.0) < 0.05, f"guest cash not synced: {guest.globals().state['cash']}"
    # The game's Lua numbers are 32-bit floats: a host with 4501234 sends 450123392 cents (two PCs, 2026-12-26).
    guest.globals().state["cash"] = 4500000.0
    guest.globals().deliverPacket(0x11, None, json.dumps({"cash": 450123392, "cc": 275, "speed": 3, "tod": 12}))
    assert guest.globals().state["cash"] == 4501234.0, f"a rich zoo's cash is not synced: {guest.globals().state['cash']}"
    guest.globals().state["cash"] = 12345.0
    assert guest.globals().state["cc"] == 275, f"guest credits not synced: {guest.globals().state['cc']}"
    assert host.globals().state["cc"] == 275, "the host's own credits must never be overwritten"
    assert guest.globals().state["simSpeedIdx"] == 3, f"guest sim speed not synced to 5x: {guest.globals().state['simSpeedIdx']}"
    assert any(t == 0x11 and abs(d.get("tod", 0) - 14.5) < 0.05 for t, _, d in sent_h), "time of day not carried in ledger"

    # Host pauses -> guest pauses
    host.globals().state["simPaused"] = True
    pump_wire(host, guest, rounds=12)
    assert guest.globals().state["simPaused"] is True, "guest did not pause with host"

    # Guest unpauses at 2x itself -> asks the host (0x12 k=session) -> host applies it -> both stay at 2x
    guest.globals().state["simPaused"] = False
    guest.globals().state["simSpeedIdx"] = 2
    guest_mgr = guest.globals().ManagerMod.GetActive()
    guest_mgr._OnLocalSpeedChange(guest_mgr)
    _, sent_g = pump_wire(host, guest, rounds=40)
    assert any(t == 0x12 and d.get("k") == "session" and d.get("op") == "speed" and d.get("speed") == 2
               for t, _, d in sent_g), f"guest speed request not sent: {sent_g}"
    assert host.globals().state["simPaused"] is False and host.globals().state["simSpeedIdx"] == 2,         "host did not apply the guest's speed request"
    assert guest.globals().state["simPaused"] is False and guest.globals().state["simSpeedIdx"] == 2,         "guest lost its own speed choice"

    # Guest drifts without asking (missed apply) -> the next host ledgers put it back (no "same as last time" skip)
    guest.globals().state["simSpeedIdx"] = 1
    pump_wire(host, guest, rounds=30)
    assert guest.globals().state["simSpeedIdx"] == 2, "guest speed drift not corrected by host ledger"

    # SIM-05: the friend sets the time of day in the weather panel -> the host applies it; both follow it
    guest_mgr._OnLocalTodChange(guest_mgr, guest.table_from({"bApparentEnabled": True, "nApparentHour": 21, "nApparentMinute": 0}))
    _, sent_g = pump_wire(host, guest, rounds=40)
    assert any(t == 0x12 and d.get("op") == "tod" and abs(d.get("tod", 0) - 21.0) < 0.05 for t, _, d in sent_g), f"SIM-05: no tod request: {sent_g}"
    for peer, name in ((host, "host"), (guest, "guest")):
        prop = peer.globals().state["todOverride"]
        assert prop is not None and abs(prop * 24 - 21.0) < 0.05, f"SIM-05: {name} not at 21:00: {prop}"
    guest_mgr._OnLocalTodChange(guest_mgr, guest.table_from({"bApparentEnabled": False}))
    pump_wire(host, guest, rounds=40)
    assert host.globals().state["todOverride"] is None, "SIM-05: host kept the override after the friend cleared it"
    prop = guest.globals().state["todOverride"]
    assert prop is not None and abs(prop * 24 - 14.5) < 0.05, f"SIM-05: guest did not return to host time: {prop}"

    # SIM-04: guest follows the host's weather + season; a friend's panel change goes through the host
    host.globals().state["wxNatural"] = 6
    host.globals().state["season"] = 2.5
    pump_wire(host, guest, rounds=40)
    gs = guest.globals().state
    assert gs["wxOverride"] == 6 and abs(gs["seasonOverride"] - 2.5) < 0.01, f"SIM-04: guest sky {gs['wxOverride']} {gs['seasonOverride']}"
    guest_mgr._OnLocalSkyChange(guest_mgr, "wx", 8)
    guest_mgr._OnLocalSkyChange(guest_mgr, "season", 3.0)
    pump_wire(host, guest, rounds=40)
    for peer, name in ((host, "host"), (guest, "guest")):
        st = peer.globals().state
        assert st["wxOverride"] == 8 and abs(st["seasonOverride"] - 3.0) < 0.01, f"SIM-04: {name} sky {st['wxOverride']}"
    guest_mgr._OnLocalSkyChange(guest_mgr, "wx", False)
    guest_mgr._OnLocalSkyChange(guest_mgr, "season", False)
    pump_wire(host, guest, rounds=40)
    hs = host.globals().state
    assert hs["wxOverride"] is None and hs["seasonOverride"] is None, "SIM-04: host kept the friend's override"
    assert guest.globals().state["wxOverride"] == 6, "SIM-04: guest did not return to host weather"

    # SIM-04/05 permission: sky_control alone decides time + weather; speed_control has no say
    for role, sky, allowed in (("builder", "builders", True), ("viewer", "builders", False),
                               ("builder", "host", False), ("viewer", "everyone", True)):
        host.execute(f'__PZ2CoopBridgeState.tPlayers[1].sRole = "{role}"; Bridge.GetPrefs().sky_control = "{sky}"; '
                     'Bridge.GetPrefs().speed_control = "everyone"; state.seasonOverride = nil')
        host.execute('mgr:_OnSessionPacket({k = "session", op = "sky", season = 1.5}, 1)')
        assert (host.globals().state["seasonOverride"] is not None) == allowed, f"SIM-04: {role}/{sky} season permission"
    host.execute('__PZ2CoopBridgeState.tPlayers[1].sRole = "builder"; state.seasonOverride = nil; '
                 'Bridge.GetPrefs().speed_control = "builders"; Bridge.GetPrefs().sky_control = "builders"')
    pump_wire(host, guest, rounds=40)

    # Staff uniform colour changed on one PC shows on the other, without echoing back
    host.execute("state.keeperShirt = {GetX = function() return 1 end, GetY = function() return 0.5 end, GetZ = function() return 0 end}")
    sent_h, sent_g = pump_wire(host, guest, rounds=60)
    shirt = guest.globals().state["keeperShirt"]
    assert shirt is not None and abs(shirt.GetY() - 0.5) < 0.01, "guest keeper uniform not synced"
    assert not any(d.get("op") == "colour" for _, _, d in sent_g), "uniform colour echoed back"

    # Reputation: host's ParkRatingManager values are laid over the guest's (SIM-03)
    assert abs(guest.globals().ratingRep["nReputation"] - 0.62) < 1e-9,         f"guest reputation not following host: {guest.globals().ratingRep['nReputation']}"
    assert abs(host.globals().ratingRep["nReputation"] - 0.62) < 1e-9, "host reputation was overwritten"

    # Host resync button -> sends a fresh 0x02 baseline
    host.globals().Bridge.RequestResync()
    sent_h, _ = pump_wire(host, guest, rounds=5)
    assert any(t == 0x02 for t, _, _ in sent_h), "host resync did not send baseline 0x02"

    # Check 0x12 friend avatar built on BOTH peers with JSON int-key colour fixup intact
    h_calls = lua_to_py(host.globals().calls)
    g_calls = lua_to_py(guest.globals().calls)
    assert any(c["name"] == "AvatarBuilt" and c["args"] == ["AF", "friend", 10] for c in h_calls), f"host missing guest avatar: {h_calls}"
    assert any(c["name"] == "AvatarBuilt" and c["args"] == ["TM", "friend", 10] for c in g_calls), f"guest missing host avatar: {g_calls}"

    # 2. Water lake add + remove Host -> Guest (zero echo back to Host)
    lake_id = host.globals().triggerLocalLakeAdd(15.0, 2.0, 25.0)
    sent_h, sent_g = pump_wire(host, guest, rounds=25)
    assert any(t == 0x22 and d.get("k") == "water" and d.get("op") == "add" for t, _, d in sent_h), "water add not sent"
    assert guest.globals().lakeCount() == 1, f"guest lake not created: {guest.globals().lakeCount()}"
    assert not any(t == 0x22 and d.get("k") == "water" for t, _, d in sent_g), f"guest echoed water back: {sent_g}"

    host.globals().triggerLocalLakeRemove(lake_id)
    sent_h, sent_g = pump_wire(host, guest, rounds=25)
    assert any(t == 0x22 and d.get("k") == "water" and d.get("op") == "remove" for t, _, d in sent_h), "water remove not sent"
    assert guest.globals().lakeCount() == 0, f"guest lake not removed: {guest.globals().lakeCount()}"
    assert not any(t == 0x22 and d.get("k") == "water" for t, _, d in sent_g), "guest echoed water remove"

    # 3. Staff hire + fire Host -> Guest (zero echo back)
    staff_id = host.globals().triggerLocalStaffHire("Keeper", 30.0, 0.0, 40.0)
    sent_h, sent_g = pump_wire(host, guest, rounds=15)
    assert any(t == 0x30 and d.get("k") == "staff" and d.get("op") == "hire" for t, _, d in sent_h), "staff hire not sent"
    assert guest.globals().staffCount() == 1, f"guest staff not hired: {guest.globals().staffCount()}"
    assert not any(t == 0x30 and d.get("k") == "staff" for t, _, d in sent_g), f"guest echoed staff hire: {sent_g}"

    host.globals().triggerLocalStaffFire(staff_id)
    sent_h, sent_g = pump_wire(host, guest, rounds=15)
    assert any(t == 0x30 and d.get("k") == "staff" and d.get("op") == "fire" for t, _, d in sent_h), "staff fire not sent"
    assert guest.globals().staffCount() == 0, f"guest staff not fired: {guest.globals().staffCount()}"
    assert not any(t == 0x30 and d.get("k") == "staff" for t, _, d in sent_g), "guest echoed staff fire"

    # 3b. Research tier unlock (0x30 k="research") Host -> Guest + zero echo + invalid topic rejected
    host.globals().triggerLocalResearchUnlock("Vet_Lion", 2)
    sent_h, sent_g = pump_wire(host, guest, rounds=15)
    assert any(t == 0x30 and d.get("k") == "research" and d.get("topic") == "Vet_Lion" and d.get("tier") == 2 for t, _, d in sent_h), (
        f"research unlock not sent: {sent_h}"
    )
    assert guest.globals().state["researchTiers"]["Vet_Lion"] == 2, (
        f"guest research tier not synced: {guest.globals().state['researchTiers']['Vet_Lion']}"
    )
    assert not any(t == 0x30 and d.get("k") == "research" for t, _, d in sent_g), f"guest echoed research unlock: {sent_g}"
    guest.globals().deliverPacket(0x30, None, json.dumps({"k": "research", "topic": "../../evil", "tier": 5}))
    pump_wire(host, guest, rounds=5)
    assert guest.globals().state["researchTiers"]["../../evil"] is None, "malicious research topic was applied!"

    # 3c. Exhibit animal add (0x30 k="exhibit") Host -> Guest + zero echo + invalid species rejected
    host.globals().triggerLocalExhibitAdd(50, "BoaConstrictor")
    sent_h, sent_g = pump_wire(host, guest, rounds=15)
    assert any(t == 0x30 and d.get("k") == "exhibit" and d.get("op") == "add" and d.get("s") == "BoaConstrictor" for t, _, d in sent_h), (
        f"exhibit animal add not sent: {sent_h}"
    )
    g_ex_animals = lua_to_py(guest.globals().state["exhibits"][50]["animals"])
    assert any(a["species"] == "BoaConstrictor" for a in g_ex_animals), f"guest exhibit animal not added: {g_ex_animals}"
    assert not any(t == 0x30 and d.get("k") == "exhibit" for t, _, d in sent_g), f"guest echoed exhibit add: {sent_g}"
    guest.globals().deliverPacket(0x30, None, json.dumps({"k": "exhibit", "op": "add", "s": "../bad", "x": 4000, "y": 0, "z": 5000}))
    pump_wire(host, guest, rounds=5)
    assert len(lua_to_py(guest.globals().state["exhibits"][50]["animals"])) == 1, "malicious exhibit species was added!"

    # 3d. Emote & Held Prop (0x12 k="action") Host -> Guest + zero echo + trust boundary rejects unknown IDs
    guest.execute('local P = require("PZ2Coop.Presence"); local b = P.GetFriendBody(); if b and b.tAnim then b.tAnim.bAnimated = true end')
    host.execute('require("PZ2Coop.Actions").SetPropsEnabled(true)')
    guest.execute('require("PZ2Coop.Actions").SetPropsEnabled(true)')
    assert host.globals().triggerLocalEmote("cheer") is True, "host failed to play cheer emote"
    assert host.globals().triggerLocalEmote("prop_umbrella") is True, "host failed to equip umbrella prop"
    sent_h, sent_g = pump_wire(host, guest, rounds=10)
    assert any(t == 0x12 and d.get("k") == "action" and d.get("op") == "emote" and d.get("id") == "cheer" for t, _, d in sent_h), (
        f"emote packet not sent: {sent_h}"
    )
    assert any(t == 0x12 and d.get("k") == "action" and d.get("op") == "prop" and d.get("id") == "prop_umbrella" for t, _, d in sent_h), (
        f"prop packet not sent: {sent_h}"
    )
    assert not any(t == 0x12 and d.get("k") == "action" for t, _, d in sent_g), f"guest echoed action packet: {sent_g}"
    g_calls_act = lua_to_py(guest.globals().calls)
    assert any(c["name"] == "QueueOneShot" and str(c["args"][1]).endswith("$StandReactCheer") for c in g_calls_act), (
        f"guest did not play remote cheer animation: {g_calls_act}"
    )
    assert any(
        c["name"] == "InstantiatePrefab" and isinstance(c["args"][0], dict)
        and c["args"][0].get("Children", {}).get("Prop", {}).get("Prefab") == "umbrella_blue"
        for c in g_calls_act
    ), f"guest did not spawn remote umbrella prop: {g_calls_act}"
    before_spawns = sum(1 for c in g_calls_act if c["name"] == "InstantiatePrefab")
    guest.globals().deliverPacket(0x12, None, json.dumps({"k": "action", "op": "prop", "id": "Peep_Avatar"}))
    pump_wire(host, guest, rounds=5)
    after_spawns = sum(1 for c in lua_to_py(guest.globals().calls) if c["name"] == "InstantiatePrefab")
    assert after_spawns == before_spawns, "malicious prop ID spawned a prefab!"
    host.execute('require("PZ2Coop.Actions").SetPropsEnabled(false)')
    guest.execute('require("PZ2Coop.Actions").SetPropsEnabled(false)')

    # 3e. Mod-version mismatch warning (0x01 HANDSHAKE_HELLO) -> Red notification once (deduped)
    guest.globals().deliverPacket(0x01, None, json.dumps({"mode": "Sandbox", "ver": "9.9.9-bad"}))
    guest.globals().deliverPacket(0x01, None, json.dumps({"mode": "Sandbox", "ver": "9.9.9-bad"}))
    g_pop_mm = [p for p in lua_to_py(guest.globals().popouts) if "Mod version mismatch" in p["tEntry"]["sNotificationString"]]
    assert len(g_pop_mm) == 1 and g_pop_mm[0]["sColour"] == "Red", f"version mismatch warning missing or duplicated: {g_pop_mm}"

    # 4. Trust boundary: malicious packets from compromised guest are dropped by host
    host.globals().deliverPacket(0x12, None, json.dumps({"group": "TM", "items": {"Hats": {"prefab": "../../evil"}}}))
    host.globals().deliverPacket(0x30, None, json.dumps({"k": "staff", "op": "hire", "t": "Peep_Avatar", "x": 0, "y": 0, "z": 0}))
    pump_wire(host, guest, rounds=5)
    assert host.globals().staffCount() == 0, "malicious staff prefab was spawned!"

    # 5. Disconnect notification preserves partner name + clean reconnect re-handshakes & syncs cash
    host.globals().deliverEvent(py_to_lua(host, {"event": "peer_disconnected", "slot": 1, "id": "222", "name": "GuestPlayer", "connected": False}))
    guest.globals().deliverEvent(py_to_lua(guest, {"event": "peer_disconnected", "slot": 0, "id": "111", "name": "HostPlayer", "connected": False}))
    h_pop2 = lua_to_py(host.globals().popouts)
    assert any("GuestPlayer left the co-op session" in p["tEntry"]["sNotificationString"] and p["sColour"] == "Red" for p in h_pop2), (
        f"host disconnect notify missing: {h_pop2}"
    )
    host.globals().state["cash"] = 54321.0
    host.globals().deliverEvent(py_to_lua(host, {"event": "status", "role": "host", "connected": True, "partner_name": "GuestPlayer", "partner_id": "222"}))
    guest.globals().deliverEvent(py_to_lua(guest, {"event": "status", "role": "client", "connected": True, "partner_name": "HostPlayer", "partner_id": "111"}))
    host.globals().deliverEvent(py_to_lua(host, {"event": "peer_connected", "slot": 1, "id": "222", "name": "GuestPlayer"}))
    guest.globals().deliverEvent(py_to_lua(guest, {"event": "peer_connected", "slot": 0, "id": "111", "name": "HostPlayer"}))
    sent_h_re, _ = pump_wire(host, guest, rounds=15)
    assert any(t == 0x01 for t, _, _ in sent_h_re), "reconnect did not send fresh 0x01 handshake"
    assert any(t == 0x02 for t, _, _ in sent_h_re), "reconnect did not send fresh 0x02 baseline"
    assert abs(guest.globals().state["cash"] - 54321.0) < 0.05, f"cash not synced after reconnect: {guest.globals().state['cash']}"

    # 6. Franchise lockout (CLAUDE.md rule 6): park manager stays disabled even when already in a lobby
    franchise = make_peer("host", "TM", mode="Franchise")
    assert franchise.globals().Bridge.IsSyncedPark() is False, "Franchise park must not be synced"
    franchise.globals().deliverEvent(py_to_lua(franchise, {"event": "status", "role": "client", "connected": True, "partner_name": "Host", "partner_id": "111"}))
    franchise.globals().deliverEvent(py_to_lua(franchise, {"event": "peer_connected"}))
    franchise.globals().deliverPacket(0x11, None, json.dumps({"cash": 999999.0, "cc": 9999}))
    franchise.globals().deliverPacket(0x22, None, json.dumps({"k": "water", "op": "add", "x": 100, "y": 100, "z": 100}))
    franchise.globals().deliverPacket(0x30, None, json.dumps({"k": "staff", "op": "hire", "t": "Keeper", "x": 100, "y": 0, "z": 100}))
    franchise.globals().tick(20)
    assert len(list(franchise.globals().drainOutbox().values())) == 0, "Franchise park sent packets!"
    assert abs(franchise.globals().state["cash"] - 5000.0) < 0.01, "Franchise park cash was modified by remote packet!"
    assert franchise.globals().lakeCount() == 0, "Franchise park lake was created by remote packet!"
    assert franchise.globals().staffCount() == 0, "Franchise park staff was hired by remote packet!"

    # 7. ScenarioCareer & ScenarioChallenge co-op + guest autosave suppression + DLC block respect
    sc_host = make_peer("host", "TM", mode="ScenarioCareer", scenario="Scenario_01", diff="Hard", wild=True)
    sc_guest = make_peer("client", "AF", mode="Sandbox")
    assert sc_host.globals().Bridge.IsSyncedPark() is True, "ScenarioCareer park must be synced"
    sc_host.globals().deliverEvent(py_to_lua(sc_host, {"event": "status", "role": "host", "connected": True, "partner_name": "Guest", "partner_id": "222"}))
    sc_guest.globals().deliverEvent(py_to_lua(sc_guest, {"event": "status", "role": "client", "connected": True, "partner_name": "Host", "partner_id": "111"}))
    sc_host.globals().deliverEvent(py_to_lua(sc_host, {"event": "peer_connected"}))
    sc_guest.globals().deliverEvent(py_to_lua(sc_guest, {"event": "peer_connected"}))
    sent_sh, _ = pump_wire(sc_host, sc_guest, rounds=10)
    assert any(
        t == 0x01 and d.get("mode") == "ScenarioCareer" and d.get("scenario") == "Scenario_01"
        and d.get("diff") == "Hard" and d.get("wild") is True
        for t, _, d in sent_sh
    ), f"ScenarioCareer handshake metadata missing: {sent_sh}"
    sc_guest_calls = lua_to_py(sc_guest.globals().calls)
    assert any(c["name"] == "SetGameMode" and c["args"] == ["ScenarioCareer"] for c in sc_guest_calls), f"guest mode not set: {sc_guest_calls}"
    assert any(c["name"] == "SetScenarioCode" and c["args"] == ["Scenario_01"] for c in sc_guest_calls), f"guest scenario not set: {sc_guest_calls}"
    assert any(c["name"] == "SetGameDifficulty" and c["args"] == ["Hard"] for c in sc_guest_calls), f"guest diff not set: {sc_guest_calls}"
    assert any(c["name"] == "SetIsWildArea" and c["args"] == [True] for c in sc_guest_calls), f"guest wild not set: {sc_guest_calls}"
    assert sc_guest.globals().state["autosaveSuspended"] is True, "guest autosave must be suspended in ScenarioCareer"
    assert sc_host.globals().state["autosaveSuspended"] is False, "host autosave must NOT be suspended"

    sc_chall = make_peer("host", "TM", mode="ScenarioChallenge", scenario="Timed_01", diff="Default")
    assert sc_chall.globals().Bridge.IsSyncedPark() is True, "ScenarioChallenge park must be synced"

    dlc_blocked = make_peer("client", "AF", mode="ScenarioCareer", scenario="DLC_01", dlc_blocked=True)
    assert dlc_blocked.globals().Bridge.IsSyncedPark() is False, "DLC-blocked scenario must not be synced"

    # 8. Host leaves career world -> guest receives disconnect and automatically returns to start screen without saving
    sc_guest.globals().deliverEvent(py_to_lua(sc_guest, {"event": "peer_disconnected"}))
    sc_guest.globals().tick(25)  # > 2.0 s return-to-menu timer
    assert sc_guest.globals().state["returnedToStart"] == 1, (
        f"guest stayed stuck in host career world after host left: {sc_guest.globals().state['returnedToStart']}"
    )
    sc_g_calls = lua_to_py(sc_guest.globals().calls)
    assert any(c["name"] == "ReturnToStartScreen" and c["args"] == [True, False] for c in sc_g_calls), (
        f"guest return to start screen must suppress save: {sc_g_calls}"
    )

    # 9. Host goes back to the main menu but keeps the room open -> guest is told and leaves the dead world (NET-01)
    m_host = make_peer("host", "TM")
    m_guest = make_peer("client", "AF")
    for peer, role in ((m_host, "host"), (m_guest, "client")):
        peer.globals().tick(60)
        peer.globals().deliverEvent(py_to_lua(peer, {"event": "status", "role": role, "connected": True,
                                                     "partner_name": "P", "partner_id": "1"}))
        peer.globals().deliverEvent(py_to_lua(peer, {"event": "peer_connected"}))
    pump_wire(m_host, m_guest, rounds=10)
    m_host.globals().Bridge.NoteEnvironment(py_to_lua(m_host, {}), "Environments.StartScreenEnvironment", "Activate")
    sent_mh, _ = pump_wire(m_host, m_guest, rounds=25)
    assert any(t == 0x12 and d.get("op") == "host_left_world" for t, _, d in sent_mh), "host never announced leaving its world"
    assert m_guest.globals().state["returnedToStart"] == 1, "guest stayed in the world after the host went to the menu"
    assert m_host.globals().state["returnedToStart"] == 0, "host must not be sent anywhere"

    # 10. Guest-initiated Resync drops queued pre-resync fence jobs and never replays them on first frame (ANI-02)
    r_host = make_peer("host", "TM")
    r_guest = make_peer("client", "AF")
    for peer, role in ((r_host, "host"), (r_guest, "client")):
        peer.globals().deliverEvent(py_to_lua(peer, {"event": "status", "role": role, "connected": True,
                                                     "partner_name": "P", "partner_id": "1"}))
        peer.globals().deliverEvent(py_to_lua(peer, {"event": "players", "self": 0 if role == "host" else 1,
                                                     "list": [{"slot": 0, "role": "host", "id": "111", "name": "H"},
                                                              {"slot": 1, "role": "builder", "id": "222", "name": "G"}]}))
        peer.globals().deliverEvent(py_to_lua(peer, {"event": "peer_connected", "slot": 1 if role == "host" else 0,
                                                     "id": "222" if role == "host" else "111", "name": "P"}))
    pump_wire(r_host, r_guest, rounds=10)
    r_guest.execute(r"""
      local BuildSync = require("PZ2Coop.BuildSync")
      local RegionSync = require("PZ2Coop.RegionSync")
      state.staleFenceRan = 0
      BuildSync.QueueRemote(function() state.staleFenceRan = state.staleFenceRan + 1 end, false, false, nil)
      -- Queue a stale pre-resync fence region job and initiate guest resync.
      Bridge.RequestHostResync()
    """)
    assert r_guest.globals().Bridge.IsGuestResyncPending() is True, "ANI-02: guest resync pending not set"
    # Simulate host SaveBegin + stale echoed own fence edit + SaveLoadCommit + reload WorldLoad.
    r_guest.execute(r"""
      local stateTbl = rawget(_G, "__PZ2CoopBridgeState")
      local prevUpdate = Bridge.Update
      local function inject(tMsgs)
        Bridge.Update = function() return tMsgs end
        Bridge.Pump(0.03)
        Bridge.Update = prevUpdate
      end
      inject({
        {sKind = "packet", nSender = 0, nType = 5, tData = {}},
        {sKind = "packet", nSender = 1, nType = 0x22, tData = {k = "fence", q = 1, x0 = 0, z0 = 0, x1 = 10, z1 = 10}},
        {sKind = "packet", nSender = 0, nType = 3, sFile = "/run/PZ2Coop/rx_save.bin", tData = {}},
        {sKind = "packet", nSender = 0, nType = 0x12, tData = {k = "session", op = "base", slot = 1, b = {0, 1}}},
      })
      -- Queue another stale job right before WorldLoad to prove WorldLoad drops pre-resync queued jobs too.
      local BuildSync = require("PZ2Coop.BuildSync")
      BuildSync.QueueRemote(function() state.staleFenceRan = state.staleFenceRan + 1 end, false, false, nil)
      mgr:WorldLoad({}, 1)
      Bridge.SetHandler(mgr.fnBridgeHandler)
    """)
    r_guest.globals().tick(10)
    assert r_guest.globals().state["staleFenceRan"] == 0, (
        f"ANI-02: stale pre-resync fence job replayed after snapshot reload ({r_guest.globals().state['staleFenceRan']})"
    )

    # 11. Host restarts room -> Guest returns to StartScreenEnvironment via Deactivate (no Shutdown) -> rejoins cleanly (NET-03)
    n3_guest = make_peer("client", "AF")
    n3_guest.globals().deliverEvent(py_to_lua(n3_guest, {"event": "status", "role": "client", "connected": True,
                                                         "partner_name": "Host1", "partner_id": "111"}))
    n3_guest.globals().deliverEvent(py_to_lua(n3_guest, {"event": "peer_connected", "slot": 0, "id": "111", "name": "Host1"}))
    n3_guest.globals().Bridge.SetGuestWorld(True)
    n3_guest.globals().tick(5)
    assert n3_guest.globals().Bridge.IsSyncedPark() is True
    # Return to StartScreenEnvironment: Cobra calls DarwinEnvironment:Deactivate (NOT Shutdown), then StartScreenEnvironment:Activate.
    n3_guest.execute(r"""
      mgr:Deactivate()
      local startEnv = {}
      Bridge.NoteEnvironment(startEnv, "Environments.StartScreenEnvironment", "Activate")
    """)
    assert n3_guest.globals().Bridge.IsSyncedPark() is False, "NET-03: Deactivate must clear IsSyncedPark"
    assert n3_guest.globals().Bridge.HasHostZoo() is False, "NET-03: StartScreenEnvironment:Activate must clear bGuestWorld even while role=client"
    # Disconnect from old room, join Host's reopened room, receive 0x03 SAVE_LOAD_COMMIT on start screen via real Bridge.Pump -> must route to sMenuLoad.
    n3_guest.execute(r"""
      local prevUpdate = Bridge.Update
      local function inject(tMsgs)
        Bridge.Update = function() return tMsgs end
        Bridge.Pump(0.03)
        Bridge.Update = prevUpdate
      end
      inject({
        {sKind = "event", tData = {event = "peer_disconnected"}},
        {sKind = "event", tData = {event = "lobby_joined"}},
        {sKind = "event", tData = {event = "peer_connected", slot = 0, id = "111", name = "Host2"}},
        {sKind = "packet", nSender = 0, nType = 0x03, sFile = "/run/PZ2Coop/rx_save.bin", tData = {}},
      })
    """)
    menu_load = n3_guest.globals().Bridge.TakeMenuLoad()
    assert menu_load == "/run/PZ2Coop/rx_save.bin", f"NET-03: rejoined save did not route to sMenuLoad: {menu_load}"
    # Re-activating the reused DarwinEnvironment must restore handler, IsSyncedPark, and emit guest_ready.
    n3_guest.execute(r"""
      Bridge.NoteEnvironment({}, "Environments.StartScreenEnvironment", "Deactivate")
      mgr:Activate()
    """)
    assert n3_guest.globals().Bridge.IsSyncedPark() is True, "NET-03: Activate did not restore IsSyncedPark"
    n3_out = lua_to_py(n3_guest.globals().drainOutbox())
    assert any(m["nType"] == 0x12 and '"guest_ready"' in m["json"] for m in n3_out), (
        f"NET-03: reused DarwinEnvironment Activate did not send guest_ready: {n3_out}"
    )

    # 12. Phase 2B E2E: BLD-05 concurrent MultiFeatureMove + peer build nearby, and BLD-09 scaled blueprint Host <-> Guest
    b_host = make_peer("host", "TM")
    b_guest = make_peer("client", "AF")
    for peer, role in ((b_host, "host"), (b_guest, "client")):
        peer.globals().deliverEvent(py_to_lua(peer, {"event": "status", "role": role, "connected": True,
                                                     "partner_name": "P", "partner_id": "1"}))
        peer.globals().deliverEvent(py_to_lua(peer, {"event": "players", "self": 0 if role == "host" else 1,
                                                     "list": [{"slot": 0, "role": "host", "id": "111", "name": "H"},
                                                              {"slot": 1, "role": "builder", "id": "222", "name": "G"}]}))
        peer.globals().deliverEvent(py_to_lua(peer, {"event": "peer_connected", "slot": 1 if role == "host" else 0,
                                                     "id": "222" if role == "host" else "111", "name": "P"}))
        peer.execute(r"""
          local function vec3(x, y, z)
            return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}
          end
          local tW = api.world.GetWorldAPIs()
          state.parts = {[701] = {name = "Bench_Concurrent", pos = vec3(50, 0, 50), sc = 1.0}}
          state.previewing = false
          state.editorRuns = 0
          state.appliedPreScales = {}
          state.createdParts = {}
          state.deletedParts = {}
          state.editMode = {
            sSubMode = nil,
            HasRequestedChange = function() return false end,
            RequestUndoOperation = function(_, fn, _, post)
              state.editorRuns = state.editorRuns + 1
              fn(tW.editors:CreateUndoOperationsHierarchy())
              if post then post() end
              return true
            end,
          }
          tW.ModeHelperComponent.GetCurrentMode = function() return state.editMode end
          tW.placement.GetPartResourceName = function(_, id) return state.parts[id] and state.parts[id].name end
          tW.scenery_puppets = {
            PlacementIDToEntityID = function(_, id) return state.parts[id] and id + 10000 or nil end,
            EntityIDToPlacementID = function(_, e) return (e and state.parts[e - 10000]) and (e - 10000) or nil end,
          }
          tW.scenery = {
            GetPartScaleData = function(_, id) return state.parts[id] and {nScale = state.parts[id].sc} or nil end,
          }
          local origCalc = tW.transform.CalculateWorldTransform
          tW.transform.CalculateWorldTransform = function(self, id)
            local p = state.parts[id - 10000]
            if p then
              return {GetPos = function() return p.pos end, GetOr = function() return {ToYawPitchRoll = function() return vec3(0, 0, 0) end} end}
            end
            return origCalc(self, id)
          end
          tW.spatial.Flag_Scenery = 4
          tW.spatial.Flag_Enrichment = 16
          local origSphere = tW.spatial.SphereQuery
          tW.spatial.SphereQuery = function(self, vPos, r, nFlag)
            if nFlag == 4 or nFlag == 16 then
              local hits = {}
              for id, p in pairs(state.parts) do
                local dx, dy, dz = p.pos:GetX() - vPos:GetX(), p.pos:GetY() - vPos:GetY(), p.pos:GetZ() - vPos:GetZ()
                if dx*dx + dy*dy + dz*dz <= r*r then table.insert(hits, id + 10000) end
              end
              return hits
            end
            return origSphere(self, vPos, r, nFlag)
          end
          tW.gameterrain.SetTerrainEditOpCollisionFlags = function() end
          tW.gameterrain.SetTerrainEditOpGridRenderingEnabled = function() end
          tW.gameterrain.ClearPreviewRenderGeometry = function() end
          tW.voxelterrain.GetPrimaryVoxelTerrainEntityID = function() return 1 end
          local hMT = {}
          hMT.__index = hMT
          hMT.EditExistingPart = function() return {} end
          hMT.DestroyExistingPart = function() return {} end
          hMT.GetFullUndoChangeList = function() return {} end
          hMT.GetTerrainEditOperation = function() return {} end
          hMT.IsLoadedBlueprintReadyForEditing = function() return true end
          hMT.SetPerformTerrainModificationsModifyVolumes = function() end
          hMT.BeginVolumeModificationsBlock = function() end
          hMT.EndVolumeModificationsBlock = function() end
          hMT.AddBlueprintToCompositeObject = function() end
          hMT.CreateCompositeObject = function()
            return {
              CompositeAlignmentType_ItemAligned = 1,
              CompositeAlignmentType_HabitatGate = 7,
              ContainsHabitatBoundary = function() return false end,
              DecayCompositeAlignmentType = function() end,
              SetCompositeOriginToOBBCentre = function() end,
              AlignCompositeRotation = function() end,
              GetFlattenTerrainToggleState = function() return 2 end,
              CanScale = function() return true end,
              SetTransform = function() end,
              SetScale = function(_, sc) table.insert(state.appliedPreScales, sc) end,
              Destroy = function() end,
            }
          end
          tW.editors.CreateUndoOperationsHierarchy = function() return setmetatable({}, hMT) end
          tW.editors.FlattenTerrain_LockedNeverFlatten = 1
          tW.editors.TerrainActionType_PathJoinPartFlatten = 3
          tW.editors.TerrainActionType_None = 0
          tW.editors.SetTerrainActionOnMoveObject = function() end
          local rawUndo = getmetatable(api.undo).__index
          rawUndo.IsPreviewingChangeList = function() return state.previewing end
          rawUndo.GetCommitFailReasons = function() return {} end
          local LSM = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
          LSM.LoadBlueprintFromFile = function() return true end
          local SEH = require("Editors.Scenery.SceneryEditHelper")
          SEH.Yielding_CreateNewPart_Scenery = function(_, name)
            local rec = {name = name, scale = 1.0}
            table.insert(state.createdParts, rec)
            return {SetTransform = function(_, t) rec.pos = t.pos end, SetScale = function(_, sc) rec.scale = sc end}
          end
          SEH.NonYielding_AddPartToDestroyIntoCompositeObject = function(_, _, id)
            table.insert(state.deletedParts, id)
            state.parts[id] = nil
          end
          local BuildSync = require("PZ2Coop.BuildSync")
          BuildSync.Uninstall()
          state.partCommitReceivers = {}
          local origReg = api.messaging.RegisterReceiver
          api.messaging.RegisterReceiver = function(n, fn)
            if n == "MsgType_PlacementPartCommittedMessage" then
              table.insert(state.partCommitReceivers, fn)
            end
            return origReg(n, fn)
          end
          BuildSync.Install(function() end)
          api.messaging.RegisterReceiver = origReg
        """)
    pump_wire(b_host, b_guest, rounds=8)
    # Seed bench 701 as known on Host, then start active MultiFeatureMove on Host while Guest builds nearby!
    b_host.execute(r"""
      local tW = api.world.GetWorldAPIs()
      local BuildSync = require("PZ2Coop.BuildSync")
      -- Seed bench 701 as known before moving
      for _, fn in ipairs(state.partCommitReceivers) do fn({{nPlacementPartID = 701}}) end
      BuildSync.Update(0.1, false)
      local h = tW.editors:CreateUndoOperationsHierarchy()
      h:EditExistingPart(701)
      state.editMode.sSubMode = "Move"
      state.previewing = true
      state.runsAtMoveStart = state.editorRuns
    """)
    # Guest places a nearby decoration 5 m away while Host is mid-move
    b_guest.execute(r"""
      local function vec3(x, y, z)
        return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}
      end
      state.parts[801] = {name = "Lamp_GuestNear", pos = vec3(55, 0, 50), sc = 1.0}
      for _, fn in ipairs(state.partCommitReceivers) do fn({{nPlacementPartID = 801}}) end
    """)
    pump_wire(b_host, b_guest, rounds=12)
    assert b_host.globals().state["editorRuns"] == b_host.globals().state["runsAtMoveStart"], (
        "BLD-05 E2E: Guest nearby build interrupted Host's active MultiFeatureMove!"
    )
    # Host finishes move to (53, 0, 50)
    b_host.execute(r"""
      local function vec3(x, y, z)
        return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}
      end
      state.previewing = false
      state.editMode.sSubMode = nil
      state.parts[701].pos = vec3(53, 0, 50)
      for _, fn in ipairs(state.partCommitReceivers) do fn({{nPlacementPartID = 701}}) end
    """)
    sent_bh, sent_bg = pump_wire(b_host, b_guest, rounds=25)
    assert any(t == 0x21 and d.get("n") == "Bench_Concurrent" and d.get("mv") is not None for t, _, d in sent_bh), (
        f"BLD-05 E2E: Host move delete was not sent: {sent_bh}"
    )
    assert any(t == 0x20 and d.get("n") == "Bench_Concurrent" and d.get("x") == 5300 for t, _, d in sent_bh), (
        f"BLD-05 E2E: Host move place was not sent: {sent_bh}"
    )
    host_created = lua_to_py(b_host.globals().state["createdParts"])
    guest_created = lua_to_py(b_guest.globals().state["createdParts"])
    assert any(p.get("name") == "Lamp_GuestNear" for p in host_created), (
        f"BLD-05 E2E: Guest's queued nearby build never applied on Host after move: {host_created}"
    )
    assert any(p.get("name") == "Bench_Concurrent" for p in guest_created), (
        f"BLD-05 E2E: Host's moved bench never applied on Guest: {guest_created}"
    )
    # BLD-09 E2E: Scaled premade blueprint Host -> Guest AND Guest -> Host
    for sender, receiver, sc_val, label in ((b_host, b_guest, 1.5, "Host->Guest"), (b_guest, b_host, 0.75, "Guest->Host")):
        sender.execute(f"""
          local function vec3(x, y, z)
            return {{GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}}
          end
          local BuildSync = require("PZ2Coop.BuildSync")
          local mo = {{
            GetTransform = function() return {{
              GetPosition = function() return vec3(90, 0, 90) end,
              GetOrientation = function() return {{ToYawPitchRoll = function() return vec3(0.5, 0, 0) end}} end,
            }} end,
            GetScale = function() return {sc_val} end,
            GetFlattenTerrainToggleState = function() return 2 end,
          }}
          BuildSync.NotePremadeCommit({{blueprintID = 42}}, mo)
          BuildSync.SendPremade()
        """)
        # BLD-19: the Guest->Host premade waits for the host's own premade window (opened just before) to close
        pump_wire(b_host, b_guest, rounds=50)
        applied_scales = lua_to_py(receiver.globals().state["appliedPreScales"])
        assert any(abs(v - sc_val) < 0.001 for v in applied_scales), (
            f"BLD-09 E2E ({label}): scaled premade ({sc_val}) not applied on receiver: {applied_scales}"
        )

    print("ok: two-peer E2E (handshake+ver-mismatch, reconnect, scenarios, saveguard, host-exit kick, host-to-menu kick, guest-resync ANI-02, menu-rejoin NET-03, concurrent-move BLD-05, blueprint-scale BLD-09, speed+ToD, guest speed request, rep, avatars+emotes+props 0x12, water 0x22, staff+research+exhibit 0x30, notifications, Franchise lockout)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
