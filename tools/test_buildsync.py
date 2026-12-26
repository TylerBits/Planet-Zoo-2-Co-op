"""Offline smoke test for src/ovl_mod/pz2coop.buildsync.lua (run: python tools/test_buildsync.py).

Loads the module in a stock Lua (lupa) with fake game APIs and checks one loose part end to end:
local place -> blueprint saved + place packet (k="p"), then a remote delete for that part is applied.
Catches runtime errors (nil fields, wrong names) that the syntax check cannot. Needs: pip install lupa.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.buildsync.lua").read_text(encoding="utf-8")

HARNESS = r"""
local log, packets, destroyed = {}, {}, {}
local function vec(x, y, z) return {GetX = function() return x end, GetY = function() return y end,
  GetZ = function() return z end} end
local parts = {[501] = {name = "Feeder_AquaticStation_Fish", pos = vec(10, 2, 30)}}
local receivers = {}
local hierarchyMT = {}
hierarchyMT.__index = hierarchyMT
for _, name in ipairs({"EditExistingPart", "EditExistingParts", "DestroyExistingPart", "DestroyExistingParts"}) do
  hierarchyMT[name] = function() return {} end
end
hierarchyMT.GetFullUndoChangeList = function() return {} end
hierarchyMT.CreateCompositeObject = function() return {Destroy = function() end, GetOBB = function() return nil end,
  GetFlattenTerrainToggleState = function() return 2 end, CompositeAlignmentType_ItemAligned = 1,
  DecayCompositeAlignmentType = function() end, AlignCompositeRotation = function() end,
  SetCompositeOriginToOBBCentre = function() end, SetTransform = function(_, t) lastTransform = t end} end
hierarchyMT.IsLoadedBlueprintReadyForEditing = function() return true end
hierarchyMT.GetTerrainEditOperation = function() return {} end
hierarchyMT.AddBlueprintToCompositeObject = function() end
hierarchyMT.SetPerformTerrainModificationsModifyVolumes = function(_, b) terrainEdits = b end
local tWorldAPIs = {
  scenery_group = {
    TryGetBuildingGroupForPart = function() return nil end,
    CalculateBuildingGroupAABB = function() error("not a group") end,
  },
  placement = {GetPartResourceName = function(_, id) return parts[id] and parts[id].name end},
  scenery_puppets = {
    PlacementIDToEntityID = function(_, id) return parts[id] and id + 1000 end,
    EntityIDToPlacementID = function(_, e) return (e and parts[e - 1000]) and (e - 1000) or nil end,
  },
  spatial = {
    Flag_Scenery = 2,
    Flag_Enrichment = 16,
    SphereQuery = function(_, vPos, nRadius)
      local hits = {}
      for id, p in pairs(parts) do
        local dx = p.pos:GetX() - vPos:GetX()
        local dy = p.pos:GetY() - vPos:GetY()
        local dz = p.pos:GetZ() - vPos:GetZ()
        if dx*dx + dy*dy + dz*dz <= nRadius*nRadius then
          table.insert(hits, id + 1000)
        end
      end
      return hits
    end,
  },
  transform = {
    CalculateWorldTransform = function(_, e)
      local p = parts[e - 1000]
      if not p then return nil end
      return {GetPos = function() return p.pos end,
        GetOr = function() return {ToYawPitchRoll = function() return vec(1.5, 0, 0) end} end}
    end,
    GetParent = function() return nil end,
  },
  worldserialisation = {CreateSaveSelection = function() return {AddEntityID = function() end} end},
  scenery = {AddSceneryToBlueprintSelection = function() end, AddGroupToBlueprintSelection = function() end},
  editors = {
    CreateUndoOperationsHierarchy = function() return setmetatable({}, hierarchyMT) end,
    FlattenTerrain_LockedNeverFlatten = 1, TerrainActionType_PathJoinPartFlatten = 3, TerrainActionType_None = 0,
    SetTerrainActionOnMoveObject = function(_, _, nAction) terrainAction = nAction end,
    GetIsTutorialActive = function() return tutorialActive end,
    SetIsTutorialActive = function(_, b) tutorialActive = b end,
  },
  facilities = {GetAllHabitatsEntityIDs = function() return {} end},
  gameterrain = {SetTerrainEditOpCollisionFlags = function() end, CheckLakesMode_Off = 0,
    SetTerrainEditOpGridRenderingEnabled = function(_, _, b) gridOn = b end,
    ClearPreviewRenderGeometry = function(_, e) previewCleared = e end},
  voxelterrain = {GetPrimaryVoxelTerrainEntityID = function() return 77 end},
  habitat = {GetHabitatIDFromEntityID = function() end},
  habitatboundary = {GetBoundaryObjectsForHabitat = function() end},
  money = {GetCash = function() end, ModifyCash = function() end},
  -- the active editor runs requested undo operations (editors.shared.baseeditmode.lua:155); here at once
  ModeHelperComponent = {GetCurrentMode = function() return editMode end},
}
editorBusy = false
editorRuns = 0
tutorialActive = false
tutorialActiveDuringEditorRun = nil
editorRefuse = false
editMode = {
  HasRequestedChange = function() return editorBusy end,
  RequestUndoOperation = function(_, fn, _, post)
    editorRuns = editorRuns + 1
    fn(setmetatable({}, hierarchyMT))
    tutorialActiveDuringEditorRun = tutorialActive
    if not editorRefuse and post then post() end
    return true
  end,
}
local token = {}
api = {
  world = {GetWorldAPIs = function() return tWorldAPIs end},
  undo = {
    PreviewChangeList = function() return token, token end, IsOperationComplete = function() return true end,
    CanCommitPreview = function() return true end, CommitPreview = function() return token end,
    CancelPreview = function() return token end, Checkpoint = function() end, ClearHistory = function() end,
    GetCommitFailReasons = function() return {} end,
    IsPreviewingChangeList = function() return previewing end, IsBusy = function() return false end,
    CanUndo = function() return false end, CanRedo = function() return false end,
  },
  messaging = setmetatable({
    RegisterReceiver = function(n, fn) receivers[n] = fn end, UnregisterReceiver = function() end,
  }, {__index = function(_, k) return k end}),
  game = {GetEnvironment = function() return {RequireInterface = function() return {
    SaveBlueprintToFile = function() return true end,
    LoadBlueprintFromFile = function(_, f) loaded = f return true end} end} end},
}
local Bridge = {
  Log = function(s) table.insert(log, s) end, Flush = function() end,
  IsApplying = function() return Bridge_applying end,
  GetBase = function() return nil end,
  BeginApply = function() Bridge_applying = true end, EndApply = function() Bridge_applying = false end,
  GetPrefix = function() return "/run/PZ2Coop/" end,
  GetRole = function() return "host" end,
  SendPacket = function(n, f, d) table.insert(packets, {n = n, f = f, d = d}) end,
}
Bridge_applying = false
local stubs = {
  Vector3 = {new = function(_, x, y, z) return vec(x, y, z) end},
  TransformQ = {Identity = {WithPos = function(_, v) return v end},
    FromOrPos = function(q, v) return {q = q, pos = v} end},
  Quaternion = {FromYawPitchRoll = function(v) return {ypr = v} end},
  ["PZ2Coop.Bridge"] = Bridge,
  ["Editors.Shared.BaseEditMode"] = {GetModeHelperEntity = function() return 1 end, SetNewMode = function() end},
  -- the HUD greys out undo/redo (and Ctrl+Z) from api.undo.CanUndo/CanRedo (windows.mainhud.lua:1792)
  ["Windows.MainHUD"] = {RequestUndoRedo = function() end,
    UpdateDisplay = function() hudCanUndo, hudCanRedo = api.undo.CanUndo(), api.undo.CanRedo() end},
  ["Editors.Scenery.SceneryEditHelper"] = {
    Yielding_CreateNewPart_Scenery = function(_, name)
      created = {name = name}
      return {SetTransform = function(_, t) created.transform = t end}
    end,
    NonYielding_AddPartToDestroyIntoCompositeObject = function(_, _, id) table.insert(destroyed, id) end,
    Yielding_DestroyCompositeContents = function() end,
  },
  -- vanilla methods the premade hook wraps (editors.blueprint.blueprintplacementmode.lua)
  ["Editors.Blueprint.BlueprintPlacementMode"] = {
    Init = function() end, Shutdown = function() end, OnTryCommitCheck = function() end,
    OnFailedCommit = function() end, FeaturePlaced = function() end,
    _GetBlueprintFileFromDatabase = function(_, id)
      if id == 42 then return "Blueprints/Aviary42.bp" end
      if id == 11104 then return "/run/Blueprints/Habitats/HAB_Afri_Avian_L.blueprint" end
      return nil
    end,
  },
  ["Editors.Scenery.Utils.SceneryUtils"] = {SetInitialBoundingBoxPlacement = function() end},
}
require = function(name)
  if stubs[name] then return stubs[name] end
  error("module not stubbed: " .. name)
end
-- The chunk fills the table module(...) returns; capture it.
local captured
module = function() captured = {} return captured end
load(SOURCE, "buildsync")()
local BuildSync = captured
"""

CHECKS = r"""
local function has(pattern) for _, l in ipairs(log) do if string.find(l, pattern, 1, true) then return true end end return false end
BuildSync.Install(function() end)
-- local placement of a loose part: commit message, then settle on the next update
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 501}})
BuildSync.Update(0.1, true)   -- settle -> Emit place -> packet (parts are sent as parameters, no file)
assert(has("local place part 501 (Feeder_AquaticStation_Fish)"), "local place not logged:\n" .. table.concat(log, "\n"))
assert(#packets == 1 and packets[1].n == 0x20 and packets[1].d.k == "p" and packets[1].f == nil,
  "place packet missing, wrong kind or has a file")
