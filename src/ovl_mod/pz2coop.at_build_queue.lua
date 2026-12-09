-- Autotest plan module (loaded lazily by pz2coop.autotest.lua).
-- Plan "build_queue": remote building jobs keep their order while the player holds a blueprint (a delete must not
-- overtake the place it belongs to), a remote part outlives an editor that is busy for over 30 s, an own part committed
-- while a remote blueprint loads is sent, so is one placed outside a whole blueprint just after it, and more than one ring (64 KB) of waiting lines still reaches the DLL.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local table = global.table
local pcall = global.pcall
local error = global.error
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local setmetatable = global.setmetatable
local rawset = global.rawset
local coroutine = global.coroutine
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_nHoldFor = 4.0 -- s the pretend blueprint tool stays open
local c_nSettleFor = 15.0 -- s cap for place + delete once it closed
local c_nProbeFor = 3.0
local c_nFloodLines, c_nFloodLineBytes = 110, 900 -- ~100 KB in one frame; the Lua -> DLL ring holds 64 KB
local c_nBusyFor = 35.0 -- longer than the 30 s after which a remote part used to be given up
local c_nOwnFor = 12.0
local c_sPart = "en_melon"
local c_nFloodDelay = 1.0
local c_nFloodWait = 6.0

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  local bq = nil

  local Stat = function(_sName)
    return tonumber(string.match(require("PZ2Coop.BuildSync").Summary(), _sName .. "=(%d+)") or "0") or 0
  end

  -- BuildSync's own hooks count a blueprint tool as open from Init until Shutdown. The stand-in fails on its first
  -- field access, so no vanilla tool code runs.
  local Tool = function(_sMethod)
    local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
    pcall(Mode[_sMethod], bq.tTool)
  end

  local Delete = function()
    require("PZ2Coop.BuildSync").OnPacket({nType = 0x21,
      tData = {h = 0, x = bq.tPos.x, y = bq.tPos.y, z = bq.tPos.z, r = 250}})
  end

  local StepOrder = function()
    local BuildSync = require("PZ2Coop.BuildSync")
    if bq == nil then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local x, z = vCam:GetX() - 60, vCam:GetZ()
      local y = H.RaycastGroundY(x, z, 0)
      bq = {sPhase = "hold", nAt = 0, nPlaced = Stat("applied group"), nDeleted = Stat("applied group delete"),
        nFailed = Stat("apply failed"),
        tTool = setmetatable({}, {__index = function() error("autotest stand-in") end}),
        tPos = {x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5) + 867, z = math.floor(z * 100 + 0.5)}}
      Tool("Init")
      BuildSync.OnPacket({nType = 0x20, sFile = Bridge.GetPrefix() .. "test_aquarium.bin",
        tData = {x = bq.tPos.x, y = bq.tPos.y, z = bq.tPos.z}})
      Delete()
      return
    end
    local nT = s.nStageTime - bq.nAt
    if bq.sPhase == "hold" then
      if nT >= c_nHoldFor then
        bq.nPlacedHeld = Stat("applied group") - bq.nPlaced
        Tool("Shutdown")
        bq.sPhase, bq.nAt = "settle", s.nStageTime
      end
    elseif bq.sPhase == "settle" then
      -- Done early once the place and the delete both applied and nothing is queued; the leftover probe below
      -- still checks that no copy stands, so a delete that overtook its place still fails.
      local bApplied = Stat("applied group") > bq.nPlaced and Stat("applied group delete") > bq.nDeleted
      if (bApplied and BuildSync.IsIdle()) or nT >= c_nSettleFor then
        -- A second delete must find nothing any more.
        bq.nFailedBefore = Stat("apply failed")
        bq.nDeletedBefore = Stat("applied group delete")
        Delete()
        bq.sPhase, bq.nAt = "probe", s.nStageTime
      end
    elseif nT >= c_nProbeFor then
      local nPlaced = Stat("applied group") - bq.nPlaced
      local nDeleted = bq.nDeletedBefore - bq.nDeleted
      local nFailed = bq.nFailedBefore - bq.nFailed
      local nLeft = Stat("applied group delete") - bq.nDeletedBefore
      Record("bq_order", bq.nPlacedHeld == 0 and nPlaced >= 1 and nDeleted >= 1 and nFailed == 0 and nLeft == 0,
        string.format("placedWhileHeld=%d placed=%d deleted=%d failed=%d leftOver=%d", bq.nPlacedHeld, nPlaced,
          nDeleted, nFailed, nLeft))
      SetStage("bq_busy")
    end
  end

  local CurrentMode = function()
    local BaseEditMode = require("Editors.Shared.BaseEditMode")
    return api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
  end

  local PartData = function(_nDx)
    local x, z = bq.tPos.x / 100 + _nDx, bq.tPos.z / 100 + 20
    return {k = "p", n = c_sPart, yaw = 0, pitch = 0, roll = 0, h = 0, r = 250, x = math.floor(x * 100 + 0.5),
      y = math.floor(H.RaycastGroundY(x, z, 0) * 100 + 0.5), z = math.floor(z * 100 + 0.5)}
  end

  local StepBusy = function()
    local BuildSync = require("PZ2Coop.BuildSync")
    if bq.tBusy == nil then
      bq.tBusy = {tData = PartData(0), nBefore = Stat("applied part " .. c_sPart), nFailed = Stat("apply failed")}
      rawset(global, "PZ2COOP_TEST_EDITOR_BUSY", true)
      BuildSync.OnPacket({nType = 0x20, tData = bq.tBusy.tData})
    elseif bq.tBusy.nFreeAt == nil then
      if s.nStageTime >= c_nBusyFor then
        bq.tBusy.nHeld = Stat("applied part " .. c_sPart) - bq.tBusy.nBefore
        rawset(global, "PZ2COOP_TEST_EDITOR_BUSY", nil)
        bq.tBusy.nFreeAt = s.nStageTime
      end
    elseif Stat("applied part " .. c_sPart) > bq.tBusy.nBefore or s.nStageTime - bq.tBusy.nFreeAt >= 10 then
      local nPlaced, nFailed = Stat("applied part " .. c_sPart) - bq.tBusy.nBefore, Stat("apply failed") - bq.tBusy.nFailed
      Record("bq_busy_editor", bq.tBusy.nHeld == 0 and nPlaced == 1 and nFailed == 0, string.format(
        "while busy=%d placed afterwards=%d failed=%d", bq.tBusy.nHeld, nPlaced, nFailed))
      SetStage("bq_own")
    end
  end

  -- The player's own commit through the active editor, in a frame in which a remote blueprint is loading.
  local StepOwn = function()
    local BuildSync = require("PZ2Coop.BuildSync")
    if bq.tOwn == nil then
      bq.tOwn = {nSent = Stat("sent part"), nGroups = Stat("applied group"), nBack = Stat("sent group")}
      BuildSync.OnPacket({nType = 0x20, sFile = Bridge.GetPrefix() .. "test_aquarium.bin",
        tData = {x = bq.tPos.x, y = bq.tPos.y, z = bq.tPos.z}})
    end
    if not bq.tOwn.bDone and not BuildSync.IsIdle() and not Bridge.IsApplying() and s.nStageTime > 0.05 then
      local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
      local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
      local d = PartData(60)
      bq.tOwn.bDone = CurrentMode():RequestUndoOperation(function(clh)
        local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, c_sPart)
        mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(d.x / 100, d.y / 100, d.z / 100)), {})
      end, true, function() end) == true
    end
    if s.nStageTime >= c_nOwnFor then
      local nSent, nGroups = Stat("sent part") - bq.tOwn.nSent, Stat("applied group") - bq.tOwn.nGroups
      local nBack = Stat("sent group") - bq.tOwn.nBack
      Record("bq_own_during_remote", bq.tOwn.bDone == true and nSent == 1 and nGroups >= 1 and nBack == 0, string.format(
        "committed while loading=%s own parts sent=%d remote groups applied=%d sent back=%d", tostring(bq.tOwn.bDone),
        nSent, nGroups, nBack))
      SetStage("bq_premade")
    end
  end

  -- A whole blueprint committed as BlueprintPlacementMode does (check hook, commit, placed hook); true when it landed.
  local CommitPremade = function(_nID, _nDx)
    local BuildSync = require("PZ2Coop.BuildSync")
    local Mode = require("Editors.Blueprint.BlueprintPlacementMode")
    local undo, tWorld = api.undo, api.world.GetWorldAPIs()
    local bFile, sFile = pcall(Mode._GetBlueprintFileFromDatabase, nil, _nID)
    local h = tWorld.editors:CreateUndoOperationsHierarchy()
    if not bFile or not api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager"):LoadBlueprintFromFile(sFile) then
      return false
    end
    while not h:IsLoadedBlueprintReadyForEditing() do
      coroutine.yield()
    end
    local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
    tWorld.gameterrain:SetTerrainEditOpCollisionFlags(h:GetTerrainEditOperation(), true, false, false, true, true,
      tWorld.gameterrain.CheckLakesMode_Off or 0, false)
    local mo = h:CreateCompositeObject({})
    h:AddBlueprintToCompositeObject(mo)
    mo:SetCompositeOriginToOBBCentre()
    local d = PartData(_nDx)
    mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(d.x / 100, d.y / 100, d.z / 100)), {})
    local busy, preview = undo.PreviewChangeList(h:GetFullUndoChangeList())
    while not undo.IsOperationComplete(busy) do
      coroutine.yield()
    end
    BuildSync.VanillaPlacementCommitStep(h, mo)
    local bCan = undo.CanCommitPreview(preview)
    while bCan == nil do
      coroutine.yield()
      bCan = undo.CanCommitPreview(preview)
    end
    if bCan then
      BuildSync.NotePremadeCommit({blueprintID = _nID}, mo)
    end
    local wait = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
    while not undo.IsOperationComplete(wait) do
      coroutine.yield()
    end
    undo.Checkpoint({sMode = "PZ2CoopTest"})
    if bCan then
      BuildSync.SendPremade()
    end
    return bCan == true
  end

  -- Pieces of a whole blueprint are not sent one by one; a part placed 40 m off in the same moment is.
  local StepPremade = function()
    local BuildSync = require("PZ2Coop.BuildSync")
    if bq.tPre == nil then
      local t = {nSent = Stat("sent part"), nGroups = Stat("sent group"), nBp = Stat("sent premade"),
        nMsgs = tonumber(string.match(BuildSync.Summary(), "commit messages=(%d+)"))}
      bq.tPre = t
      t.co = coroutine.create(function()
        for i, nDx in global.ipairs({30, 90, -30, 120, 10, 75}) do
          local nID = ({575, 121, 1028})[i % 3 + 1]
          local bRun, bOk = pcall(CommitPremade, nID, nDx)
          Bridge.Log("bq: blueprint " .. nID .. " at dx " .. nDx .. ": ran=" .. tostring(bRun) .. " " .. tostring(bOk))
          if bRun and bOk then
            t.nID, t.nAt = nID, nDx
            return
          end
        end
      end)
    end
    local t = bq.tPre
    if coroutine.status(t.co) ~= "dead" then
      coroutine.resume(t.co)
      t.nDoneAt = s.nStageTime
    elseif t.nID ~= nil and not t.bPart then
      local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
      local d = PartData(t.nAt - 40)
      local tAct = BuildSync.IsPremadeQuiet()
      t.bOpen = tAct
      t.bPart = CurrentMode():RequestUndoOperation(function(clh)
        local mo = require("Editors.Scenery.SceneryEditHelper").Yielding_CreateNewPart_Scenery(clh, c_sPart)
        mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(d.x / 100, d.y / 100, d.z / 100)), {})
      end, true, function() end) == true
    elseif s.nStageTime - t.nDoneAt >= 8 then
      local nSent, nGroups = Stat("sent part") - t.nSent, Stat("sent group") - t.nGroups
      local nBp = Stat("sent premade") - t.nBp
      Record("bq_premade_outside", t.nID ~= nil and t.bOpen and nBp == 1 and nSent == 1 and nGroups == 0, string.format(
        "blueprint=%s window open=%s sent whole=%d own parts sent=%d pieces sent as groups=%d commit messages=%d", tostring(t.nID),
        tostring(t.bOpen), nBp, nSent, nGroups,
        tonumber(string.match(BuildSync.Summary(), "commit messages=(%d+)")) - t.nMsgs))
      SetStage("bq_burst")
    end
  end

  -- PERF-02: 120 loose parts arriving across 4 k = "pb" packets (30 parts each, simulating a nature stamp burst)
  -- must coalesce into 1 receiver ModeOperation commit in < 5.0 s (instead of queueing dozens of 300 ms jobs).
  local StepBurst = function()
    local BuildSync = require("PZ2Coop.BuildSync")
    if bq.tBurst == nil then
      if not BuildSync.IsIdle() then
        return
      end
      local tAll = {}
      local nBaseX = 12000
      local nBaseZ = -12000
      local nBaseY = math.floor((H.RaycastGroundY(nBaseX / 100, nBaseZ / 100, 0) or 0) * 100 + 0.5)
      for i = 1, 120 do
        local col = (i - 1) % 12
        local row = math.floor((i - 1) / 12)
        table.insert(tAll, {
          k = "p", n = c_sPart,
          x = nBaseX + col * 200, y = nBaseY, z = nBaseZ + row * 200,
          yaw = 0, pitch = 0, roll = 0,
        })
      end
      bq.tBurst = {
        sPhase = "place",
        tAll = tAll,
        nStartAt = s.nStageTime,
        nBatchOps0 = Stat("applied part batch %(120%)"),
        nPartOps0 = Stat("applied part " .. c_sPart),
        nFails0 = Stat("apply failed"),
        nMaxQ = 0,
      }
      -- Inject 4 consecutive 30-part pb packets at once: receiver must coalesce all 120 into 1 commit!
      for chunk = 0, 3 do
        local tChunk = {}
        for j = 1, 30 do
          table.insert(tChunk, tAll[chunk * 30 + j])
        end
        BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {
          k = "pb", parts = tChunk,
          x = nBaseX + 1100, y = nBaseY, z = nBaseZ + 900, ex = 2400, ez = 2000, r = 250,
        }})
      end
      bq.tBurst.nMaxQ = 4
      return
    end
    local b = bq.tBurst
    if b.sPhase == "place" then
      local nElapsed = s.nStageTime - b.nStartAt
      if (BuildSync.IsIdle() and nElapsed >= 0.2) or nElapsed >= 15.0 then
        b.nPlaceS = nElapsed
        b.nCoalesced = Stat("applied part batch %(120%)") - b.nBatchOps0
        b.nFails = Stat("apply failed") - b.nFails0
        -- Clean up all 120 parts with 4 delete pb packets -> also coalesced into 1 delete commit!
        b.sPhase = "delete"
        b.nDelStart = s.nStageTime
        b.nDelOps0 = Stat("applied part delete batch %(120%)")
        for chunk = 0, 3 do
          local tChunk = {}
          for j = 1, 30 do
            local p = b.tAll[chunk * 30 + j]
            table.insert(tChunk, {h = 0, k = "p", n = p.n, x = p.x, y = p.y, z = p.z, r = 250})
          end
          BuildSync.OnPacket({nType = 0x21, nSender = 1, tData = {
            k = "pb", parts = tChunk,
            x = b.tAll[1].x + 1100, y = b.tAll[1].y, z = b.tAll[1].z + 900, ex = 2400, ez = 2000, r = 250,
          }})
        end
      end
    elseif b.sPhase == "delete" then
      local nDelElapsed = s.nStageTime - b.nDelStart
      if (BuildSync.IsIdle() and nDelElapsed >= 0.2) or nDelElapsed >= 15.0 then
        local nDelCoalesced = Stat("applied part delete batch %(120%)") - b.nDelOps0
        local bOk = b.nCoalesced == 1 and nDelCoalesced == 1 and b.nFails == 0 and b.nPlaceS < 5.0 and nDelElapsed < 5.0
        Record("bq_part_burst_perf", bOk, string.format(
          "parts=120 pkts=4 placeCommits=%d placeS=%.2fs delCommits=%d delS=%.2fs maxQ=%d fails=%d",
          b.nCoalesced, b.nPlaceS, nDelCoalesced, nDelElapsed, b.nMaxQ, b.nFails))
        SetStage("bq_dlc_guard")
      end
    end
  end

  -- BLD-13: Missing/unowned DLC premade, group, and part must skip cleanly without crashing or wedging the queue,
  -- and a valid follow-up part must still apply immediately afterwards.
  local StepDlcGuard = function()
    local BuildSync = require("PZ2Coop.BuildSync")
    if bq.tDlc == nil then
      if not BuildSync.IsIdle() then
        return
      end
      -- Find a real unowned DLC bitmask on this PC via api.content.GetUnownedMask (fallback: bit 30).
      local nUnownedBit = 0
      pcall(function()
        if api.content ~= nil and api.content.GetUnownedMask ~= nil then
          for shift = 0, 30 do
            local nMask = 2 ^ shift
            local nMissing = api.content.GetUnownedMask(nMask)
            if type(nMissing) == "number" and nMissing ~= 0 then
              nUnownedBit = nMask
              break
            end
          end
        end
      end)
      local dFollow = PartData(-40)
      bq.tDlc = {
        nStartAt = s.nStageTime,
        nUnownedBit = nUnownedBit,
        nSkip0 = Stat("skipped dlc"),
        nRej0 = Stat("rejected part"),
        nPremade0 = Stat("applied premade"),
        nGroup0 = Stat("applied group"),
        nPart0 = Stat("applied part " .. c_sPart),
        nFails0 = Stat("apply failed"),
      }
      -- 1) Missing premade ID -> skipped cleanly without crash/repair.
      BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {
        k = "bp", id = 99999999, x = dFollow.x, y = dFollow.y, z = dFollow.z, yaw = 0, pitch = 0, roll = 0,
      }})
      -- 2) Unowned DLC-tagged group & part (when this PC has at least one unowned bit).
      if nUnownedBit ~= 0 then
        BuildSync.OnPacket({nType = 0x20, nSender = 1, sFile = Bridge.GetPrefix() .. "test_aquarium.bin",
          tData = {x = dFollow.x, y = dFollow.y, z = dFollow.z, dlc = nUnownedBit}})
        BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {
          k = "p", n = c_sPart, dlc = nUnownedBit, x = dFollow.x + 200, y = dFollow.y, z = dFollow.z,
          yaw = 0, pitch = 0, roll = 0,
        }})
      end
      -- 3) Invalid/missing prefab name -> rejected cleanly.
      BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {
        k = "p", n = "PZ2Coop_NoSuchDLCPart_01", x = dFollow.x + 400, y = dFollow.y, z = dFollow.z,
        yaw = 0, pitch = 0, roll = 0,
      }})
      -- 4) Valid owned follow-up part -> proves the job queue is NOT wedged.
      BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = dFollow})
      return
    end
    local d = bq.tDlc
    local nElapsed = s.nStageTime - d.nStartAt
    local nFollowPlaced = Stat("applied part " .. c_sPart) - d.nPart0
    if (nFollowPlaced >= 1 and BuildSync.IsIdle()) or nElapsed >= 12.0 then
      local nSkipped = Stat("skipped dlc") - d.nSkip0
      local nRej = Stat("rejected part") - d.nRej0
      local nPremade = Stat("applied premade") - d.nPremade0
      local nGroup = Stat("applied group") - d.nGroup0
      local nFails = Stat("apply failed") - d.nFails0
      local nWantSkip = d.nUnownedBit ~= 0 and 3 or 1
      local bOk = nSkipped >= nWantSkip and nRej >= 1 and nPremade == 0 and nGroup == 0 and nFollowPlaced == 1 and nFails == 0
      Record("bq_dlc_guard", bOk, string.format(
        "unownedBit=%d skippedDlc=%d rejectedPart=%d premadeApplied=%d groupApplied=%d followUp=%d fails=%d",
        d.nUnownedBit, nSkipped, nRej, nPremade, nGroup, nFollowPlaced, nFails))
      SetStage("bq_terrain_during_preview")
    end
  end

  -- TER-02: Remote terrain push arriving while a real local placement preview is open must pause cleanly (no crash,
  -- 0 terrain commits while preview is open) and resume/commit once the local preview closes.
  local StepTerrainDuringPreview = function()
    local BuildSync = require("PZ2Coop.BuildSync")
    local TerrainSync = require("PZ2Coop.TerrainSync")
    if bq.tTer == nil then
      if not BuildSync.IsIdle() or not TerrainSync.IsIdle() then
        return
      end
      local dSpot = PartData(-60)
      local t = {
        sPhase = "open",
        nTerrain0 = Stat("applied terrain stroke"),
        nFails0 = Stat("apply failed"),
        dSpot = dSpot,
        previewToken = nil,
        nHoldStart = nil,
        nCloseAt = nil,
        nAppliedWhileOpen = 0,
      }
      t.coOpen = coroutine.create(function()
        local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
        local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
        local clh = api.world.GetWorldAPIs().editors:CreateUndoOperationsHierarchy()
        local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, c_sPart)
        mo:SetTransform(TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(dSpot.x / 100, dSpot.y / 100, dSpot.z / 100)), {})
        local busy, prev = api.undo.PreviewChangeList(clh:GetFullUndoChangeList())
        while not api.undo.IsOperationComplete(busy) do
          coroutine.yield()
        end
        t.previewToken = prev
      end)
      bq.tTer = t
      return
    end
    local t = bq.tTer
    if t.sPhase == "open" then
      if coroutine.status(t.coOpen) ~= "dead" then
        coroutine.resume(t.coOpen)
      end
      if t.previewToken ~= nil then
        t.sPhase = "hold"
        t.nHoldStart = s.nStageTime
        TerrainSync.OnPacket({nType = 0x23, nSender = 1, tData = {
          k = "terrain",
          dabs = {{
            op = "pushpull",
            x = t.dSpot.x + 1500, y = t.dSpot.y, z = t.dSpot.z + 1500,
            sz = 400, int = 300, p = 0, l = 0,
          }},
        }})
      elseif s.nStageTime >= 8.0 then
        Record("bq_terrain_during_preview", false, "failed to open local placement preview")
        SetStage("bq_flood")
      end
    elseif t.sPhase == "hold" then
      if s.nStageTime - t.nHoldStart >= 2.0 then
        t.nAppliedWhileOpen = Stat("applied terrain stroke") - t.nTerrain0
        t.sPhase = "closing"
        t.coClose = coroutine.create(function()
          local waitTok = api.undo.CancelPreview(t.previewToken)
          while not api.undo.IsOperationComplete(waitTok) do
            coroutine.yield()
          end
          t.previewToken = nil
        end)
      end
    elseif t.sPhase == "closing" then
      if coroutine.status(t.coClose) ~= "dead" then
        coroutine.resume(t.coClose)
      end
      if t.previewToken == nil then
        t.sPhase = "resume"
        t.nCloseAt = s.nStageTime
      end
    elseif t.sPhase == "resume" then
      local nAfter = Stat("applied terrain stroke") - t.nTerrain0
      local nFails = Stat("apply failed") - t.nFails0
      if (nAfter >= 1 and TerrainSync.IsIdle() and BuildSync.IsIdle()) or (s.nStageTime - t.nCloseAt >= 12.0) then
        local bOk = t.nAppliedWhileOpen == 0 and nAfter >= 1 and nFails == 0
        Record("bq_terrain_during_preview", bOk, string.format(
          "whilePreviewOpen=%d afterClose=%d fails=%d", t.nAppliedWhileOpen, nAfter, nFails))
        SetStage("bq_flood")
      end
    end
  end

  -- Last: on the broken build nothing after this reaches diag.log, so the runner reports a timeout.
  local StepFlood = function()
    if s.nStageTime < c_nFloodDelay then
      return -- the order check's own line must leave first
    end
    if not bq.bFlooded then
      bq.bFlooded = true
      local sPad = string.rep("x", c_nFloodLineBytes)
      for i = 1, c_nFloodLines do
        Bridge.Log("flood " .. i .. " " .. sPad)
      end
      Bridge.SendCommand("status")
      bq.nVersion = Bridge.GetSession().nVersion or 0
      return
    end
    if s.nStageTime >= c_nFloodWait then
      local bAnswered = (Bridge.GetSession().nVersion or 0) > bq.nVersion
      Record("bq_flood", bAnswered, "DLL answered after " .. c_nFloodLines .. " lines: " .. tostring(bAnswered))
      SetStage("cleanup")
    end
  end

  return {
    bq_order = StepOrder,
    bq_busy = StepBusy,
    bq_own = StepOwn,
    bq_premade = StepPremade,
    bq_burst = StepBurst,
    bq_dlc_guard = StepDlcGuard,
    bq_terrain_during_preview = StepTerrainDuringPreview,
    bq_flood = StepFlood,
  }
end
