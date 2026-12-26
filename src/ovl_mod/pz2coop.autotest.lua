-- Autonomous in-game feature test harness (triggered ONLY by <game>\PZ2Coop\autotest.txt via tools/test_live_game.py).
-- Completely inert during normal gameplay: zero timers, zero hooks, zero allocations unless Start(plan) is called.
-- Individual plan implementations live in modular pz2coop.at_*.lua files loaded lazily on demand.
local global = _G
local api = global.api
local string = global.string
local table = global.table
local pairs = global.pairs
local pcall = global.pcall
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local rawget = global.rawget
local rawset = global.rawset
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local Autotest = module(...)

-- The user's test zoo (visitors, paths). Its own file: the host's join snapshot saves PZ2Coop_Baseline.bin, which once
-- overwrote the test zoo with whatever park a flat-zoo plan had open.
local c_sTestZoo = "/run/PZ2Coop/PZ2Coop_TestZoo.bin"
local c_sFlatZoo = "/run/Zoos/Sandbox/Flat/Sandbox_Zoo_01_BL_Rural.bin"

local c_tPlans = {
  full            = { mod = "PZ2Coop.AT_Core",            entry = "test_notifications", needsMenu = true,  needsHost = true,  loopback = true  },
  -- needsHost: fw_habitat_gate_blueprint sends a real local habitat; RegionSync sends nothing without a role.
  fences_water    = { mod = "PZ2Coop.AT_Fences_Water",    entry = "fw_inspect",         needsMenu = false, needsHost = true,  loopback = false },
  -- The baseline zoo has no lake for fw_water_roundtrip; Career Zoo 2 has 6 (probe 2026-11-30).
  fences_water_career = { mod = "PZ2Coop.AT_Fences_Water", entry = "fw_inspect",        needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_02_02" },
  showcase        = { mod = "PZ2Coop.AT_Showcase",        entry = "sc_prepare",         needsMenu = false, needsHost = false, loopback = false },
  gate_probe      = { mod = "PZ2Coop.AT_Gate_Probe",      entry = "gp_setup",           needsMenu = false, needsHost = false, loopback = false },
  explore_preview = { mod = "PZ2Coop.AT_Explore_Preview", entry = "ep_enter",           needsMenu = false, needsHost = false, loopback = false },
  mirror_place    = { mod = "PZ2Coop.AT_Mirror_Place",    entry = "mp_setup",           needsMenu = false, needsHost = true,  loopback = false },
  host_stress     = { mod = "PZ2Coop.AT_Host_Stress",     entry = "hs_cycle",           needsMenu = false, needsHost = true,  loopback = false },
  vehicle_bounds  = { mod = "PZ2Coop.AT_Vehicle_Bounds",  entry = "vb_setup",           needsMenu = false, needsHost = false, loopback = false },
  vehicle_coop    = { mod = "PZ2Coop.AT_Vehicle_Coop",    entry = "vc_setup",           needsMenu = false, needsHost = true,  loopback = true  },
  -- Opt-in (not in verify_gate PLAN_RULES): the G3 guest pass-through needs a test zoo with walking visitors.
  vehicle_guest_npc = { mod = "PZ2Coop.AT_Vehicle_Coop", entry = "vc_guest_only",     needsMenu = false, needsHost = true,  loopback = true  },
  avatar_ui       = { mod = "PZ2Coop.AT_Avatar_UI",       entry = "au_walk",            needsMenu = false, needsHost = true,  loopback = true  },
  seats           = { mod = "PZ2Coop.AT_Seats",           entry = "st_place",           needsMenu = false, needsHost = false, loopback = true  },
  players         = { mod = "PZ2Coop.AT_Players",         entry = "pl_start",           needsMenu = false, needsHost = true,  loopback = true  },
  coop_ui         = { mod = "PZ2Coop.AT_Coop_UI",         entry = "cu_start",           needsMenu = false, needsHost = true,  loopback = false },
  session_ledger  = { mod = "PZ2Coop.AT_Session_Ledger",  entry = "sl_speed",           needsMenu = false, needsHost = true,  loopback = true  },
  animal_staff    = { mod = "PZ2Coop.AT_Animal_Staff",    entry = "as_staff",           needsMenu = false, needsHost = true,  loopback = true  },
  animal_career   = { mod = "PZ2Coop.AT_Animal_Staff",    entry = "ac_add",             needsMenu = false, needsHost = true,  loopback = true,  career = "CAREER_0_Career_Zoo_01_01" },
  animal_aquarium_career = { mod = "PZ2Coop.AT_Animal_Staff", entry = "ac_add",       needsMenu = false, needsHost = true,  loopback = true,  career = "CAREER_0_Career_Zoo_02_02", aquarium = true },
  -- Animals and staff: the test zoo has none (ms_bind roster=0, live 2026-12-07).
  mob_sync_career = { mod = "PZ2Coop.AT_Mob_Sync",        entry = "ms_setup",           needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_01_01" },
  -- A zoo with visitors: the test zoo has none and gets none (no appeal), Career zoos keep theirs in the save.
  visitor_sync_career = { mod = "PZ2Coop.AT_Visitor_Sync", entry = "vs_setup",          needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_01_01" },
  education_career = { mod = "PZ2Coop.AT_Education",    entry = "ed_start",           needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_01_01" },
  physics_sync    = { mod = "PZ2Coop.AT_Physics_Sync",    entry = "ps_spawn",           needsMenu = false, needsHost = true,  loopback = false },
  build_water     = { mod = "PZ2Coop.AT_Build_Water",     entry = "bw_case",            needsMenu = false, needsHost = true,  loopback = true  },
  build_water_career = { mod = "PZ2Coop.AT_Build_Water", entry = "bw_case",           needsMenu = false, needsHost = true,  loopback = true,  career = "CAREER_0_Career_Zoo_01_01" },
  -- AVA-07 sit/stand trace: loopback adds the friend body; the film variant has no mirror body in the shots.
  seat_trace_career = { mod = "PZ2Coop.AT_Seat_Trace",   entry = "sx_find",           needsMenu = false, needsHost = true,  loopback = true,  career = "CAREER_0_Career_Zoo_01_01" },
  seat_film_career = { mod = "PZ2Coop.AT_Seat_Trace",    entry = "sx_find",           needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_01_01" },
  build_queue     = { mod = "PZ2Coop.AT_Build_Queue",     entry = "bq_order",           needsMenu = false, needsHost = true,  loopback = false },
  -- A scripted builder and viewer against this real host: role checks, edits, prices, lag (no second PC needed).
  fake_friend     = { mod = "PZ2Coop.AT_Fake_Friend",     entry = "ff_run",             needsMenu = false, needsHost = true,  loopback = false },
  -- A friend moves or deletes a Research Outpost while its car is in use (CRS-03).
  -- Friends' avatars built, changed and removed under load while we go in and out of Explore (CRS-05).
  avatar_churn    = { mod = "PZ2Coop.AT_Avatar_Churn",    entry = "ac_run",             needsMenu = false, needsHost = true,  loopback = false },
  -- A guest on foot among wandering mirrored animals and staff (CRS-05).
  mob_churn_career = { mod = "PZ2Coop.AT_Mob_Churn",      entry = "mc_run",             needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_01_01" },
  -- Lakes turned "tropical" and back in the info panel, by us and by a friend (WTR-01).
  lake_look       = { mod = "PZ2Coop.AT_Lake_Look",       entry = "ll_run",             needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_02_02" },
  -- Walks and jumps into the fences of a finished zoo's paths and stairs (AVA-16..18).
  path_rails_career = { mod = "PZ2Coop.AT_Path_Rails",    entry = "pr_run",             needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_02_02" },
  -- One car flat out at three frame rates (VEH-11).
  vehicle_fps     = { mod = "PZ2Coop.AT_Vehicle_Fps",     entry = "vf_run",             needsMenu = false, needsHost = true,  loopback = false },
  -- Hundreds of simulated walks through a finished zoo: is there always a way out (AVA-15)?
  walk_stuck_career = { mod = "PZ2Coop.AT_Walk_Stuck",    entry = "ws_run",             needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_02_02" },
  outpost_move    = { mod = "PZ2Coop.AT_Outpost_Move",    entry = "om_run",             needsMenu = false, needsHost = true,  loopback = false },
  join_hold       = { mod = "PZ2Coop.AT_Join_Hold",       entry = "jh_join",            needsMenu = false, needsHost = true,  loopback = true  },
  guest_resync    = { mod = "PZ2Coop.AT_Guest_Resync",    entry = "gr_run",             needsMenu = false, needsHost = true,  loopback = true  },
  quit_probe      = { mod = "PZ2Coop.AT_Session_Ledger",  entry = "sl_quit",            needsMenu = false, needsHost = false, loopback = false },
  -- Two real PCs in one room (tools/pair_test.py): the host opens a room, the guest joins it from the main menu.
  pair_host       = { mod = "PZ2Coop.AT_Pair",            entry = "pair_idle",          needsMenu = false, needsHost = true,  loopback = false },
  -- Career Zoo 2 of this PC's own account (CAR-02, soak). The guest needs no such save: the zoo comes with the join.
  pair_host_career = { mod = "PZ2Coop.AT_Pair",           entry = "pair_idle",          needsMenu = false, needsHost = true,  loopback = false, career = "CAREER_0_Career_Zoo_02_02" },
  pair_guest      = { mod = "PZ2Coop.AT_Pair",            entry = "pair_join",          needsMenu = false, needsHost = false, loopback = false, guest = true },
  eval            = { mod = "PZ2Coop.AT_Eval",            entry = "eval_run",           needsMenu = false, needsHost = false, loopback = false },
}

local s = rawget(global, "__PZ2CoopAutotestState")
if s == nil then
  s = {
    bActive = false,
    sPlan = nil,
    sStage = "idle",
    nStageTime = 0,
    nPass = 0,
    nFail = 0,
    bLoadRequested = false,
    bHostRequested = false,
    bExploreStarted = false,
    tAnimProbe = nil,
    bStaffHireSent = false,
    bStaffFireSent = false,
    nStaffCountBefore = 0,
    sStaffSyncId = "autotest_keeper_1",
    tStages = {},
  }
  rawset(global, "__PZ2CoopAutotestState", s)
end

local Now = function()
  local bOk, t = pcall(function() return api.time.GetTotalTimeUnscaled() end)
  return (bOk and type(t) == "number") and t or 0
end

local Log = function(_sMsg)
  Bridge.Log("autotest: " .. _sMsg)
end

local SetStage = function(_sStage)
  s.sStage = _sStage
  s.nStageTime = 0
  Log("stage -> " .. _sStage)
end

local Record = function(_sName, _bPass, _sDetail)
  if _bPass then
    s.nPass = s.nPass + 1
  else
    s.nFail = s.nFail + 1
  end
  Bridge.Log("AUTOTEST_CHECK " .. _sName .. " " .. (_bPass and "PASS" or "FAIL") ..
    (_sDetail and (" | " .. tostring(_sDetail)) or ""))
  if not _bPass and s.bStopOnFail and s.sStage ~= "cleanup" then
    Log("stop-on-fail triggered at " .. tostring(_sName))
    SetStage("cleanup")
  end
end

local Finish = function()
  Bridge.SetLoopback(false)
  Bridge.SetLoopLagMs(0)
  if Bridge.GetRole() ~= "none" then
    Bridge.SendCommand("leave")
  end
  local nNow = Now()
  local nBoot = (s.nTimeLoadReq or nNow) - (s.nTimeStart or nNow)
  local nPark = (s.nTimeParkReady or nNow) - (s.nTimeLoadReq or s.nTimeStart or nNow)
  local nPlan = nNow - (s.nTimePlanStart or s.nTimeParkReady or nNow)
  if nBoot < 0 then nBoot = 0 end
  if nPark < 0 then nPark = 0 end
  if nPlan < 0 then nPlan = 0 end
  Bridge.Log(string.format("AUTOTEST_TIMING boot=%.1f park=%.1f plan=%.1f", nBoot, nPark, nPlan))
  Bridge.Log(string.format("AUTOTEST_SUMMARY pass=%d fail=%d", s.nPass, s.nFail))
  Bridge.Log("AUTOTEST_DONE")
  Bridge.Flush(true)
  s.bActive = false
  s.sStage = "done"
end

local EnterPlan = function()
  local tPlan = s.tPlan
  Bridge.SetLoopback(tPlan.loopback == true)
  s.nTimePlanStart = Now()
  SetStage(tPlan.entry)
end

local EnterPark = function()
  s.nTimeParkReady = Now()
  if s.tPlan.needsHost then
    SetStage("park_host")
  else
    EnterPlan()
  end
end

local StepMenu = function()
  if s.tPlan.guest then
    -- Loads no zoo of its own: the host's zoo arrives with the join.
    local tMenu = rawget(global, "__PZ2CoopUIState")
    if Bridge.IsStartScreenActive() and tMenu ~= nil and tMenu.bMenuListenerAdded == true then
      Record("guest_menu", true, "main menu ready")
      EnterPlan()
    elseif s.nStageTime >= 90.0 then
      Record("guest_menu", false, "main menu not ready after 90 s")
      SetStage("cleanup")
    end
    return
  end
  if Bridge.IsSyncedPark() then
    Record("park_load", true, "entered synced park")
    EnterPark()
    return
  end
  local tUi = rawget(global, "__PZ2CoopUIState")
  local bOverlayOk = tUi ~= nil and tUi.sOverlay == "mapped"
  local bMenuReady = tUi ~= nil and tUi.bMenuListenerAdded == true
  if not s.bLoadRequested then
    local bReady = Bridge.IsStartScreenActive() and bMenuReady
    if s.tPlan.needsMenu then
      bReady = bReady and bOverlayOk
    end
    if bReady and s.tPlan.career ~= nil then
      -- A plan that needs a real zoo (habitats, animals) loads the player's own save by name, the way the
      -- career select screen does (startscreen.globe.careerzooselectmode.lua:648). Enumeration is async.
      local bOk, sResult = pcall(function()
        local ok, done, tSaves = api.save.GetExistingSaves(api.player.GetGameOwner(),
          api.save.GetIdentForSaveID(api.save.ID_Zoo))
        if not (ok and done and type(tSaves) == "table") then
          return "pending"
        end
        for _, tok in global.ipairs(tSaves) do
          if api.save.GetSaveCustomName(tok) == s.tPlan.career then
            local pls = api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
            return pls:LoadParkFromSaveToken(tok, false) and "loading" or "refused"
          end
        end
        return "missing"
      end)
      if bOk and sResult == "pending" and s.nStageTime < 30.0 then
        return
      end
      s.bLoadRequested = true
      s.nTimeLoadReq = Now()
      Log("requested career save " .. s.tPlan.career .. ": " .. tostring(sResult))
      if not bOk or sResult ~= "loading" then
        Record("park_load", false, "career save " .. s.tPlan.career .. " not loaded: " .. tostring(sResult))
        SetStage("cleanup")
      else
        SetStage("wait_park")
      end
    elseif bReady then
      if s.tPlan.needsMenu then
        s.nMenuReadyTime = (s.nMenuReadyTime or 0) + 0.05
        if s.nMenuReadyTime < 0.5 then
          return
        end
        Record("boot_menu", true, "overlay mapped + start screen activated + main menu ready")
      end
      s.bLoadRequested = true
      s.nTimeLoadReq = Now()
      local tEnv = api.game.GetEnvironment()
      local bOk, bLoaded, sErr = pcall(function()
        local nextWorld = tEnv:RequireInterface("Interfaces.INextWorldDataManager")
        nextWorld:SetIsWildArea(false)
        nextWorld:SetGameMode("Sandbox")
        if nextWorld.SetIsCareerExport ~= nil then
          nextWorld:SetIsCareerExport(false)
        end
        local pls = tEnv:RequireInterface("Interfaces.IParkLoadSaveManager")
        local bOkLoad, sLoadErr = false, nil
        if not s.bFlat then
          bOkLoad, sLoadErr = pls:RequestLoadParkFromFile(c_sTestZoo)
          if not bOkLoad then
            Log("test zoo " .. c_sTestZoo .. " refused (" .. tostring(sLoadErr) .. "): loading the flat zoo instead")
          end
        end
        s.sZoo = bOkLoad and "test zoo" or "flat zoo"
        if not bOkLoad then
          return pls:RequestLoadParkFromFile(c_sFlatZoo)
        end
        return bOkLoad, sLoadErr
      end)
      Log("requested sandbox park load: ok=" .. tostring(bOk) .. " loaded=" .. tostring(bLoaded) .. " err=" .. tostring(sErr))
      if not bOk or bLoaded == false then
        Record("park_load", false, "RequestLoadParkFromFile failed: " .. tostring(bOk and sErr or bLoaded))
        SetStage("cleanup")
      else
        SetStage("wait_park")
      end
    elseif s.nStageTime >= 45.0 then
      Record("boot_menu", false, "timed out waiting for menu/overlay (overlay=" .. tostring(tUi and tUi.sOverlay) ..
        " menuReady=" .. tostring(bMenuReady) .. " startScreen=" .. tostring(Bridge.IsStartScreenActive()) .. ")")
      SetStage("cleanup")
    end
  end
end

local StepWaitPark = function()
  if Bridge.IsSyncedPark() and not Bridge.IsStartScreenActive() then
    local bHasWorld, tWorld = pcall(function() return api.world.GetWorldAPIs() end)
    if bHasWorld and tWorld ~= nil then
      Record("park_load", true, "synced Sandbox park loaded (" .. tostring(s.sZoo or "already open") .. ")")
      EnterPark()
    end
  elseif s.nStageTime >= (s.tPlan.career ~= nil and 150.0 or 60.0) then
    Record("park_load", false, "timed out waiting for park load")
    SetStage("cleanup")
  end
end

local StepWarmSettle = function()
  local bIdle = true
  pcall(function()
    local BuildSync = require("PZ2Coop.BuildSync")
    if BuildSync ~= nil and BuildSync.IsIdle ~= nil then
      bIdle = BuildSync.IsIdle() == true
    end
  end)
  if not Bridge.IsApplying() and bIdle then
    EnterPark()
  elseif s.nStageTime >= 10.0 then
    Record("warm_reset", false, "previous run left dirty state (applying=" ..
      tostring(Bridge.IsApplying()) .. " idle=" .. tostring(bIdle) .. ")")
    SetStage("cleanup")
  end
end

local StepParkHost = function()
  if not s.bHostRequested then
    s.bHostRequested = true
    Bridge.SendCommand("host")
    Log("sent host command")
    return
  end
  if Bridge.GetRole() == "host" and Bridge.GetSession().sCode ~= nil then
    Record("host_room", true, "code=" .. tostring(Bridge.GetSession().sCode))
    EnterPlan()
  elseif s.nStageTime >= 20.0 then
    Record("host_room", false, "role=" .. tostring(Bridge.GetRole()) .. " err=" .. tostring(Bridge.GetSession().sError))
    SetStage("cleanup")
  end
end

local StepCleanup = function()
  local nWait = (Bridge.GetRole() == "none") and 0.25 or 1.2
  if s.nStageTime >= nWait then
    Finish()
  end
end

local c_tBaseStages = {
  wait_menu = StepMenu,
  wait_park = StepWaitPark,
  warm_settle = StepWarmSettle,
  park_host = StepParkHost,
  cleanup = StepCleanup,
}

Autotest.Start = function(_sPlan)
  if s.bActive then
    -- A pair plan stays up between its cases and takes them one by one.
    if s.pair ~= nil and string.match(tostring(_sPlan), "^pairstep,") then
      s.pair.OnTrigger(tostring(_sPlan))
    end
    return
  end
  s.bActive = true
  -- Trigger "<plan>,run.<run_id>[,expref.<n>][,case.<name>][,hot][,flat][,stopfail][,lag.<ms>][,join.<code>]" (tools/test_live_game.py).
  local sTrigger = tostring(_sPlan or "full")
  s.sPlan = string.match(sTrigger, "^([^,]+)") or "full"
  s.sRunId = string.match(sTrigger, ",run%.([%w_-]+)") or "none"
  s.nExpRef = tonumber(string.match(sTrigger, ",expref%.(%d+)") or "")
  s.sCase = string.match(sTrigger, ",case%.([%w_]+)")
  s.sJoin = string.match(sTrigger, ",join%.([%w-]+)") -- pair_guest: the host's room code
  s.bFlat = string.find(sTrigger, ",flat", 1, true) ~= nil -- load the flat zoo, not the user's test zoo
  s.bStopOnFail = string.find(sTrigger, ",stopfail", 1, true) ~= nil
  -- ,lag.<ms> (--lag-ms): every loopback packet arrives that much later; plans' own lag cases restore this value.
  s.nLagMs = tonumber(string.match(sTrigger, ",lag%.(%d+)") or "") or 0
  Bridge.SetLoopLagMs(s.nLagMs)
  -- Hot = reused game state (--warm), a single case or hot-swapped logic: never proof for the verify stamp.
  s.bHot = s.sCase ~= nil or string.find(sTrigger, ",hot", 1, true) ~= nil
  local bMeta, BuildMeta = pcall(require, "PZ2Coop.Build_Meta")
  local tMeta = bMeta and type(BuildMeta) == "table" and BuildMeta or {}
  Bridge.Log("AUTOTEST_META run_id=" .. s.sRunId .. " build_hash=" .. tostring(tMeta.BUILD_SOURCE_HASH or "none") ..
    " test_hash=" .. tostring(tMeta.BUILD_TEST_HASH or "none") .. " plan=" .. s.sPlan ..
    (s.bHot and " hot=1" or "") .. (s.sCase and (" case=" .. s.sCase) or ""))
  if s.bHot then
    -- An earlier run in this game session may have left queued jobs, echo areas or undo entries behind.
    local nDropped = 0
    pcall(function() nDropped = require("PZ2Coop.BuildSync").ResetTransient() end)
    pcall(function() require("PZ2Coop.RegionSync").ResetTransient() end)
    -- The apply guard is left alone: a remote job still running owns it and clears it itself (rule 2).
    Log("hot run: transient sync state reset (cleared " .. tostring(nDropped) .. " queued job(s), applying=" ..
      tostring(Bridge.IsApplying()) .. ")")
  end
  -- Reset all per-run & per-plan state cleanly so warm back-to-back runs never leak state.
  s.nPass = 0
  s.nFail = 0
  s.nMenuReadyTime = 0
  s.bLoadRequested = false
  s.bHostRequested = false
  s.bExploreStarted = false
  s.tAnimProbe = nil
  s.bStaffHireSent = false
  s.bStaffFireSent = false
  s.nStaffCountBefore = 0
  -- Clear every per-plan state table on s so --warm runs never leak state across plans.
  local tPlanKeys = {"ac", "ae", "ah", "as", "aw", "au", "bw", "cu", "ep", "ff", "fw", "om", "ac", "mc", "ll", "pr", "vf", "ws", "gp", "hs",
    "mp", "ms", "pl", "ps", "sc", "sl", "slq", "st", "vb", "vc", "vs", "pair"}
  for _, sKey in global.ipairs(tPlanKeys) do
    s[sKey] = nil
  end
  s.sEvalHex = Bridge.TakeAutotestEvalHex and Bridge.TakeAutotestEvalHex() or nil
  s.nTimeStart = Now()
  s.nTimeLoadReq = nil
  s.nTimeParkReady = nil
  s.nTimePlanStart = nil

  s.tPlan = c_tPlans[s.sPlan]
  if s.tPlan == nil then
    local tAliases = {mob_sync = "mob_sync_career", visitor_sync = "visitor_sync_career"}
    local sHint = tAliases[s.sPlan] and (" (use " .. tAliases[s.sPlan] .. " instead)") or ""
    Record("plan_load", false, "unknown plan: " .. tostring(s.sPlan) .. sHint)
    Finish()
    return
  end
  s.tStages = {}
  for k, v in pairs(c_tBaseStages) do
    s.tStages[k] = v
  end
  local bPlanOk, oMod = pcall(require, s.tPlan.mod)
  if bPlanOk and type(oMod) == "table" and type(oMod.Register) == "function" then
    local tPlanStages = oMod.Register({
      s = s,
      Log = Log,
      Record = Record,
      SetStage = SetStage,
      Finish = Finish,
    })
    if type(tPlanStages) == "table" then
      for k, v in pairs(tPlanStages) do
        s.tStages[k] = v
      end
    end
  else
    Record("plan_load", false, "failed to load " .. tostring(s.tPlan.mod) .. ": " .. tostring(oMod))
    SetStage("cleanup")
    return
  end

  Log("started plan=" .. s.sPlan .. " load_avail=" .. tostring(type(rawget(global, "load")) == "function"))
  if Bridge.IsSyncedPark() then
    s.nTimeLoadReq = s.nTimeStart
    Record("park_load", true, "warm park already loaded")
    if s.bHot then
      SetStage("warm_settle")
    else
      EnterPark()
    end
  else
    SetStage("wait_menu")
  end
end

Autotest.Update = function(_nDt)
  if not s.bActive then
    return
  end
  s.nStageTime = s.nStageTime + (_nDt or 0)
  local fn = s.tStages and s.tStages[s.sStage] or nil
  if fn ~= nil then
    local bOk, sErr = pcall(fn)
    if not bOk then
      Record("stage_" .. tostring(s.sStage), false, tostring(sErr))
      SetStage("cleanup")
    end
  end
end