local d = packets[1].d
assert(d.n == "Feeder_AquaticStation_Fish" and d.x == 1000 and d.yaw == 1500, "place packet payload wrong")
-- the same packet arriving from the friend re-creates the part by name with position + rotation, handed
-- to the active editor once it is idle (own change lists crashed the engine for single parts)
editorBusy = true
BuildSync.OnPacket({nType = 0x20, tData = {x = 6000, y = 200, z = 3000, k = "p", n = d.n, yaw = d.yaw, pitch = 0, roll = 0}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(created == nil, "remote part was created while the editor was busy")
assert(has("waits for an idle editor"), "wait not logged")
editorBusy = false
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(has("handed to the active editor"), "not handed to the editor:\n" .. table.concat(log, "\n"))
assert(created and created.name == d.n, "remote part not created:\n" .. table.concat(log, "\n"))
assert(created.transform.pos.GetX() == 60 and created.transform.q.ypr.GetX() == 1.5, "remote part transform wrong")
-- remote delete of that part arrives
BuildSync.OnPacket({nType = 0x21, tData = {x = 1000, y = 200, z = 3000, r = 250, k = "p", n = "Feeder_AquaticStation_Fish"}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(destroyed[1] == 501, "remote part delete not applied:\n" .. table.concat(log, "\n"))
assert(has("remote part delete applied"), "remote delete not logged:\n" .. table.concat(log, "\n"))
-- own undo per player: the local place of part 501 is journaled; Ctrl+Z deletes it here AND tells the partner,
-- Ctrl+Y places it again here AND tells the partner
local nBefore, nDestroyed = #packets, #destroyed
created = nil
assert(BuildSync.HandleUndoRedo(true) == true, "undo not handled")
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(packets[nBefore + 1].n == 0x21 and packets[nBefore + 1].d.k == "p" and packets[nBefore + 1].d.n == "Feeder_AquaticStation_Fish",
  "undo did not send the delete")
assert(#destroyed == nDestroyed + 1 and destroyed[#destroyed] == 501, "undo did not delete the part locally")
assert(BuildSync.HandleUndoRedo(false) == true, "redo not handled")
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(packets[nBefore + 2].n == 0x20 and packets[nBefore + 2].d.yaw == 1500, "redo did not send the place")
assert(created and created.name == "Feeder_AquaticStation_Fish", "redo did not re-create the part locally")
assert(has("undo: undo of 1 change(s): 1 done") and has("undo: redo of 1 change(s): 1 done"), table.concat(log, "\n"))
assert(BuildSync.HandleUndoRedo(false) == true and has("undo: nothing to redo"), "empty redo not handled")
-- remote applies clear the game's history; the HUD must still offer undo from our own journal (1 entry now),
-- while editor code outside the HUD keeps seeing the game's real answer
local MainHUD = require("Windows.MainHUD")
MainHUD.UpdateDisplay(MainHUD)
assert(hudCanUndo == true and hudCanRedo == false, "HUD undo not enabled from the journal")
assert(api.undo.CanUndo() == false, "CanUndo override leaked outside the HUD")
-- a friend's building arrives while this player holds an item (live preview): it goes through the
-- player's editor at once instead of waiting until the item is put down
previewing = true
local nRuns = editorRuns
BuildSync.OnPacket({nType = 0x20, sFile = "/run/PZ2Coop/rx_0.bin", tData = {x = 9000, y = 100, z = 4000}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(editorRuns == nRuns + 1 and has("group handed to the active editor"),
  "building did not go through the editor while previewing:\n" .. table.concat(log, "\n"))
assert(not has("remote action waits: player is previewing a change"), "building waited for the preview")
assert(terrainEdits == true, "remote building placed with terrain edits off (no ground flatten/paint)")
assert(terrainAction == 3, "remote building skipped the vanilla flatten/join terrain action (got " .. tostring(terrainAction) .. ")")
previewing = false
assert(not has("job failed"), "a job failed:\n" .. table.concat(log, "\n"))
-- Pre-existing save parts (never seen in s.tSeen) are discovered via spatial:SphereQuery on remote delete
parts[777] = {name = "pl_gutter_01_straight_2m", pos = vec(52.18, 0.17, 121.16)}
tutorialActive = true
local nDesBefore = #destroyed
BuildSync.OnPacket({nType = 0x21, tData = {h = 0, x = 5218, y = 17, z = 12116, r = 250, k = "p", n = "pl_gutter_01_straight_2m"}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(#destroyed == nDesBefore + 1 and destroyed[#destroyed] == 777,
  "pre-existing save part not found/deleted via spatial query:\n" .. table.concat(log, "\n"))
assert(tutorialActiveDuringEditorRun == false and tutorialActive == true,
  "tutorial restriction must be suspended during remote apply and restored after")
-- Batch Demolish (DestroyExistingParts with a BuildingPartSet) captures ALL parts via GetPartIDCollection()
parts[801] = {name = "pl_barrel_01", pos = vec(53.95, -0.01, 125.48)}
parts[802] = {name = "pl_spade", pos = vec(55.59, -0.03, 126.60)}
parts[803] = {name = "pl_rope_02_pile", pos = vec(52.86, -0.01, 123.45)}
local fakePartSet = {
  GetPartIDCollection = function() return {801, 802, 803} end,
  GetOnePartID = function() return 801 end,
}
local clh = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
clh:DestroyExistingParts(fakePartSet)
parts[801], parts[802], parts[803] = nil, nil, nil
local nPktsBeforeBatch = #packets
receivers.MsgType_PlacementPartCommittedMessage({
  {nPlacementPartID = 801}, {nPlacementPartID = 802}, {nPlacementPartID = 803},
})
BuildSync.Update(0.1, true)
assert(#packets == nPktsBeforeBatch + 3,
  "batch demolish should send all 3 deleted parts, got " .. tostring(#packets - nPktsBeforeBatch))
-- Refused editor commit exits promptly (within 3 ticks) instead of blocking for 30 s
editorRefuse = true
BuildSync.OnPacket({nType = 0x20, tData = {x = 6000, y = 200, z = 3000, k = "p", n = "HB_Nest_WaterPlatform_Large", yaw = 0, pitch = 0, roll = 0}})
-- It first waits 1 s after the batch demolish commit above (c_nAfterLocalCommit: a remote part handed over
-- mid-commit crashed the engine), then must exit within a few ticks
for _ = 1, 5 do BuildSync.Update(0.1, true) end
assert(not has("refused by the active editor"), "remote editor op ran right after the player's own commit")
for _ = 1, 10 do BuildSync.Update(0.1, true) end
editorRefuse = false
assert(has("refused by the active editor"), "refused editor op did not exit promptly:\n" .. table.concat(log, "\n"))
assert(tutorialActive == true and not Bridge.IsApplying(), "guards leaked after refused editor commit")
-- A part changed and changed back while settles are held (RegionSync's undo + redo) is not sent
parts[810] = {name = "pl_spade", pos = vec(10, 0, 10)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 810}})
BuildSync.Update(0.1, true)
local nHeld = #packets
BuildSync.HoldSettle(0.3)
local tSpade = parts[810]
parts[810] = nil
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 810}})
BuildSync.Update(0.1, true)
assert(#packets == nHeld, "a held settle was sent")
parts[810] = tSpade
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 810}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(#packets == nHeld, "an undo and its redo were sent as edits")
local summary = BuildSync.Summary()
assert(string.find(summary, "parts seen=4", 1, true), "summary wrong: " .. summary)
-- Premade (game database) blueprint: sent ONCE as id + transform; its pieces are not sent one by one
-- (an aviary got mirrored several times, half the copies without decoration, none with its terrain edits)
local BPM = require("Editors.Blueprint.BlueprintPlacementMode")
for _ = 1, 20 do BuildSync.Update(0.1, true) end -- past the refused op's remote-commit grace window
local mode ={tGameBlueprint = {blueprintID = 42}}
BPM.Init(mode)
local mo = {GetTransform = function() return {GetPosition = function() return vec(100.5, 2, -30.25) end,
  GetOrientation = function() return {ToYawPitchRoll = function() return vec(0.785398, 0, 0) end} end} end}
local nP = #packets
BPM.OnTryCommitCheck(mode, mo)
parts[901] = {name = "pl_aviary_perch", pos = vec(101, 2, -30)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 901}})
BuildSync.Update(0.1, true)
assert(#packets == nP, "premade piece was sent on its own")
assert(has("is part of premade blueprint 42, not sent separately"), table.concat(log, "\n"))
BPM.FeaturePlaced(mode)
local bp = packets[nP + 1]
assert(#packets == nP + 1 and bp.n == 0x20 and bp.f == nil and bp.d.k == "bp" and bp.d.id == 42 and
  bp.d.x == 10050 and bp.d.y == 200 and bp.d.z == -3025 and bp.d.yaw == 0.785398 and bp.d.pitch == 0,
  "premade packet missing or wrong")
assert(BuildSync.IsPremadeQuiet(), "premade window not open after placement")
for _ = 1, 40 do BuildSync.Update(0.1, true) end
assert(not BuildSync.IsPremadeQuiet(), "premade window never closed")
-- Ctrl+Y of a ready-made habitat places the blueprint again, here and at the friend: 17 single changes and a rebuilt
-- ground took over 4 s and left the ground up to 1 m off (two PCs, 2026-12-26)
do
  BPM.Shutdown(mode) -- blueprints wait while the blueprint tool is open
  local nU = #packets
  -- Ctrl+Z while a change is being applied: the bridge would drop its packets, so the friend kept the building
  -- (two PCs, 2026-12-27). It waits for the change to end, and runs once.
  Bridge_applying = true
  MainHUD.RequestUndoRedo(MainHUD, true)
  BuildSync.Update(0.1, true)
  assert(#packets == nU, "Ctrl+Z ran while a change was being applied")
  Bridge_applying = false
  for _ = 1, 20 do BuildSync.Update(0.1, true) end
  assert(#packets == nU + 1 and packets[#packets].n == 0x21, "premade undo does not delete its piece")
  parts[901] = nil
  loaded = nil
  assert(BuildSync.HandleUndoRedo(false) == true)
  local d = packets[#packets].d
  assert(#packets == nU + 2 and d.k == "bp" and d.id == 42 and d.x == 10050 and d.z == -3025 and d.yaw == 0.785398,
    "premade redo is not one blueprint packet")
  for _ = 1, 20 do BuildSync.Update(0.1, true) end
  assert(loaded == "Blueprints/Aviary42.bp", "premade redo did not place the blueprint here")
  assert(#packets == nU + 2, "premade redo sent more than the blueprint")
  for _ = 1, 60 do BuildSync.Update(0.1, true) end
  -- the step can be undone again
  assert(BuildSync.HandleUndoRedo(true) == true)
  assert(packets[#packets].n == 0x21, "premade redo cannot be undone")
  for _ = 1, 20 do BuildSync.Update(0.1, true) end
  -- a later edit that joined the step is not in the blueprint: then every change is redone as before
  BuildSync.HandleUndoRedo(false)
  for _ = 1, 300 do BuildSync.Update(0.1, true) end
  local nFollow = 0
  assert(BuildSync.JournalFollowUp(nil, {x0 = 10000, x1 = 10100, z0 = -3100, z1 = -3000}, function() nFollow = nFollow + 1 end))
  BuildSync.HandleUndoRedo(true)
  for _ = 1, 20 do BuildSync.Update(0.1, true) end
  BuildSync.HandleUndoRedo(false)
  assert(nFollow == 2 and packets[#packets].d.k == "p", "a joined later edit was lost by the redo")
  for _ = 1, 40 do BuildSync.Update(0.1, true) end
  nP = #packets - 1
  BPM.Init(mode)
end
-- refused commit: nothing sent, window closed at once
BPM.OnTryCommitCheck(mode, mo)
BPM.OnFailedCommit(mode)
BPM.FeaturePlaced(mode)
assert(#packets == nP + 1 and not BuildSync.IsPremadeQuiet(), "refused premade commit sent or kept the window")
-- A premade far wider than its move object's box: a piece 60 m from the centre was sent alone too, so the friend had it
-- twice (habitat 55502: 26 objects instead of 21, two PCs, 2026-12-26)
do
  local nW, nU = #packets, 0
  BPM.OnTryCommitCheck(mode, mo)
  parts[911] = {name = "pl_aviary_perch", pos = vec(101, 12, -30)}
  parts[912] = {name = "pl_aviary_perch", pos = vec(160.5, 12, -30)}
  receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 911}, {nPlacementPartID = 912}})
  BuildSync.Update(0.1, true)
  assert(#packets == nW, "a far piece of the premade was sent on its own")
  BPM.FeaturePlaced(mode)
  assert(#packets == nW + 1 and packets[#packets].d.k == "bp", "wide premade not sent whole")
  for _ = 1, 40 do BuildSync.Update(0.1, true) end
  -- the window closed: an own piece at that distance is an edit again
  parts[913] = {name = "pl_rock_01", pos = vec(161, 12, -34)}
  receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 913}})
  for _ = 1, 5 do BuildSync.Update(0.1, true) end
  assert(#packets == nW + 2, "an own piece after the premade was not sent")
  nP = #packets - 1
end
-- own (local save) blueprint: no k = "bp", pieces go as before
local mLocal = {tLocalBlueprint = {saveToken = 1}}
BPM.OnTryCommitCheck(mLocal, mo)
parts[902] = {name = "pl_rock_01", pos = vec(103, 2, -31)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 902}})
BuildSync.Update(0.1, true)
BPM.FeaturePlaced(mLocal)
assert(#packets == nP + 2 and packets[nP + 2].d.k == "p" and packets[nP + 2].d.n == "pl_rock_01",
  "own-save blueprint piece not sent as before")
BPM.Shutdown(mode) -- the tool closes after placing; remote blueprints wait for the shared slot until then
-- receiver: loads the SAME database file and commits it on the sender's transform with the vanilla terrain step
loaded, lastTransform, terrainEdits, terrainAction, gridOn, previewCleared = nil, nil, nil, nil, nil, nil
BuildSync.OnPacket({nType = 0x20, tData = {k = "bp", id = 42, x = 15050, y = 200, z = -3025, yaw = 0.785398, pitch = 0, roll = 0}})
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(loaded == "Blueprints/Aviary42.bp", "premade not loaded from the database file: " .. tostring(loaded) ..
  "\n" .. table.concat(log, "\n"))
assert(lastTransform and lastTransform.pos.GetX() == 150.5 and lastTransform.pos.GetZ() == -30.25 and
  lastTransform.q.ypr.GetX() == 0.785398, "premade transform wrong")
assert(terrainEdits == true and terrainAction == 3, "premade committed without the vanilla terrain step")
-- the terrain grid preview stayed drawn over the mirrored premade's repainted ground until the next preview
assert(gridOn == false and previewCleared == 77, "terrain grid preview left on after the remote premade")
assert(has("remote premade blueprint 42 applied"), table.concat(log, "\n"))
assert(BuildSync.IsPremadeQuiet(), "receiver does not absorb its own premade echoes")
-- a second premade of the friend right after: late walls of the first are still the friend's, not an own edit
do
  assert(not BuildSync.InOtherPremade(15000, -3100, 15100, -3000), "a window was kept with nothing taking it over")
  local tKeep = lastTransform
  BuildSync.OnPacket({nType = 0x20, tData = {k = "bp", id = 42, x = 45050, y = 200, z = -3025, yaw = 0, pitch = 0, roll = 0}})
  for _ = 1, 10 do BuildSync.Update(0.1, true) end
  assert(lastTransform ~= tKeep, "second remote premade not placed")
  assert(BuildSync.InOtherPremade(15000, -3100, 15100, -3000), "walls of the first of two quick premades would be sent back")
  assert(not BuildSync.InOtherPremade(25000, -3100, 25100, -3000), "an own edit elsewhere would be swallowed")
  for _ = 1, 60 do BuildSync.Update(0.1, true) end
  assert(not BuildSync.InOtherPremade(15000, -3100, 15100, -3000), "the kept window never closes")
end
for _ = 1, 40 do BuildSync.Update(0.1, true) end
-- bad ids never load anything (the path always comes from the local database)
loaded = nil
for _, bad in ipairs({"42", -1, 7, 4.5}) do
  BuildSync.OnPacket({nType = 0x20, tData = {k = "bp", id = bad, x = 0, y = 0, z = 0, yaw = 0, pitch = 0, roll = 0}})
end
BuildSync.OnPacket({nType = 0x20, tData = {k = "bp", id = 42, x = 0, y = 0, z = 0, yaw = 0 / 0, pitch = 0, roll = 0}})
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(loaded == nil and has("not in the local database"), "bad premade id loaded something")
-- a part the loaded zoo already holds is not placed again when it was replayed after a join; a live one is, and so is
-- a replayed one that is missing
created = nil
BuildSync.OnPacket({nType = 0x20, bReplay = true, tData = {k = "p", n = "pl_rock_01", x = 10300, y = 200, z = -3100}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(created == nil and has("is already in the loaded zoo"), "replayed duplicate placed")
BuildSync.OnPacket({nType = 0x20, bReplay = true, tData = {k = "p", n = "pl_rock_01", x = 10900, y = 200, z = -3100}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(created and created.name == "pl_rock_01", "replayed missing part not placed")
created = nil
BuildSync.OnPacket({nType = 0x20, tData = {k = "p", n = "pl_rock_01", x = 10300, y = 200, z = -3100}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(created and created.name == "pl_rock_01", "live part treated as a replay")
-- Deletes of stacked parts carrying one place take each part once: a destroy composite holding one part twice never
-- finished its preview and stalled the editor 30 s (live bw_delete_batch, 2026-12-06)
local nStack = #destroyed
for k = 0, 3 do
  parts[781 + k] = {name = "pl_stack", pos = vec(300, 2, 300 + k * 0.5)}
end
for _ = 1, 4 do
  BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = "pl_stack", h = 0, x = 30000, y = 200, z = 30000, r = 2500}})
end
for _ = 1, 20 do BuildSync.Update(0.1, true) end
local tStackIds = {}
for i = nStack + 1, #destroyed do
  assert(not tStackIds[destroyed[i]], "stacked part " .. tostring(destroyed[i]) .. " destroyed twice in one batch")
  tStackIds[destroyed[i]] = true
end
assert(#destroyed == nStack + 4 and tStackIds[781] and tStackIds[784], "stacked deletes did not take 4 parts:\n" ..
  table.concat(log, "\n"))
-- While a blueprint tool is open a remote place waits; a delete inside its footprint must wait behind it, a delete
-- elsewhere must not (plan build_queue: the overtaking delete left the building standing)
BPM.Init(mode)
loaded = nil
local nGone = #destroyed
parts[903] = {name = "pl_rock_far", pos = vec(500, 2, 500)}
parts[904] = {name = "pl_rock_near", pos = vec(700, 2, 700)}
BuildSync.OnPacket({nType = 0x20, sFile = "/run/PZ2Coop/rx_7.bin", tData = {x = 70000, y = 200, z = 70500, ex = 1200, ez = 400}})
BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = "pl_rock_near", h = 904, x = 70000, y = 200, z = 70000, r = 250}})
BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = "pl_rock_far", h = 903, x = 50000, y = 200, z = 50000, r = 250}})
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(loaded == nil and #destroyed == nGone + 1 and destroyed[#destroyed] == 903,
  "delete order wrong while the blueprint tool is open")
BPM.Shutdown(mode)
for _ = 1, 40 do BuildSync.Update(0.1, true) end
assert(loaded == "/run/PZ2Coop/rx_7.bin" and #destroyed == nGone + 2 and destroyed[#destroyed] == 904,
  "waiting place or its delete not applied after the tool closed")
-- PerformOp preserves scale, sign text/font, custom texture and flexicolours on own-undo/redo
local flexiSet = {}
tWorldAPIs.scenery.GetPartScaleData = function(_, id)
  return id == 910 and {nScale = 1.75} or {nScale = 1.0}
end
tWorldAPIs.scenery.IsSignPart = function(_, id) return id == 910 end
tWorldAPIs.scenery_signage = {
  GetTextOnSign = function(_, id) return id == 910 and "Zoo Entrance" or nil end,
  GetFontOnSign = function(_, id) return id == 910 and "BoldSans" or nil end,
  SetTextOnSign = function() end,
  SetFontOnSign = function() end,
}
tWorldAPIs.scenery.CreateBuildingPartSet = function()
  local ids = {}
  return {Add = function(_, id) table.insert(ids, id) end, _ids = ids}
end
tWorldAPIs.scenery_flexicolour = {
  GetFlexiColourForPartSet = function(_, ps)
    if ps._ids[1] == 910 then
      return {Metal = {{vColour = vec(0.5, 0.25, 0.75)}}}
    end
    return {}
  end,
}
local origCreateScenery = require("Editors.Scenery.SceneryEditHelper").Yielding_CreateNewPart_Scenery
require("Editors.Scenery.SceneryEditHelper").Yielding_CreateNewPart_Scenery = function(clh, name)
  local mo = origCreateScenery(clh, name)
  mo.SetScale = function(_, sc) mo.scale = sc end
  mo.SetColour = function(_, tag, isPat, v)
    local col = v or isPat
    flexiSet[tag] = {col:GetX(), col:GetY(), col:GetZ()}
  end
  return mo
end
for _ = 1, 15 do BuildSync.Update(0.1, true) end
parts[910] = {name = "Sign_Custom_01", pos = vec(20, 2, 20)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 910}})
BuildSync.Update(0.1, true)
local p910 = packets[#packets].d
assert(p910.sc == 1750 and p910.st == "Zoo Entrance" and p910.sf == "BoldSans" and
  type(p910.fc) == "table" and p910.fc[1] == "Metal" and p910.fc[2] == 500,
  "part place missing scale/sign/flexicolour")
local nPUndo = #packets
assert(BuildSync.HandleUndoRedo(true) == true) -- undo place -> delete
assert(BuildSync.HandleUndoRedo(false) == true) -- redo place -> must preserve sc/st/sf/fc
local pRedo = packets[nPUndo + 2].d
assert(pRedo.sc == 1750 and pRedo.st == "Zoo Entrance" and pRedo.sf == "BoldSans" and
  type(pRedo.fc) == "table" and pRedo.fc[1] == "Metal" and pRedo.fc[2] == 500,
  "own-redo dropped scale/sign/flexicolour")
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(flexiSet.Metal ~= nil and math.abs(flexiSet.Metal[1] - 0.5) < 0.01, "flexicolour SetColour not applied on redo")
-- Partner-edit staleness check blocks Ctrl+Z when a remote peer edited the same area since
local blockedMsg = nil
BuildSync.SetUndoBlockedListener(function(msg) blockedMsg = msg end)
parts[911] = {name = "Rock_UndoGuard", pos = vec(30, 2, 30)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 911}})
BuildSync.Update(0.1, true)
BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {k = "p", n = "Rock_Partner", x = 3010, y = 200, z = 3010, yaw = 0, pitch = 0, roll = 0}})
local nBeforeBlock = #packets
assert(BuildSync.HandleUndoRedo(true) == true)
assert(#packets == nBeforeBlock and blockedMsg ~= nil, "undo did not block after partner edited the same area")
-- Batched loose-part send (>= 4 parts in one settle emits 1 k = "pb" packet) & single-editor-op receiver apply
for _ = 1, 20 do BuildSync.Update(0.1, true) end
local nBatchPkt0 = #packets
local tBatchMsgs = {}
for i = 1, 5 do
  parts[920 + i] = {name = "Bush_Batch", pos = vec(200 + i * 2, 2, 200)}
  table.insert(tBatchMsgs, {nPlacementPartID = 920 + i})
end
receivers.MsgType_PlacementPartCommittedMessage(tBatchMsgs)
BuildSync.Update(0.1, true)
assert(#packets == nBatchPkt0 + 1 and packets[#packets].d.k == "pb" and #packets[#packets].d.parts == 5,
  "5-part settle did not batch into one k=pb packet")
local nRunsBefore = editorRuns
BuildSync.OnPacket({nType = 0x20, tData = packets[#packets].d})
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(editorRuns == nRunsBefore + 1, "5-part batch should execute in 1 editor op, ran " .. tostring(editorRuns - nRunsBefore))
-- Receiver queue coalescing: 3 queued single-part place packets run in 1 editor op
for _ = 1, 15 do BuildSync.Update(0.1, true) end
nRunsBefore = editorRuns
for i = 1, 3 do
  BuildSync.OnPacket({nType = 0x20, tData = {k = "p", n = "Lamp_Coal", x = 40000 + i * 200, y = 200, z = 40000, yaw = 0, pitch = 0, roll = 0}})
end
for _ = 1, 15 do BuildSync.Update(0.1, true) end
assert(editorRuns == nRunsBefore + 1, "3 coalesced single-part packets should run in 1 editor op, ran " .. tostring(editorRuns - nRunsBefore))
-- CRS-01: own undo and redo of loose parts run in one editor change too, not one each (a guest crashed among 12 of them)
do
  local tMsgs = {}
  for i = 1, 5 do
    parts[930 + i] = {name = "Bush_OwnUndo", pos = vec(260 + i * 2, 2, 260)}
    table.insert(tMsgs, {nPlacementPartID = 930 + i})
  end
  receivers.MsgType_PlacementPartCommittedMessage(tMsgs)
  for _ = 1, 15 do BuildSync.Update(0.1, true) end
  for _, bUndo in ipairs({true, false}) do
    local nRuns0 = editorRuns
    assert(BuildSync.HandleUndoRedo(bUndo) == true)
    for _ = 1, 30 do BuildSync.Update(0.1, true) end
    assert(editorRuns == nRuns0 + 1, "own " .. (bUndo and "undo" or "redo") .. " of 5 parts should be 1 editor op, ran " ..
      tostring(editorRuns - nRuns0))
    for i = 1, 5 do parts[930 + i] = nil end -- the stand-in editor removes nothing from this list itself
  end
end
-- A piece of the own ready-made habitat, where the friend placed and removed the same piece 5 s before, is the player's
-- own: it was taken for an echo, missed the undo step and stayed on both PCs (two PCs, 2026-12-26)
do
  for _ = 1, 150 do BuildSync.Update(0.1, true) end
  BPM.Init(mode)
  BPM.Shutdown(mode)
  BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {k = "p", n = "pl_echo", x = 90000, y = 200, z = 90000, yaw = 0, pitch = 0, roll = 0}})
  for _ = 1, 50 do BuildSync.Update(0.1, true) end
  BPM.Init(mode)
  BPM.OnTryCommitCheck(mode, {GetTransform = function() return {GetPosition = function() return vec(900, 2, 900) end,
    GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
  parts[940] = {name = "pl_echo", pos = vec(900, 2, 900)}
  receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 940}})
  BuildSync.Update(0.1, true)
  BPM.FeaturePlaced(mode)
  BPM.Shutdown(mode)
  for _ = 1, 40 do BuildSync.Update(0.1, true) end
  local n0 = #packets
  BuildSync.HandleUndoRedo(true)
  assert(#packets == n0 + 1 and packets[#packets].n == 0x21 and packets[#packets].d.n == "pl_echo",
    "the own habitat's piece is missing from its undo step")
  for _ = 1, 40 do BuildSync.Update(0.1, true) end
  parts[940] = nil
end
-- Walls, ground and water of a ready-made habitat arrive after the next one was placed: they join their own habitat's
-- undo step, not a step of their own on top (Ctrl+Z three times left walls standing, two PCs, 2026-12-26)
do
  BPM.Init(mode)
  for i = 0, 1 do
    BPM.OnTryCommitCheck(mode, {GetTransform = function() return {GetPosition = function() return vec(1200 + 200 * i, 2, 1200) end,
      GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
    parts[950 + i] = {name = "pl_two", pos = vec(1200 + 200 * i, 2, 1200)}
    receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 950 + i}})
    BuildSync.Update(0.1, true)
    BPM.FeaturePlaced(mode)
  end
  BPM.Shutdown(mode)
  for _ = 1, 30 do BuildSync.Update(0.1, true) end
  assert(BuildSync.InPremadeLake(120000, 120000) and BuildSync.InPremadeLake(140000, 120000) and
    not BuildSync.InPremadeLake(300000, 0), "the water of the habitat before would be sent as an edit of its own")
  local nWalls = 0
  assert(BuildSync.JournalFollowUp(nil, {x0 = 119900, x1 = 120100, z0 = 119900, z1 = 120100}, function() nWalls = nWalls + 1 end),
    "late walls did not join their own habitat")
  assert(not BuildSync.JournalFollowUp(nil, {x0 = 300000, x1 = 300100, z0 = 0, z1 = 100}, function() end), "joined a far habitat")
  -- The ground goes back after the pieces are gone: under a standing object the brush left a bump of 19 cm.
  local nAtGround = nil
  assert(BuildSync.JournalFollowUp(nil, {x0 = 119900, x1 = 120100, z0 = 119900, z1 = 120100}, function() nAtGround = #packets end,
    nil, true))
  BuildSync.HandleUndoRedo(true)
  assert(nWalls == 0, "the first habitat's walls went with the second")
  BuildSync.HandleUndoRedo(true)
  assert(nWalls == 1, "the first habitat's walls stayed")
  assert(nAtGround == #packets and packets[#packets].n == 0x21, "the ground was restored before the pieces were removed")
  for _ = 1, 60 do BuildSync.Update(0.1, true) end
  parts[950], parts[951] = nil, nil
end
-- CRS-01: GetParent of an entity that is gone ends the game (PlanetZoo2.exe+0x21F0F6), pcall does not help. A list of
-- hits can hold such entities while a delete runs, so every one is checked first.
do
  local tW = api.world.GetWorldAPIs()
  local fnQuery, fnParent, fnHas, fnPlacement = tW.spatial.SphereQuery, tW.transform.GetParent, tW.transform.HasTransform,
    tW.scenery_puppets.EntityIDToPlacementID
  local bGameDied, nAsked = false, 0
  tW.spatial.SphereQuery = function() return {7001, 7002} end
  tW.scenery_puppets.EntityIDToPlacementID = function() return nil end
  tW.transform.HasTransform = function(_, e) return e ~= 7002 end
  tW.transform.GetParent = function(_, e)
    nAsked = nAsked + 1
    bGameDied = bGameDied or e == 7002
    return nil
  end
  BuildSync.Yielding_ListNear(0, 0, 0, 1000)
  assert(nAsked == 1 and not bGameDied, "CRS-01: asked for the parent of an entity that is gone")
  assert(BuildSync.ParentOf(7002) == nil and BuildSync.ParentOf(nil) == nil and not bGameDied, "CRS-01: ParentOf")
  tW.spatial.SphereQuery, tW.transform.GetParent, tW.transform.HasTransform = fnQuery, fnParent, fnHas
  tW.scenery_puppets.EntityIDToPlacementID = fnPlacement
end
-- Undo blueprint file pinning: a pinned clip file is skipped by NextClipFile
BuildSync.JournalRegion("path", {tPinnedFiles = {"clip_1.bin", "clip_2.bin"}})
assert(BuildSync.IsFilePinned("clip_1.bin") == true and BuildSync.IsFilePinned("clip_99.bin") == false, "file pinning check failed")
-- BLD-17: an edit on empty ground has no "before" file, so its list starts with a hole
BuildSync.JournalRegion("path", {tPinnedFiles = {nil, "clip_3.bin"}})
assert(BuildSync.IsFilePinned("clip_3.bin") == true, "BLD-17: a list starting with a hole pins nothing")
-- BLD-05a: Active MultiFeatureMove must hold remote jobs (calling RequestUndoOperation cancels vanilla Move preview & rubberbands!)
for _ = 1, 20 do BuildSync.Update(0.1, true) end
parts[930] = {name = "Bench_Move", pos = vec(50, 2, 50)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 930}})
BuildSync.Update(0.1, true)
local hMove = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
hMove:EditExistingPart(930) -- local player picks up bench 930 in MultiFeatureMove
editMode.sSubMode = "Move"
previewing = true
local nRunsDuringMove0 = editorRuns
BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {k = "p", n = "Lamp_Nearby", x = 5500, y = 200, z = 5000, yaw = 0, pitch = 0, roll = 0}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(editorRuns == nRunsDuringMove0,
  "BLD-05: remote job injected RequestUndoOperation during active Move preview (would cancel move and rubberband!)")
-- Local player commits the move to (52, 2, 50)
previewing = false
editMode.sSubMode = nil
parts[930].pos = vec(52, 2, 50)
local nPktBeforeMoveCommit = #packets
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 930}})
BuildSync.Update(0.1, true)
local bSawDel, bSawPlace = false, false
for i = nPktBeforeMoveCommit + 1, #packets do
  local pkt = packets[i]
  if pkt.n == 0x21 and pkt.d.n == "Bench_Move" and pkt.d.mv ~= nil then bSawDel = true end
  if pkt.n == 0x20 and pkt.d.n == "Bench_Move" and pkt.d.mv ~= nil and pkt.d.x == 5200 then bSawPlace = true end
end
assert(bSawDel and bSawPlace, "BLD-05: local move delete+place was lost after holding remote job")
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(editorRuns > nRunsDuringMove0, "BLD-05: queued remote job did not run after local move finished")
-- BLD-05b: Just-committed local move during remote grace window & overlapping remote area must NOT be swallowed as remote
parts[931] = {name = "Canopy_Move", pos = vec(60, 2, 60)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 931}})
BuildSync.Update(0.1, true)
for _ = 1, 10 do BuildSync.Update(0.1, true) end
-- Peer builds 3 m away -> finishes and opens nRemoteGraceUntil + tRemoteAreas covering (60, 60)
BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {k = "p", n = "Bush_Peer", x = 6300, y = 200, z = 6000, yaw = 0, pitch = 0, roll = 0}})
BuildSync.Update(0.05, true)
BuildSync.Update(0.05, true)
-- Local player had picked up 931 (NotePre recorded) and commits move to (62, 2, 60) within remote grace window
local hMove2 = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
hMove2:EditExistingPart(931)
parts[931].pos = vec(62, 2, 60)
local nPktBeforeGrace = #packets
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 931}})
BuildSync.Update(0.05, true)
local bGraceDel, bGracePlace = false, false
for i = nPktBeforeGrace + 1, #packets do
  local pkt = packets[i]
  if pkt.n == 0x21 and pkt.d.n == "Canopy_Move" and pkt.d.mv ~= nil then bGraceDel = true end
  if pkt.n == 0x20 and pkt.d.n == "Canopy_Move" and pkt.d.mv ~= nil and pkt.d.x == 6200 then bGracePlace = true end
end
assert(bGraceDel and bGracePlace, "BLD-05: local move committed during remote grace window was swallowed as remote!")
-- BLD-09, BLD-10, BLD-11: Premade blueprint scaling, habitat gate alignment, control-box offset, & bTerrainEditFailed fallback
for _ = 1, 15 do BuildSync.Update(0.1, true) end
local premadeLog = {align = nil, scale = nil, transform = nil, collisionArgs = nil}
local origCreateComp = hierarchyMT.CreateCompositeObject
local fakeContainsHabitat = true
local fakePreBoxOffset = {x = 0, y = 0, z = 0}
hierarchyMT.CreateCompositeObject = function()
  local mo = origCreateComp()
  mo.CompositeAlignmentType_HabitatGate = 7
  mo.ContainsHabitatBoundary = function() return fakeContainsHabitat end
  mo.DecayCompositeAlignmentType = function(_, nAlign) premadeLog.align = nAlign end
  mo.CanScale = function() return true end
  mo.SetScale = function(_, sc) premadeLog.scale = sc end
  local curPos = vec(0, 0, 0)
  mo.SetTransform = function(_, t)
    lastTransform = t
    premadeLog.transform = t
    curPos = t.pos
  end
  mo.GetControlPoint = function(_, vDir)
    return vec(curPos:GetX() + fakePreBoxOffset.x + vDir:GetX() * 5,
      curPos:GetY() + fakePreBoxOffset.y + vDir:GetY() * 2,
      curPos:GetZ() + fakePreBoxOffset.z + vDir:GetZ() * 5)
  end
  return mo
end
local origSetColl = tWorldAPIs.gameterrain.SetTerrainEditOpCollisionFlags
tWorldAPIs.gameterrain.SetTerrainEditOpCollisionFlags = function(_, op, ...)
  premadeLog.collisionArgs = {...}
  return origSetColl(_, op, ...)
end
local nPktPre0 = #packets
local senderMo = {
  GetTransform = function()
    return {
      GetPosition = function() return vec(80, 1, 90) end,
      GetOrientation = function() return {ToYawPitchRoll = function() return vec(1.57, 0, 0) end} end,
    }
  end,
  GetScale = function() return 1.6 end,
  GetFlattenTerrainToggleState = function() return 2 end,
  GetControlPoint = function(_, vDir)
    return vec(82 + vDir:GetX() * 5, 1 + vDir:GetY() * 2, 91 + vDir:GetZ() * 5)
  end,
}
BuildSync.NotePremadeCommit({blueprintID = 11104}, senderMo)
BuildSync.SendPremade()
local bpPkt = packets[#packets].d
assert(bpPkt.k == "bp" and bpPkt.id == 11104, "premade packet not emitted")
assert(bpPkt.sc == 1600, "BLD-09: premade packet missing uniform scale sc=1600 (got " .. tostring(bpPkt.sc) .. ")")
assert(bpPkt.dcx == 200 and bpPkt.dcz == 100, "BLD-10: premade packet missing control-box offset dcx/dcz")
-- Apply premade with first commit failing bTerrainEditFailed -> must fall back immediately without flatten and succeed!
local origCanCommit, origFailReasons = api.undo.CanCommitPreview, api.undo.GetCommitFailReasons
local nBpTries = 0
api.undo.CanCommitPreview = function()
  nBpTries = nBpTries + 1
  return nBpTries >= 2
end
api.undo.GetCommitFailReasons = function()
  return nBpTries == 1 and {bTerrainEditFailed = true} or {}
end
-- BLD-19: a remote premade waits for the own premade window (this sender just placed one) to close
for _ = 1, 40 do BuildSync.Update(0.1, true) end
fakePreBoxOffset = {x = 0, y = 0, z = 0} -- simulate 2 m X / 1 m Z pivot mismatch -> must shift +2m X, +1m Z
BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = bpPkt})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
api.undo.CanCommitPreview, api.undo.GetCommitFailReasons = origCanCommit, origFailReasons
hierarchyMT.CreateCompositeObject = origCreateComp
tWorldAPIs.gameterrain.SetTerrainEditOpCollisionFlags = origSetColl
assert(premadeLog.align == 7, "BLD-10: habitat premade did not use CompositeAlignmentType_HabitatGate (got " .. tostring(premadeLog.align) .. ")")
assert(premadeLog.scale ~= nil and math.abs(premadeLog.scale - 1.6) < 0.001,
  "BLD-09: premade receiver did not apply SetScale(1.6) (got " .. tostring(premadeLog.scale) .. ")")
assert(premadeLog.transform ~= nil and math.abs(premadeLog.transform.pos:GetX() - 82) < 0.05 and
  math.abs(premadeLog.transform.pos:GetZ() - 91) < 0.05,
  "BLD-10: premade receiver did not correct control-box offset before commit")
assert(nBpTries == 2 and terrainAction == 0 and terrainEdits == false,
  "BLD-11: bTerrainEditFailed did not fall back immediately to TerrainActionType_None (tries=" .. nBpTries .. " action=" .. tostring(terrainAction) .. ")")
assert(premadeLog.collisionArgs ~= nil and premadeLog.collisionArgs[1] == false,
  "BLD-11: premade did not relax terrain edit collision flags")
-- VEH-13: a group touched by a path gains a nameless joint part. No blueprint carries that part, so it must not count for
-- the group's key: the box centre moved by 4 m and the friend's outposts (and their cars) stood 4 m off.
do
  local sg = tWorldAPIs.scenery_group
  local fnBox, fnMembers = sg.CalculateBuildingGroupAABB, sg.GetGroupMembers
  local tMembers, nJoint, nMove = {941}, 0, 0
  parts[941] = {name = "FAC_Outpost", pos = vec(300, 0, 300)}
  parts[942] = {name = "", pos = vec(300, 0, 312)}
  parts[943] = {name = "Bench", pos = vec(301, 0, 301)}
  sg.GetGroupMembers = function() return tMembers end
  sg.CalculateBuildingGroupAABB = function() return vec(295 + nMove, 0, 295), vec(305 + nMove, 4, 305 + nJoint) end
  local tPlain = BuildSync.KeyOf(701)
  tMembers, nJoint = {942, 941}, 8
  local tJoined = BuildSync.KeyOf(701)
  assert(tPlain.z == 30000 and tJoined.sSig == tPlain.sSig, "VEH-13: a path joint moved the group's key: " .. tPlain.sSig ..
    " -> " .. tJoined.sSig)
  parts[941].pos, nMove = vec(305, 0, 300), 5
  local tMoved = BuildSync.KeyOf(701)
  assert(tMoved.x == 30500 and tMoved.z == 30000 and tMoved.nMembers == 1 and tMoved.sSig ~= tPlain.sSig,
    "VEH-13: a moved group with a joint must keep its own box, got " .. tMoved.sSig)
  nJoint = 9
  assert(BuildSync.KeyOf(701).ez == 1900, "VEH-13: a resized group must not keep its old box")
  nJoint = 8
  tMembers = {942, 941, 943}
  assert(BuildSync.KeyOf(701).ez == 1800, "VEH-13: an edited group must not keep its old box")
  sg.CalculateBuildingGroupAABB, sg.GetGroupMembers = fnBox, fnMembers
  parts[941], parts[942], parts[943] = nil, nil, nil
end
-- BLD-24: a changed building (delete + place with one mv) is swapped in ONE change: the old one never leaves a gap.
do
  local sg, sc = tWorldAPIs.scenery_group, tWorldAPIs.scenery
  local SEH = require("Editors.Scenery.SceneryEditHelper")
  local fnBox, fnMembers, fnTry, fnSet = sg.CalculateBuildingGroupAABB, sg.GetGroupMembers, sg.TryGetBuildingGroupForPart, sc.CreateBuildingPartSet
  local fnAdd, fnHier = SEH.NonYielding_AddSelectionToDestroyIntoCompositeObject, tWorldAPIs.editors.CreateUndoOperationsHierarchy
  local tGoneIDs, tHier = {}, {}
  parts[951] = {name = "Glass_Wall", pos = vec(700, 0, 700)}
  sg.CalculateBuildingGroupAABB = function(_, g) if g == 702 then return vec(699, 0, 699), vec(701, 2, 701) end error("not a group") end
  sg.GetGroupMembers = function(_, g) return g == 702 and {951} or nil end
  sg.TryGetBuildingGroupForPart = function(_, p) return p == 951 and 702 or nil end
  sc.CreateBuildingPartSet = function()
    local ids = {}
    return {Add = function(_, id) table.insert(ids, id) end, Count = function() return #ids end, _ids = ids}
  end
  SEH.NonYielding_AddSelectionToDestroyIntoCompositeObject = function(h, _, ps) table.insert(tGoneIDs, ps._ids[1]); tHier.gone = h end
  local fnBp = hierarchyMT.AddBlueprintToCompositeObject
  hierarchyMT.AddBlueprintToCompositeObject = function(h) tHier.new = h end
  local tDel = {h = 702, x = 70000, y = 100, z = 70000, r = 250, mv = 9, ex = 200, ey = 200, ez = 200, m = 1}
  BuildSync.OnPacket({nType = 0x21, nSender = 1, tData = tDel})
  for _ = 1, 10 do BuildSync.Update(0.1, true) end
  assert(#tGoneIDs == 0, "BLD-24: the old building was removed before the new one came")
  BuildSync.OnPacket({nType = 0x20, nSender = 1, sFile = "/run/PZ2Coop/rx_3.bin", tData = {x = 70100, y = 100, z = 70000, ex = 400, ez = 200, mv = 9}})
  for _ = 1, 10 do BuildSync.Update(0.1, true) end
  assert(#tGoneIDs == 1 and tGoneIDs[1] == 702 and tHier.gone ~= nil and tHier.gone == tHier.new,
    "BLD-24: old building not replaced in the same change, removed " .. #tGoneIDs)
  -- The new version never comes: the old one still goes.
  BuildSync.OnPacket({nType = 0x21, nSender = 1, tData = {h = 702, x = 70000, y = 100, z = 70000, r = 250, mv = 10, ex = 200, ey = 200, ez = 200, m = 1}})
  for _ = 1, 120 do BuildSync.Update(0.1, true) end
  assert(#tGoneIDs == 2, "BLD-24: a delete whose place never came was lost")
  sg.CalculateBuildingGroupAABB, sg.GetGroupMembers, sg.TryGetBuildingGroupForPart, sc.CreateBuildingPartSet = fnBox, fnMembers, fnTry, fnSet
  SEH.NonYielding_AddSelectionToDestroyIntoCompositeObject, hierarchyMT.AddBlueprintToCompositeObject = fnAdd, fnBp
  parts[951] = nil
end
-- BLD-09b: Existing group scaled in place (even with small AABB delta <= 15 cm) must NOT be misclassified as pure gmove!
local origCalcAABB = tWorldAPIs.scenery_group.CalculateBuildingGroupAABB
local origTryGroup = tWorldAPIs.scenery_group.TryGetBuildingGroupForPart
local origGetMembers = tWorldAPIs.scenery_group.GetGroupMembers
local origGetScale = tWorldAPIs.scenery.GetPartScaleData
local grpScale = 1.0
local grpHalf = 0.5
tWorldAPIs.scenery_group.TryGetBuildingGroupForPart = function(_, pid) return pid == 940 and 700 or origTryGroup(_, pid) end
tWorldAPIs.scenery_group.GetGroupMembers = function(_, gid) return gid == 700 and {940} or nil end
tWorldAPIs.scenery_group.CalculateBuildingGroupAABB = function(_, gid)
  if gid == 700 then return vec(100 - grpHalf, 0, 100 - grpHalf), vec(100 + grpHalf, 2 * grpHalf, 100 + grpHalf) end
  return origCalcAABB(_, gid)
end
tWorldAPIs.scenery.GetPartScaleData = function(_, pid)
  if pid == 940 then return {nScale = grpScale} end
  return origGetScale(_, pid)
end
parts[940] = {name = "Wall_GroupScale", pos = vec(100, 0, 100)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 940}})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
local hScGrp = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
hScGrp:EditExistingPart(940)
grpScale = 1.1 -- small 10% scale: AABB delta is only 10 cm (<= 15 cm drift tol!), Y centre shifts 5 cm
grpHalf = 0.55
local nPktBeforeGrpScale = #packets
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 940}})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
tWorldAPIs.scenery_group.CalculateBuildingGroupAABB = origCalcAABB
tWorldAPIs.scenery_group.TryGetBuildingGroupForPart = origTryGroup
tWorldAPIs.scenery_group.GetGroupMembers = origGetMembers
tWorldAPIs.scenery.GetPartScaleData = origGetScale
local bSentGmove, bSentBpResave = false, false
for i = nPktBeforeGrpScale + 1, #packets do
  local pkt = packets[i]
  if pkt.n == 0x20 and pkt.d.k == "gmove" then bSentGmove = true end
  if pkt.n == 0x20 and pkt.f ~= nil then bSentBpResave = true end
end
assert(not bSentGmove and bSentBpResave,
  "BLD-09: scaled building group was sent as translation-only gmove instead of re-saving scaled blueprint!")
-- PERF-02: 200 rapid loose parts across a 60 m nature stamp coalesce into compact wire pb batches AND 1 receiver editor op
for _ = 1, 20 do BuildSync.Update(0.1, true) end
local nPerf0 = #packets
local tStampMsgs = {}
for i = 1, 200 do
  local pid = 2000 + i
  parts[pid] = {name = "Tree_NatureStamp", pos = vec(500 + (i % 60), 2, 500 + math.floor(i / 60))}
  table.insert(tStampMsgs, {nPlacementPartID = pid})
end
receivers.MsgType_PlacementPartCommittedMessage(tStampMsgs)
for _ = 1, 10 do BuildSync.Update(0.1, true) end
local tStampPkts = {}
local nTotalStampParts = 0
for i = nPerf0 + 1, #packets do
  local pkt = packets[i]
  if pkt.n == 0x20 and pkt.d.k == "pb" then
    table.insert(tStampPkts, pkt.d)
    nTotalStampParts = nTotalStampParts + #pkt.d.parts
  end
end
assert(nTotalStampParts == 200 and #tStampPkts <= 5,
  "PERF-02: 200-part stamp emitted " .. #tStampPkts .. " pb packets (want <= 5) covering " .. nTotalStampParts .. " parts")
local nRunsStamp0 = editorRuns
for _, d in ipairs(tStampPkts) do
  BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = d})
end
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(editorRuns == nRunsStamp0 + 1,
  "PERF-02: 200 incoming stamp parts across " .. #tStampPkts .. " pb packets ran " .. (editorRuns - nRunsStamp0) .. " editor ops (want 1)")
-- PERF-02b: Brush tool rapid drag debounce (10 commits x 10 parts, 0.05s apart -> coalesced into <= 2 wire pb packets)
local BaseEditMode = require("Editors.Shared.BaseEditMode")
BaseEditMode.SetNewMode("BrushPlacement")
local nBrushPkt0 = #packets
for c = 1, 10 do
  local tBurst = {}
  for j = 1, 10 do
    local pid = 3000 + c * 20 + j
    parts[pid] = {name = "Fern_Brush", pos = vec(600 + c * 2, 2, 600 + j)}
    table.insert(tBurst, {nPlacementPartID = pid})
  end
  receivers.MsgType_PlacementPartCommittedMessage(tBurst)
  BuildSync.Update(0.05, true)
end
assert(not BuildSync.IsIdle(), "PERF-02: BuildSync reported idle while debounced brush parts were buffered")
for _ = 1, 10 do BuildSync.Update(0.1, true) end
BaseEditMode.SetNewMode("Select")
local nBrushPkts, nBrushParts = 0, 0
for i = nBrushPkt0 + 1, #packets do
  local pkt = packets[i]
  if pkt.n == 0x20 and pkt.d.k == "pb" then
    nBrushPkts = nBrushPkts + 1
    nBrushParts = nBrushParts + #pkt.d.parts
  end
end
assert(nBrushParts == 100 and nBrushPkts <= 2,
  "PERF-02: 10 brush drag commits emitted " .. nBrushPkts .. " pb pkts (want <= 2) for " .. nBrushParts .. " parts")
-- PERF-02c: Chunked fallback when editor refuses >16-part batch (splits into 16-part chunks before 1-by-1)
for _ = 1, 10 do BuildSync.Update(0.1, true) end
local tBigParts = {}
for i = 1, 40 do
  table.insert(tBigParts, {k = "p", n = "Rock_Fallback", x = 80000 + i * 100, y = 200, z = 80000, yaw = 0, pitch = 0, roll = 0})
end
local origReqOp = editMode.RequestUndoOperation
local SEH = require("Editors.Scenery.SceneryEditHelper")
editMode.RequestUndoOperation = function(self, fnChange, bCheckpoint, fnPostWait)
  local nCreated = 0
  local savedCreate = SEH.Yielding_CreateNewPart_Scenery
  SEH.Yielding_CreateNewPart_Scenery = function(clh, name)
    nCreated = nCreated + 1
    return savedCreate(clh, name)
  end
  fnChange(setmetatable({}, hierarchyMT))
  SEH.Yielding_CreateNewPart_Scenery = savedCreate
  if nCreated > 16 then
    return true -- simulate editor refusing >16-part commit (postWait not called)
  end
  editorRuns = editorRuns + 1
  if fnPostWait then fnPostWait() end
  return true
end
local nRunsFallback0 = editorRuns
BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {k = "pb", x = 82000, y = 200, z = 80000, ex = 4000, ez = 500, parts = tBigParts}})
for _ = 1, 30 do BuildSync.Update(0.1, true) end
editMode.RequestUndoOperation = origReqOp
assert(editorRuns - nRunsFallback0 == 3,
  "PERF-02: 40-part refused batch should split into 3 chunks (16+16+8), committed " .. (editorRuns - nRunsFallback0))
-- BLD-12: JournalFollowUp attaches path undo/redo to a scenery ops entry (and pins files)
for _ = 1, 10 do BuildSync.Update(0.1, true) end
parts[2501] = {name = "ScenerySet_Decor", pos = vec(700, 2, 700)}
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 2501}})
BuildSync.Update(0.1, true)
local tFollowLog = {}
local bAttached = BuildSync.JournalFollowUp(nil, {x0 = 69900, x1 = 70100, z0 = 69900, z1 = 70100},
  function(_bUndo) table.insert(tFollowLog, _bUndo and "undo" or "redo") end, {"path_set_1.bin"})
assert(bAttached == true, "BLD-12: JournalFollowUp did not attach to overlapping scenery ops entry")
assert(BuildSync.IsFilePinned("path_set_1.bin") == true, "BLD-12: JournalFollowUp did not pin path blueprint file")
BuildSync.HandleUndoRedo(true)
BuildSync.HandleUndoRedo(false)
assert(#tFollowLog == 2 and tFollowLog[1] == "undo" and tFollowLog[2] == "redo",
  "BLD-12: scenery ops entry follow-up did not fire undo then redo")

-- BLD-13: Unowned DLC premade, group, and part/batch are skipped cleanly without crashing or wedging.
for _ = 1, 15 do BuildSync.Update(0.1, true) end
local nUnownedMask = 8
api.content = {
  GetUnownedMask = function(mask) return (mask == nUnownedMask) and nUnownedMask or 0 end,
  IsDLCOwned = function(mask) return mask ~= nUnownedMask end,
}
local dbRows = {
  GetBlueprintContentPack = {[42] = 8},
  GetPartDataPrefab = {DLC_Part_A = true, DLC_Part_DB = true, Rock_Owned = true},
  GetSceneryPartDataForTestWithContentPack = {{"DLC_Part_DB", "DLC_Part_DB", 8}, {"Rock_Owned", "Rock_Owned", 0}},
}
api.database = {
  GetPreparedStatementInstance = function(dbName, stmt) return {db = dbName, stmt = stmt} end,
  BindParameter = function(ps, idx, val) ps.arg = val end,
  BindComplete = function() end,
  Step = function(ps)
    if ps.stmt == "GetBlueprintContentPack" then ps.res = dbRows.GetBlueprintContentPack[ps.arg]
    elseif ps.stmt == "GetPartDataPrefab" then ps.res = dbRows.GetPartDataPrefab[ps.arg]
    elseif ps.stmt == "GetSceneryPartDataForTestWithContentPack" then ps.all = dbRows.GetSceneryPartDataForTestWithContentPack
    end
  end,
  IsReadyForResult = function(ps) return ps.res ~= nil and ps.res ~= false end,
  GetResultColumn = function(ps) return ps.res end,
  GetAllResults = function(ps) return ps.all or {} end,
}
-- BLD-13a: unowned DLC premade skipped BEFORE LoadBlueprintFromFile (one-shot warning, zero repairs)
loaded = nil
local nLog0 = #log
BuildSync.OnPacket({nType = 0x20, tData = {k = "bp", id = 42, x = 0, y = 0, z = 0, yaw = 0, pitch = 0, roll = 0}})
BuildSync.OnPacket({nType = 0x20, tData = {k = "bp", id = 42, x = 0, y = 0, z = 0, yaw = 0, pitch = 0, roll = 0}})
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(loaded == nil, "BLD-13a: unowned DLC premade called LoadBlueprintFromFile")
local nDlcLogs = 0
for i = nLog0 + 1, #log do
  if string.find(log[i], "[BuildSync] skipped unowned/missing DLC asset premade:42", 1, true) then nDlcLogs = nDlcLogs + 1 end
end
assert(nDlcLogs == 1, "BLD-13a: expected one-shot DLC skip log for premade:42, got " .. nDlcLogs)
-- BLD-13b: unowned DLC group skipped BEFORE LoadBlueprintFromFile (packet dlc) AND AFTER load (moveObject:GetRequiredDLC)
loaded = nil
BuildSync.OnPacket({nType = 0x20, sFile = "/run/PZ2Coop/rx_dlc_pkt.bin", tData = {x = 1000, y = 200, z = 1000, dlc = 8}})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
assert(loaded == nil and has("[BuildSync] skipped unowned/missing DLC asset group:dlc:8"),
  "BLD-13b: unowned DLC group (packet tag) loaded blueprint instead of skipping")
local nPreviews0 = 0
local origPreview = api.undo.PreviewChangeList
local rawUndoPreview = tWorldAPIs.editors.CreateUndoOperationsHierarchy
local origCreateComp = hierarchyMT.CreateCompositeObject
hierarchyMT.CreateCompositeObject = function(self)
  local mo = origCreateComp(self)
  mo.GetRequiredDLC = function() return 8 end
  return mo
end
local bGroupCommitted = false
local origCommit = api.undo.CommitPreview
BuildSync.OnPacket({nType = 0x20, sFile = "/run/PZ2Coop/rx_dlc_blob.bin", tData = {x = 2000, y = 200, z = 2000}})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
hierarchyMT.CreateCompositeObject = origCreateComp
assert(has("[BuildSync] skipped unowned/missing DLC asset group:/run/PZ2Coop/rx_dlc_blob.bin"),
  "BLD-13b: unowned DLC group (moveObject:GetRequiredDLC) was not skipped")
-- BLD-13c: unowned DLC parts (packet dlc + DB content pack) skipped; owned part in mixed batch still placed
created = nil
BuildSync.OnPacket({nType = 0x20, tData = {k = "p", n = "DLC_Part_A", dlc = 8, x = 500, y = 200, z = 500}})
BuildSync.OnPacket({nType = 0x20, tData = {k = "p", n = "DLC_Part_DB", x = 600, y = 200, z = 500}})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
assert(created == nil and has("[BuildSync] skipped unowned/missing DLC asset part:DLC_Part_A") and
  has("[BuildSync] skipped unowned/missing DLC asset part:DLC_Part_DB"),
  "BLD-13c: unowned DLC single parts were not skipped")
BuildSync.OnPacket({nType = 0x20, tData = {k = "pb", x = 700, y = 200, z = 500, ex = 500, ez = 500, parts = {
  {k = "p", n = "DLC_Part_DB", x = 700, y = 200, z = 500},
  {k = "p", n = "Rock_Owned", x = 800, y = 200, z = 500},
}}})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
assert(created ~= nil and created.name == "Rock_Owned", "BLD-13c: owned part in mixed DLC batch was not placed")
api.content, api.database = nil, nil

-- BLD-14a: stale part removed between FindNear and editor RequestUndoOperation callback is skipped cleanly (no crash)
parts[5555] = {name = "BrokenTree_Moss_HollowLog_04", pos = vec(90, 2, 90)}
tWorldAPIs.placement.PlacementPartExists = function(_, id) return parts[id] ~= nil end
local nDestBefore = #destroyed
local origReq = editMode.RequestUndoOperation
editMode.RequestUndoOperation = function(self, fn, bCp, post)
  -- Simulate local player deleting part 5555 before editor executes queued remote delete callback
  parts[5555] = nil
  return origReq(self, fn, bCp, post)
end
BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = "BrokenTree_Moss_HollowLog_04", h = 5555, x = 9000, y = 200, z = 9000, r = 250}})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
editMode.RequestUndoOperation = origReq
tWorldAPIs.placement.PlacementPartExists = nil
assert(#destroyed == nDestBefore, "BLD-14a: remote delete destroyed an already-deleted part ID")

-- BLD-14b: active local BrushPlacement preview defers remote decoration until local brush finishes
local BaseEditMode = require("Editors.Shared.BaseEditMode")
BaseEditMode.SetNewMode("BrushPlacement")
previewing = true
created = nil
local nEdBefore = editorRuns
BuildSync.OnPacket({nType = 0x20, tData = {k = "p", n = "Fern_Concurrent", x = 9500, y = 200, z = 9500}})
for _ = 1, 15 do BuildSync.Update(0.1, true) end
assert(editorRuns == nEdBefore and created == nil, "BLD-14b: remote decoration interrupted active local BrushPlacement preview")
previewing = false
BaseEditMode.SetNewMode("Select")
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(created ~= nil and created.name == "Fern_Concurrent", "BLD-14b: deferred remote decoration did not apply after local brush ended")

-- P0 crash 1 (Host AV +0x7042DFE): MultiFeatureMove drops its preview between frames; the wait flags cleared and a
-- remote delete ran at once while the move tool still held the group. It must wait out a post-preview cooldown.
for _ = 1, 20 do BuildSync.Update(0.1, true) end
parts[6101] = {name = "pl_crate_mfm", pos = vec(120, 0, 120)}
BaseEditMode.SetNewMode("MultiFeatureMove")
previewing = true
BuildSync.Update(0.1, true)
local nDesMfm = #destroyed
BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = "pl_crate_mfm", h = 0, x = 12000, y = 0, z = 12000, r = 250}})
BuildSync.Update(0.1, true)
assert(#destroyed == nDesMfm, "P0-1: remote delete ran during the MultiFeatureMove preview")
previewing = false -- "player is moving objects" / "previewing a change" drop while the tool is still open
for _ = 1, 3 do BuildSync.Update(0.1, true) end
assert(#destroyed == nDesMfm, "P0-1: remote delete ran right after the MultiFeatureMove preview dropped")
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(#destroyed == nDesMfm + 1 and destroyed[#destroyed] == 6101,
  "P0-1: remote delete never ran after the move cooldown:\n" .. table.concat(log, "\n"))
BaseEditMode.SetNewMode("Select")
for _ = 1, 20 do BuildSync.Update(0.1, true) end

-- P0 crash 2 (Client AV +0x1B1A5C3): a local commit message (part 2537) cleared the wait flags before its settle; a
-- remote path region apply started, and the local settle fired mid-apply. Remote jobs wait for the settle, and no
-- settle runs while a remote job is in flight.
local nSettles = 0
BuildSync.SetSettleListener(function() nSettles = nSettles + 1 end)
parts[2537] = {name = "pl_path_post", pos = vec(130, 0, 130)}
BuildSync.HoldSettle(0.35)
receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 2537}})
local tRun = {}
BuildSync.QueueRemote(function()
  tRun.nStartSettles = nSettles
  Bridge.EndApply() -- the editor route drops the guard mid-job (Yielding_ModeOperation)
  receivers.MsgType_PlacementPartCommittedMessage({{nPlacementPartID = 2537}})
  for _ = 1, 3 do coroutine.yield() end
  tRun.nEndSettles = nSettles
  Bridge.BeginApply()
end, false, true, nil)
for _ = 1, 3 do BuildSync.Update(0.1, true) end
assert(tRun.nStartSettles == nil, "P0-2: remote job started while the local commit settle was pending")
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(tRun.nStartSettles ~= nil and tRun.nStartSettles >= 1, "P0-2: remote job ran before the local settle")
assert(tRun.nEndSettles == tRun.nStartSettles, "P0-2: a local settle fired mid remote apply")
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(nSettles > tRun.nEndSettles, "P0-2: the deferred local settle never ran after the remote job")
-- a local blueprint save queued behind a remote job runs first; a pending RegionSync capture holds remote jobs
local tOrder = {}
BuildSync.QueueRemote(function() table.insert(tOrder, "remote") end, false, true, nil)
BuildSync.QueueJob(function() table.insert(tOrder, "save") end, true)
for _ = 1, 5 do BuildSync.Update(0.1, true) end
assert(tOrder[1] == "save" and tOrder[2] == "remote", "P0-2: remote job overtook a pending blueprint save: " ..
  table.concat(tOrder, ","))
local bCapture = true
BuildSync.SetLocalPendingCheck(function() return bCapture end)
local bRan = false
BuildSync.QueueRemote(function() bRan = true end, false, true, nil)
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(not bRan and has("remote action waits: local commit settle or blueprint save"),
  "P0-2: remote job ran while a path/fence capture was pending")
bCapture = false
for _ = 1, 3 do BuildSync.Update(0.1, true) end
assert(bRan, "P0-2: remote job never ran after the capture finished")
-- deadlock fallback: a capture that never finishes holds a remote job only for a bounded time
bCapture, bRan = true, false
BuildSync.QueueRemote(function() bRan = true end, false, true, nil)
for _ = 1, 100 do BuildSync.Update(0.1, true) end
assert(not bRan, "P0-2: settle gate timed out too early")
for _ = 1, 150 do BuildSync.Update(0.1, true) end
assert(bRan and has("wait timed out"), "P0-2: settle gate has no deadlock fallback")
BuildSync.SetLocalPendingCheck(nil)
BuildSync.SetSettleListener(nil)

-- P0 crash 3 (Host, no log): a remote delete/place and its undo ClearHistory ran during the Host's Terrain paint stroke.
local bStroke = false
local nClears = 0
getmetatable(api.undo).__index.ClearHistory = function() nClears = nClears + 1 end
BuildSync.SetExternalBusyCheck(function() return bStroke end)
BaseEditMode.SetNewMode("Terrain")
parts[6202] = {name = "pl_crate_terrain", pos = vec(140, 0, 140)}
bStroke = true
local nDesT = #destroyed
BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = "pl_crate_terrain", h = 0, x = 14000, y = 0, z = 14000, r = 250}})
for _ = 1, 10 do BuildSync.Update(0.1, true) end
assert(#destroyed == nDesT, "P0-3: remote delete ran during the local terrain stroke")
BuildSync.ClearUndoHistory()
assert(nClears == 0, "P0-3: undo history cleared during the local terrain stroke")
bStroke = false
for _ = 1, 20 do BuildSync.Update(0.1, true) end
assert(#destroyed == nDesT + 1 and destroyed[#destroyed] == 6202, "P0-3: remote delete never ran after the stroke")
assert(nClears >= 2, "P0-3: deferred undo history clear never ran (" .. nClears .. ")")
BuildSync.SetExternalBusyCheck(nil)
BaseEditMode.SetNewMode("Select")

assert(not has("job failed"), "a job failed:\n" .. table.concat(log, "\n"))
-- Placing many parts: the editor takes a frame per new part, so they are made side by side, not one after the other
do
  for _ = 1, 20 do BuildSync.Update(0.1, true) end
  local SEH, tMany, nMade = require("Editors.Scenery.SceneryEditHelper"), {}, 0
  local fnCreate = SEH.Yielding_CreateNewPart_Scenery
  SEH.Yielding_CreateNewPart_Scenery = function(clh, name)
    coroutine.yield()
    nMade = nMade + 1
    return fnCreate(clh, name)
  end
  for i = 1, 64 do
    tMany[i] = {k = "p", n = "Bush_Side", x = 170000 + i * 20, y = 200, z = 170000, yaw = 0, pitch = 0, roll = 0}
  end
  BuildSync.OnPacket({nType = 0x20, nSender = 1, tData = {k = "pb", x = 170600, y = 200, z = 170000, ex = 1300, ez = 100, parts = tMany}})
  for _ = 1, 12 do BuildSync.Update(0.1, true) end
  assert(nMade == 64, "only " .. nMade .. " of 64 parts made after 12 frames")
  SEH.Yielding_CreateNewPart_Scenery = fnCreate
end
-- Deleting many of many known parts: each part is looked at a few times, not once per deleted part (live 2026-12-27:
-- undo of 500 parts froze the friend's game for 7 s and the own one for 3 s)
do
  local tMsgs, tDel = {}, {}
  for i = 1, 400 do
    parts[20000 + i] = {name = "Bush_Many", pos = vec(1500 + (i % 20), 2, 1500 + math.floor(i / 20))}
    table.insert(tMsgs, {nPlacementPartID = 20000 + i})
    if i % 2 == 0 then
      table.insert(tDel, {k = "p", n = "Bush_Many", x = 150000 + (i % 20) * 100, y = 200, z = 150000 + math.floor(i / 20) * 100, r = 250})
    end
  end
  receivers.MsgType_PlacementPartCommittedMessage(tMsgs)
  for _ = 1, 30 do BuildSync.Update(0.1, true) end
  local nLooks, fnName = 0, tWorldAPIs.placement.GetPartResourceName
  tWorldAPIs.placement.GetPartResourceName = function(...) nLooks = nLooks + 1 return fnName(...) end
  destroyed = {}
  BuildSync.OnPacket({nType = 0x21, nSender = 1, tData = {k = "pb", x = 151000, y = 200, z = 151000, ex = 2000, ez = 2000, parts = tDel}})
  for _ = 1, 3 do BuildSync.Update(0.1, true) end
  tWorldAPIs.placement.GetPartResourceName = fnName
  assert(#destroyed == 200, "deleted " .. #destroyed .. " of 200")
  for _, id in ipairs(destroyed) do assert(id % 2 == 0, "wrong part deleted: " .. id) end
  assert(nLooks < 8000, "200 deletes among 400 parts looked " .. nLooks .. " times")
  for i = 1, 400 do parts[20000 + i] = nil end
  receivers.MsgType_PlacementPartCommittedMessage(tMsgs)
  for _ = 1, 30 do BuildSync.Update(0.1, true) end
  destroyed = {}
end
return "ok: " .. BuildSync.Summary()
"""


def main() -> int:
    lua = lupa.LuaRuntime()
    lua.globals().SOURCE = SOURCE
    try:
        result = lua.execute(HARNESS + CHECKS)
    except lupa.LuaError as error:
        print("FAIL:", error)
        return 1
    print(result)
    return 0


if __name__ == "__main__":
    sys.exit(main())
