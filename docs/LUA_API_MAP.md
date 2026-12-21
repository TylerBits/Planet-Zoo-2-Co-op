# Planet Zoo 2 Lua API Map (`docs/LUA_API_MAP.md`)

Every name below was harvested from the decompiled game scripts, not guessed. Paths are relative to
`decompiled_lua/vanilla/`. Module `Foo.BarBaz` lives in file `<archive>/Main/foo.barbaz.lua` (luadec lowercases names).

**TOC (read lines 1–25 first):**
- §0 Provenance (`L13–27`) | §1 Lua injection (`L28–91`) | §2 Game systems (`L92–109`) | §3 Mode gating (`L110–120`)
- §4 Undo / build pipeline (`L121–176`) | §5 Blueprints / clipboard (`L177–237`) | §6 Save handshake (`L238–248`)
- §7 Economy / money / time (`L249–287`) | §8 Animals / exhibits (`L288–306`) | §9 Events / messaging (`L307–315`)
- §10 Retail bridge / UI (`L316–334`) | §11 Other verified APIs (`L335–342`) | §12 Camera / walk / markers (`L343–409`)
- §13 Part customisation / plumbing (`L410–428`) | §14 Dynamic physics objects (`L429–446`)

## 0. Provenance & confidence

| Item | Value |
| :--- | :--- |
| Source archives | `Win64/ovldata/GameMain/Main.ovl` (245 Lua), `Win64/ovldata/Content0/Main.ovl` (871 Lua) |
| Bytecode | Frontier Lua 5.3 (`1B 4C 75 61 53 02`; format byte `02` is non-standard, plus `<x, y, z>` vec3 literals) |
| Decompiler | cobra-tools' bundled `luadec.exe -s` (stock unluac not tested; luadec without `-s` segfaults) |
| Coverage | 1091 / 1116 decompiled. 25 failures, all `peep*` guest-appearance modules (irrelevant to sync) |
| Quality | ~630 files contain partial `DECOMPILER ERROR` blocks. Names, strings, call sites are reliable; control flow is not |
| UI layer | `GameMain/Content/UserInterfaceEssentials.ovl` holds a single `.ppuipkg` (patched locally via `tools/ui_overlay.py` & `src/proxy_dll/ui_overlay.cpp`) |

**Extraction pipeline (`tools/extract_all_lua.py`):** auto-detects `<Steam>\steamapps\common\Planet Zoo 2\Win64\ovldata` (override with `--game-dir`), unpacks `.ovl` script archives via `cobra-tools` into `decompiled_lua/raw/`, and decompiles Frontier Lua 5.3 bytecode (`\x1bLua`) via `luadec.exe -s` into `decompiled_lua/vanilla/` (gitignored; never commit extracted files). Run `python tools/extract_all_lua.py` (or `--skip-extract` to re-decompile only).

"Verified" = seen at a real call site. "Unverified" = name/shape known, runtime behaviour not yet observed in-game.

## 1. How a mod gets its Lua loaded (injection points)

### 1.1 Content-pack database discovery — `GameMain/Main/database.main.lua`
```lua
-- Main.InitContentToCall (line ~54)
local tLoadedPackNames = api.content.GetLoadedContentPackDebugNames()
for each sPackName:
    local database = tryrequire("Database." .. sPackName .. "LuaDatabase")
    if database ~= nil and database.AddContentToCall ~= nil then
        database.AddContentToCall(tContentToCall)
```
A mod ships a content pack whose Lua contains `Database.<PackName>LuaDatabase` with `AddContentToCall(t)`.
Vanilla example: `Content0/Main/database.content0luadatabase.lua` inserts `require("Database.C0ParkData")` etc.

Each inserted module may implement any of these hooks, dispatched via `Main.CallOnContent(sMethod, ...)`:
`Init`, `Setup`, `Shutdown`, `ShutdownForReInit`, `AddDatabaseFunctions`, `AddPlayer`, `AddPlayerMethods`,
`LoadPlayer`, `SavePlayer`, `RemovePlayer`, `AddGameModeData`, `AddGameDifficultyData`, `AddParkSettingData`,
`AddLevelTransitions`, `AddHeadlessLevelTransitions`, `AddCareerData`, `AddClimateData`, `AddBiomeData`,
`AddCommsData`, `AddMarketingData`, `AddButtonPromptData`, `AddEntitlementUnlockData`, `AddEntitlementRewardItems`,
`AddGlobeAreaPinData`, `AddWeatherLookData`, `AddUpdateFanfareData`, `AddTutorialHelpComms`,
`AddTerrainMaterialToIconData`, `AddStaffSettingNames`.

There is **no** manager-registration hook; use 1.2.

### 1.2 Adding a world manager — `Content0/Main/environments.darwinenvironment.lua`
The park world's environment is a prototype table:
```lua
local Module = module(..., Mutators.EnvironmentPrototype)
Module.EnvironmentPrototype = { SearchPaths = {"Managers"}, Managers = {
    ["Managers.CashSpentPopupManager"] = {}, ["Managers.ScenarioManager"] = {}, ... } }
```
Vanilla precedent for mutating it at runtime (`environments.startscreenenvironment.lua:32`):
```lua
Module.EnvironmentPrototype.Managers["Managers.AssetsShowroomDebugManager"] = {}
```
→ Mod plan: from the LuaDatabase `Init`/`Setup`, do
`require("Environments.DarwinEnvironment").EnvironmentPrototype.Managers["Managers.PZ2CoopManager"] = {}`
(unverified that this runs before the park environment instantiates its managers; check in-game).

Environment API (`GameMain/Main/environment.environment.lua`): `RequireManager(name)`, `RequestManager(name)`,
`RequireInterface("Interfaces.IX")`, `RequestInterface(...)`.

### 1.3 Manager lifecycle (verified on `managers.cashspentpopupmanager.lua`, `managers.guestcounthistorymanager.lua`)
| Method | Signature |
| :--- | :--- |
| `Init` | `(self, _tProperties, _tEnvironment)` |
| `Advance` | `(self, _nDeltaTime)` — per-frame, main thread |
| `Shutdown` | `(self)` |
| `Activate` / `Deactivate` | `(self)` |
| `WorldSave` / `WorldLoad` | `(self, _tSave)` / `(self, _tLoad, _nLoadedVersion)` |
| `ParkReset` | `(self)` |
| `OnHUDUIReady` | `(self, _uiHUD)` |

### 1.4 Native API wrapping (ACSE pattern) — `GameMain/Main/api.game.lua`
The game itself replaces native tables with metatable proxies, falling back to the raw table:
```lua
local raw = api.game
api.game = setmetatable({ GetEnvironment = function(...) return self:Api_GetEnvironment(raw, ...) end, ... },
                        {__index = raw})
-- Shutdown restores: api.game = getmetatable(api.game).__index
```
Same mechanism is used for `api.gamesave`, `api.gamedatastore`, `api.debug`, `api.gametelemetry` (`GameMain/Main/api.*.lua`).
→ This is how the mod should hook `api.undo` (section 4) without touching vanilla files.

## 2. Reaching game systems

| Accessor | Returns | Uses |
| :--- | :--- | :--- |
| `api.world.GetWorldAPIs()` | table of per-world native APIs (`tWorldAPIs.money`, `.park`, `.animals`, …) | 274 files |
| `api.game.GetEnvironment()` | current environment (see 1.2) | 81 files |
| `api.world.GetActive()` / `api.world.GetScript(world)` | active world + its script | 156 / 163 files |

World APIs by frequency of use: `animals, staff, park, exhibits, habitat, scenery, transform, animalsDataHelpers,
guests, facilities, scenery_puppets, gameaudio, editors, rides, education, tours, model, money, habitatboundary,
gameterrain, placement, franchise, voxelterrain, worldserialisation, billboardwidgets, camera, wildterritory,
scenery_group, complex, research, …`

Global `api.*` namespaces: `debug, world, ui2, database, messaging, entity, undo, track, planetHub, usercontent, game,
save, player, uioptions, time, render, input, debugui, content, task, online, localisation, audio, telemetry,
gamedatastore, physics, gamevolatileconfig, cursor, json, componentmanager, movie, crowdsimulation, random,
xmlconfig, globe, steam, presence, gamenet, multipart2, lighting, math, playeravatar, vipguests`.

## 3. Game-mode gating (`docs/ARCHITECTURE.md` §4) — `Content0/Main/managers.scenariomanager.lua`
```lua
local scenarioManager = api.game.GetEnvironment():RequireInterface("Interfaces.IScenarioManager")
scenarioManager:GetGameMode()      -- "Sandbox" | "Challenge" | "Franchise" (field self.sGameMode, line 310)
scenarioManager:IsSandboxMode()    -- sGameMode == "Sandbox"
scenarioManager:IsChallengeMode()  -- sGameMode == "Challenge"
scenarioManager:IsFranchiseMode()  -- sGameMode == "Franchise"   ← disable all sync when true
```
Secondary signal: `tWorldAPIs.franchise:GetPlanetHubType()` vs `franchise.PlanetHubType_None` /
`franchise.PlanetHubType_FranchiseOnline`.

## 4. Build actions — the undo pipeline (`api.undo`)

Every Lua-driven editor commits through the same sequence
(`Content0/Main/editors.shared.singlefeatureundoableplacementmodebase.lua:60-85, 1125-1200, 1650-1671`):
```lua
local hierarchy = tWorldAPIs.editors:CreateUndoOperationsHierarchy()
-- ... fill: hierarchy:CreateCompositeObject({}), :AddBlueprintToCompositeObject(obj),
--           :AddPartsToCompositeObject(...), :GetTerrainEditOperation(), :AddCashDelta(...), :SetCashPos(...)
local waitToken, previewToken = api.undo.PreviewChangeList(hierarchy:GetFullUndoChangeList())
-- poll api.undo.IsOperationComplete(waitToken)
if api.undo.CanCommitPreview(previewToken) then
    WaitFor(api.undo.CommitPreview(previewToken))
else
    WaitFor(api.undo.CancelPreview(previewToken))
end
api.undo.Checkpoint({sMode = self._NAME})
```
Full `api.undo` surface: `PreviewChangeList, IsPreviewingChangeList, CanCommitPreview, CanCommitPreviewApprox,
CommitPreview, CancelPreview, GetCommitFailReasons, IsOnlyTooExpensiveReason, IsOperationComplete, IsBusy,
Checkpoint, GetCheckpointData, GetUndoneCheckpointData, GetMostRecentOperation, Undo, Redo, CanUndo, CanRedo,
ClearHistory`.

Operation-hierarchy methods seen: `CreateCompositeObject, AddBlueprintToCompositeObject, AddPartsToCompositeObject,
AddVolumeChunkToCompositeObject, GetTerrainEditOperation, GetFullUndoChangeList, AddCashDelta, SetCashPos,
BeginVolumeModificationsBlock, EndVolumeModificationsBlock, SetPerformTerrainModificationsModifyVolumes,
SetCanCommitResultModifyVolumes, SetErrorOnPathMergeUnchangedModifyVolumes, SetMagicModeModifyVolumes,
CreateTerrainShapeStamp, ModifyParkZoneShape, DestroyParkZone, RemoveVolume, IsLoadedBlueprintReadyForEditing,
GetLoadedBlueprintLakeCount, CreateAdditionalPostOpChangelists, CreateDioramaTerrain`.

**Sync implication:** the changelist is opaque native userdata — it cannot be serialised. Hooking
`api.undo.CommitPreview` (via 1.4) gives a reliable *"something was committed, and by whom"* signal, but the payload
must be reconstructed per editor (blueprint file, spatial key, terrain parameters). Undo cost is paid via
`AddCashDelta`, so replayed builds will charge the client → host ledger overwrite (section 7) is required.

Editors that commit through `api.undo` (21 files): `components.ui.selectandeditcomponent`, `editors.diorama.dioramaeditmode`,
`editors.blueprint.blueprintplacementmode`, `editors.scenery.submodeplacement`, `editors.scenery.submodeonterrainplacement`,
`editors.scenery.brushplacement`, `editors.flatride.*`, `editors.track.trackeditselection`, `editors.volume.*`,
`editors.terrain.terraineditmode`, `editors.park.parkzone.parkzoneeditmode`, `editors.animal.releasetowilduimode`,
`components.ui.staffinfopopup`, …

### 4.1 Paths — mostly native ⚠
`Content0/Main/editors.path.pathedituimode.lua` (1663 lines) only drives UI data-store fields
(`api.ui2.SetDataStoreElement`, `volumesAPI:GetOutlineGroup`); **no `api.undo` commit happens in Lua**. Path tool
parameter replay (ARCHITECTURE.md §3.D) is therefore not possible from Lua as-is. Candidates: observe
`MsgType_UndoRedoCompletedMessage` + `api.undo.GetMostRecentOperation()` and diff, or sync paths via blueprint
selection. Needs in-game investigation.

### 4.2 Terrain — `editors.terrain.terraineditmode.lua` (3907 lines), `editors.terrain.terrainshapestampmode.lua`, `terrainheightstampmode.lua`
Uses `gameterrain:SetTerrainEditOpAssociatedLake`, `SetTerrainEditOpCollisionFlags`, `FindLakesWithSphereCheck`,
`sceneryTerrainAPI:SetTerrainStampShape`, and `api.undo.GetCheckpointData / GetUndoneCheckpointData /
GetMostRecentOperation`. Brush strokes run inside native terrain edit operations; capture point is the editor's
commit path (needs per-stroke parameter capture).

### 4.3 Demolish — `editors.demolish.demolisheditmode.lua`
Selection is UI/data-store driven (`api.ui2.*DataStoreElementByID`); deletion commit path to be traced in-game.

## 5. Blueprint / clipboard sync — verified viable

`GameMain/Main/managers.parkloadsavemanager.lua`:
| Method | Line | Notes |
| :--- | :--- | :--- |
| `SaveBlueprintToFile(self, _sFileName, _selection, _bCompressed)` | 468 | → `worldserialisation:RequestSaveBlueprintToFile`; yields until `HasSaveToFileCompleted()`; call from a coroutine |
| `LoadBlueprintFromFile(self, _sFileName, _fnOnCompletion)` | 605 | checks `worldserialisation:IsValidBlueprintFile` then `LoadBlueprintFromFile` |
| `SaveBlueprintToSaveToken(...)` / `LoadBlueprintFromSaveToken(cSaveToken)` | 532 / 646 | Steam-save-slot variants |

Reference implementation that saves a live selection to a file: `Content0/Main/managers.blueprintdebugsavemanager.lua:525-560`
(`parkLoadSaveManager:SaveBlueprintToFile(sFullPath, tBlueprintData.saveSelection, true)`).
Placement of a loaded blueprint: `editors.blueprint.blueprintplacementmode.lua:209`
(`hierarchy:CreateCompositeObject({})` + `hierarchy:AddBlueprintToCompositeObject(obj)`).
Group helpers: `tWorldAPIs.scenery_group:TryGetBuildingGroupForPart`, `GetGroupMembers`, `CalculateBuildingGroupAABB`;
`tWorldAPIs.scenery:GetSceneryGroupBlueprintData(nBuildingID)` → `(nBlueprintID, nVersion, loadedTransform)`.

→ Plan: on local commit, save the affected group to `PZ2Coop_clip_<seq>.bin`, stream it on Channel 0
(`ACTION_PLACE_OBJECT`, chunked), peer loads it and places it at the transmitted transform.

### 5.1 What a blueprint selection can hold — `Content0/Main/helpers.blueprintsavehelper.lua` (decompiled, 2026-11-12)
- Building groups: `sceneryAPI:AddGroupToBlueprintSelection(nGroupID, sel[, bHabitat])` (verified in retail)
- Standalone scenery: `sceneryAPI:AddSceneryToBlueprintSelection(nPartID, sel)`
- Rides / path volume chunks: `sel:AddEntityID(nEntityID)` (`tPathVolumeChunks`)
- Habitats incl. roof, barrier props and contents: `BlueprintSaveHelper.AddHabitatToSaveSelection(sel, nHabitatEntityID)`
  (`habitatboundary:GetRoof`, `GetBoundaryObjectsForHabitat(habitatID).tAttachableProps`,
  `habitat:GetHabitatContentsForBlueprint` -> scenery, groups, volume chunks)
- Habitat enumeration: `facilities:GetAllHabitatsEntityIDs()`. Habitat change message:
  `MsgType_HabitatBoundaryUpdatedMessage` -> `tMessage.nHabitatEntityID` (objectives.objectivehabitatcreation.lua:146).
- `MsgType_SpatialVolumeChangedMessage` carries `tMessage.sType` (e.g. `"VoxelTerrain"`, cameramodemanager.lua:851).
- Single-part delete: `NonYielding_AddPartToDestroyIntoCompositeObject(clh, composite, partID)` +
  `Yielding_DestroyCompositeContents(tWorldAPIs, clh, composite)` (components.ui.exhibitinfopopup.lua:1818).
- Tool changes: `BaseEditMode.SetNewMode` / `BaseUIMode.SetNewMode` (looked up on every call by vanilla).

### 5.2 Paths and fences in an area (decompiled 2026-11-12; used by pz2coop.regionsync.lua, retail unverified)
- World-space queries: `tWorldAPIs.spatial:CylinderQuery(vBottom, vTop, radius, flags, 0, maxCount)`,
  `:SphereQuery`, `:CapsuleQuery`, `:RayQuery(vStart, vDir, flags)` -> entity IDs; `:GetShapeAABB(e)` -> vMin, vMax;
  `:GetFlagsFromEntityID(e)`. Flags: `Flag_Path, Flag_HabitatBoundary, Flag_Habitat, Flag_Scenery, Flag_Exhibit, ...`.
  (The multi-select box/cylinder selections are screen-space, not usable for world areas.)
- Demolish brush filter (editors.demolish.demolisheditmode.lua:886-960): resolve parent
  (`PlayerInteractionHandler:HasParentEntityID/GetParentID`, `transform:GetParent`), path chunk =
  `volumes:GetVolumeIDFromEntityID(e,false,false)` and not `IsPool(id)` and `IsEditableChunk(e)`;
  fence piece = `habitatboundary:GetBoundaryObjectFromEntity(e)` -> bHit, oPanel, oPost, oProp, oPillar, nRoof.
- Path delete: multi-selection (`editors:CreateMultiSelection()`, `SetCanSelectPathVolumeChunks(true)`, `AddEntity`)
  -> `SceneryUtils.StartDeletePathVolumeChunks(clh, composite, ms, tWorldAPIs)` + `composite:Destroy()`.
  Path save: `saveSelection:AddEntityID(chunk)` (blueprint saver).
- Fence graph: `oPost/oPanel:GetAllData()` (posts: vPos, nWorldHeight, sBoundaryType, nEntityID...; panels:
  oStartControlPost, oEndControlPost, vBasePosStart/End, vDirStart/End, nWorldHeightStart/End, nPanelMode,
  tSegmentData...), `habitatboundary:GetPanelsConnectedToControlPost(oPost)`, `GetHabitatsFromBoundaryObject`.
  Build: `CreateNewControlPost()` / `CreateNewPanel()` + `:FillData(t)` + `cl:AddControlPost/AddPanel`
  (`cl = clh:GetHabitatBoundaryChangeList()`); remove: `habitatboundary:DeleteMultiSelection(sel, {oHabitatBoundaryChangeList, sBoundaryType})`.
  Change list: `SetBoundaryEditPreviewModeModifyVolumes(true)`, `SetPerformTerrainModificationsModifyVolumes(false)`,
  terrain-op collision flags, volume block, `RefreshAdjacentPosts()`; before commit `AddCashDeltaOperation(cl,false)`
  + `SetPerformTerrainModificationsModifyVolumes(true)` (HabitatBoundaryEditMode.TryCommit).
- Water: `gameterrain:FindLakesWithSphereCheck(pos, r)`, `CreateLakeRemoveOperation(lake)`.
- Placement change-list prep (SingleFeatureUndoablePlacementModeBase.PreviewAddNew): `SetPerformTerrainModificationsModifyVolumes`,
  `gameterrain:SetTerrainEditOpCollisionFlags(op, true,false,false,true,true, CheckLakesMode_WhenTerrainCollisionEnabled, false)`.
- `HabitatBoundaryEditMode` caches `UndoAPI` at load, so its commits bypass the `api.undo` proxy (no commit token).
- **Verified in retail (2026-11-12):** `SpatialVolumeChanged` "SpatialDatabase" messages carry `nFlags` using the
  same bits as `spatial.Flag_*` (Flag_Path = 1, Flag_HabitatBoundary = 524288); CylinderQuery returns hits for
  both. New fence pieces need `tFlexiColours` (GetAllData does not return it).

## 6. Save handshake (ARCHITECTURE.md §3.A) — verified viable

| Method (`ParkLoadSaveManager`) | Line | Notes |
| :--- | :--- | :--- |
| `SaveParkToFile(self, _sFileName, _bInitialState, _bCompressed)` | 416 | appends `.bin`; `worldserialisation:RequestSaveWorldToFile`; coroutine, yields until done |
| `RequestLoadParkFromFile(self, _sFileName, _bExportToSandbox, _sWorldName, _sCreatorName, _sParkName)` | 565 | validates via `worldserialisation:IsValidZooFile`, then `api.game.RequestTransition(world)` |

Manager access: `api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")` (23 call sites).
Neither method is gated on `api.debug.IsDebugAllowed()` in the decompiled source (still verify in retail).
Steam-slot API (`api.save.*`, 37 functions) incl. `RequestSave`, `RequestLoad`, `RequestAutosave`, `GetSaveMetadata`.

## 7. Economy (`docs/ARCHITECTURE.md` §3E) — `tWorldAPIs.money`

| Function | Verified signature / use |
| :--- | :--- |
| `money:GetCash()` | `worlds.darwinworld`, `components.objectivemanager` |
| `money:GetConservationCredits()` | `worlds.darwinworld` |
| `money:ModifyCash(nDelta, park.ExpenditureCategory_X, bOptional)` | `components.challengemanager`: `ModifyCash(reward, park.ExpenditureCategory_Rewards)` |
| `money:CanModifyCash(nDelta)` | staff rehire paths |
| `money:HasUnlimitedCash()` / `SetUnlimitedCash(...)` / `SetUnlimitedCCs(...)` | `helpers.parksettingsdata` |
| others | `GetHUDData, GetSummaryForPeriod, GetSummaryForLastNQuarters, GetLifetimeSummary, GetActiveLoansList, TakeLoanOffer, RepayLoan, …` |

**There is no `SetCash`.** The host-ledger overwrite must be applied as a delta on the client:
`money:ModifyCash(hostCash - money:GetCash(), <category>)`. No CC setter was found; CC drift handling is still open.
`LedgerSyncPayload.cash_cents` assumes cents; check whether `GetCash()` returns whole units.

### 7.1 Game speed, time of day, reputation (audited 2026-11-29, live `session_ledger` plan)
| API | Finding |
| :--- | :--- |
| `MainHUD:GetSimulationTimeSettings()` | `{bPaused, nTimeScaleIndex, bApparentEnabled, ...}` (`windows.mainhud.lua`) |
| `MainHUD:ChangeSimulationSpeedSettings(bPause or nil, nIndex or nil)` | the one path for pause button, speed hotkeys and vanilla mode changes (walk / drive force `(false, 1)`); ignores pause while `bPauseDisabled`. Wrapped on the `Windows.MainHUD` module table. Managers keep `Advance`-ing while paused (`sl_paused_ledger_runs`). |
| `park:GetTimeOfDay()` -> `nHour, nMinute, nDayProp, nDawnDuskProp` | the sim clock; the HUD clock shows this |
| `park:OverrideApparentTimeOfDay(true, nPropThroughDay)` / `(false)`, `IsApparentTimeOfDayOverridden()`, `GetApparentTimeOfDay()` | lighting only (the weather panel's time setting); verified live (`sl_tod_override`) |
| sim-clock setter | **none**: no vanilla Lua call, and the retail park API has no `SetTimeOfDay`, `SetParkTime`, `SetTimeOfMonth`, `SetHour`, `SetDayPropThrough` (runtime probe). A guest's HUD clock and sim schedule therefore stay its own; only its lighting follows the host. |
| `Interfaces.IParkRatingManager` (`managers.parkratingmanager.lua`, Lua) | `GetReputation()`, `GetReputationCategories()` (the live `tZooReputation` table). No setter; `_CalculateReputation` recomputes it from the local sim every 5 s. Wrapping `Managers.ParkRatingManager._CalculateReputation` and laying values over `self.tZooReputation` afterwards survives the recalculation (`sl_rep_overlay`). |
| UI overlays (`game.gamescript.lua`) | vanilla `GameScript.OnPrepareToShutdown` calls `api.ui2.UnmapResources` -> waits `AreResourcesUnmapped` -> `UnloadOverlay` for each overlay it loaded. An overlay still loaded at exit makes the game `abort()` in its CRT exit (SIGABRT handler raises `0xFDEAD` -> crash reporter). |

### 7.2 Seasons, weather, guest outfit (decompiled 2026-12-05 from build 27037565, retail unverified)
Re-extracted after the 2026-12-03 game update (`tools/extract_all_lua.py`; 161 changed, 6 new vanilla files).
| API | Finding |
| :--- | :--- |
| `park:GetTimeOfMonth()` -> `oTimeOfMonth` | sim calendar (29 callers). `oTimeOfMonth:Season()` 0..3, `:SeasonProp()` 0..1, `:SeasonDifferenceTo(o)`; `park:GetTimeOfMonthLocString(sKey, o)`, `park:CreateTimeOfMonth(...)`. `WeatherUtils.nTotalSeasons = 4`. |
| sim-season setter | **none** in vanilla Lua (same as the sim clock, §7.1). Start season only from park settings `nInitialSeason` / `nInitialSeasonProp`. |
| `park:GetApparentTimeOfMonth()`, `IsApparentTimeOfMonthOverridden()` | what the visuals use: `SeasonalDayNightController.Advance` (sun/moon, lighting), `WeatherVisualsController.Advance` (weather look per season) and `WeatherGameplayEffectsController` (`weather:SetWeatherData` per season, `park:SetPowerEffectiveness`, `park:SetTimePhases`) all read the apparent season. |
| `park:OverrideApparentTimeOfMonthFromYearProp(true, nPropThroughYear)` / `park:OverrideApparentTimeOfMonth(false)` | the weather panel's season slider (`MainHUD.OnWeatherControl_SeasonsSliderChange(nValue)` -> `_UpdateApparentSeasonOverride`): `nPropThroughYear = Clamp(nValue, 0, 3.999) / 4` where `nValue = Season() + SeasonProp()`. "Reset" (`OnWeatherControl_Select("resetWeather")`) clears both the season and the time-of-day override. |
| `tWorldAPIs.weather` reads | `HasActiveSimulation()`, `GetCurrentStateName()`, `GetTargetStateName()`, `GetCurrentStateWeight()` (state names from climate `render.weatherStates`, e.g. `clear`), `IsWeatherOverriden()` (sic), `GetCurrentWeatherTypeForUI()` (vanilla reads it only while overridden), `IsStormActive()`, `GetWaterAmbientTemperature()`. |
| `weather:SetWeatherOverride(nType)` / `weather:ClearWeatherOverride()` | the weather panel buttons (`MainHUD._SetWeatherOverride(sType, dayType, nightType)` picks day/night by `park:IsDay()`). Types: `weather.WeatherType_HotSun, _TemperateSun, _ClearNight, _Cloudy, _CloudyNight, _Rain, _RainNight, _Snow, _SnowNight`. `events.eventactionoverrideweather` uses the same pair. |
| natural weather | native simulation: Lua only feeds it (`SetWeatherData`, `SetWeatherDistributionData`, `SetWeatherTransitionParams`, `AddState`/`SetDefaultState`); the roll is not in Lua, so each peer picks its own weather unless overridden. |
| guest / staff outfit | `worlds.darwinworld` OnLoad, once: `guests:SetOutfit(tClimateData.outfit or "Mild")`, `staff:SetOutfit(...)`, `animals:SetRestrictWinterCoats(...)`. `outfit` is per **climate** in `database.c0climatedata` (`"Warm"`, `"Mild"`, `"Cold"`), not per season; no Lua re-calls it on season change and no `GetOutfit` exists. Any seasonal clothing switch is native and must be probed live. |

## 8. Animals — `tWorldAPIs.animals` / `tWorldAPIs.exhibits`
Actions seen: `animals:AttemptToSendToTradeCentre`, `animals:RemoveAnimal`, `animals:CanSellAnimal`,
`animals:SetUsingContraceptive`, `animals:GetAnimalsOfSpecies`, `animals:GetCurrentLocationEntity`,
`exhibits:AddAnimalToExhibit`, `exhibits:AddColonyAnimalToExhibit`, `exhibits:AttemptToSendToTradeCentre`,
`exhibits:SetExhibitAnimalUsingContraceptiveUsingUID`, `exhibits:RequestExhibitAnimalSpawnerPreviewSpawn`.
Market purchase is not called from Lua directly; it surfaces as `MsgType_AnimalPurchasedMessage`.
Visitors, retail-verified 2026-11-30 (`visitor_sync`): `guests:GetGuestVisualEntityID(guest)` (child named `Visuals`, local transform
never written by the engine), `GetGuestData` (`nAge` 0/1/2 = child/teen/adult, `nGender` 0/1 = male/female, `nGroupType`), `GetGuestUIName`
(kept in the save), `GetGuestGroupID`, `IsGroupInsidePark`, `SetPeepHidden(guest, bHidden)`, `GetNumGuests`; no list call: the entities are
in `SelectAndEditComponent.tEntities` (value `"Guest"`). `api.animationcontrol.SetBaseAnimation(visual, clip, rate, false, 0.0, true)`
works on them only with blend time 0. `IParkRatingManager:GetGuestCap()` -> `nCap, bUse`; `SetGuestCap(nCap, bUse)`.
Retail-verified 2026-11-30 (`mob_sync`): `animals:EntityIDToAnimalGUID` (UUID kept in the save), `animals:GetAnimalVisual` (the walking
entity; its transform is rewritten from the simulation every frame, so `transform:SetTransform` on it only changes what is drawn),
`animals:GetAgeStatus` against `animals.Juvenile` (there is no `IsJuvenile`), `staff:GetStaffRawName`, `staff:IsAtStaffBuilding`,
`navigationrequests:TravelTo(visual, pos, false, navigationworld:GetNavigationModeFilter("Default"),
navigationworld:GetAreaCostsFilterID("Default"))`, `CancelTravelTo`, `GetNavigationStatus` (1 travelling, 2 arrived, 3 failed),
`SetDesiredLocomotionState(visual, "Normal" | "Fast")`, `ResetDesiredLocomotionState`. Park settings setters:
`Helpers.ParkSettingsData.GetSettingDataFromID(tSettings.X).fnApply(tWorldAPIs, nil, value)`.

## 9. Events / messaging — `api.messaging`
`RegisterReceiver(msgType, fn)`, `UnregisterReceiver`, `RegisterGlobalReceiver`, `UnregisterGlobalReceiver`,
`SubmitMessage`, `SubmitGlobalMessage`. Receivers get a batched `_tMessages` table (fields not read by vanilla
code → **inspect at runtime**). Sync-relevant types:
`MsgType_PlacementPartCommittedMessage`, `MsgType_UndoRedoCompletedMessage`, `MsgType_AnimalPurchasedMessage`,
`MsgType_AnimalBornMessage`, `MsgType_AnimalDiedMessage`, `MsgType_ExhibitAnimalAddedMessage`,
`MsgType_ExhibitAnimalRemovedMessage`, `MsgType_AnimalAssignedHabitatChangedMessage`,
`MsgType_PlayerBlueprintSavedDeletedMessage`, `MsgType_PlayerParkSavedDeletedMessage`, `MsgType_ParkTimeRegularMessage`.

## 10. Verified retail findings & Lua ⇄ DLL bridge (version.dll diag.log)

| Finding | Evidence |
| :--- | :--- |
| A mod content pack loads from `Win64/ovldata/<Name>/` (`Manifest.xml` + `Main.ovl`, cobra-tools "Planet Coaster 2" preset, plain-text Lua) | exe opens our Manifest + main.ovl; our `require` / `AddContentToCall` / `Init` all run |
| `api.debug.ReadStringFromFile` / `WriteStringToFile` exist but are **stubbed**: return false, never touch the disk, for every root | runtime probe + CreateFileW hook |
| Lua HTTP is stubbed (`"Error: endpoint not yet implemented"` in `helpers.webavatar.lua`, `zoopediauimode.lua`) | decompiled source |
| Gameface inspector needs an `HttpServer` library the game doesn't ship | cohtml 2.2.6.2 disassembly |
| `Environments.StartScreenEnvironment` is never instantiated; only `DarwinEnvironment` (park) hosts managers | no `CreateEnvironment` call references it |
| `api.task.Spawn` tasks started from database `Init` never tick | 60-frame marker never appeared |
| Per-frame hook that works everywhere (menu included): wrap `require("Game.GameScript").OnAdvance` (BaseGame.Advance calls `self:OnAdvance` every frame; instances resolve through the class) | pump marker + bridge traffic |
| **UI injection works:** a content-pack UI overlay (`<pack>/UI/X.ovl` holding a `.ppuipkg` with `UIGameface/...` files) loaded via `api.ui2.LoadOverlay(name, "<pack>/UI/X")` → `IsOverlayLoaded` → `MapResources(name)` from the boot pump **shadows** vanilla files at the same path (patched `PauseMenu.js` rendered) and serves new paths | 2026-11-11 probe: extra Esc-menu button visible, vanilla buttons fine |
| Gameface `'ui'` data store accepts custom keys from Lua (`api.ui2.SetDataStoreElement(GetDataStoreContext("ui"), key, v)`); JS reads them with `DS.getValue(UI_CONTEXT, key)` / `bindDSPropsToState` | probe button label |
| Esc-menu JS → Lua: `sendEvent('PauseMenu_UI_Select', id)` reaches `MainHUD.OnPauseMenuUISelect`, wrappable on the `Windows.MainHUD` module table before the HUD is created | `pause menu select pz2coop_test` in diag.log |
| Game re-runs module files during boot (package cache resets): per-module state must live in `_G` | overlay load / hook install logged ~40× in the first second |
| Frontier Lua TValue is **24 bytes** (stock 5.3: 16); integers, `//`, `%`, wrap-around multiply behave as stock 5.3 | mem bridge discovery + codec self-test |

**Working transport:** a Lua integer table used as shared memory (`src/proxy_dll/mem_bridge.hpp`, `src/ovl_mod/pz2coop.bridge.lua`). Lua→DLL logging lands in `<game>/Win64/ovldata/PZ2Coop/logs/diag.log` as `lua: ...`. Useful JSON/UI helpers: `api.json.Stringify(t[, bPretty])` → `(bOK, sJson)`, `api.json.Parse(s)`, `api.json.GetArrayMetatable()`, and `api.ui2.RequestTriggerEvent / TriggerEventAtNextAdvance / RegisterForEvent / RequestRegisterForEvent`.

## 11. Other useful verified APIs
- `api.time`: `GetDeltaTime`, `GetDeltaTimeUnscaled`, `GetTotalTimeUnscaled`, `Pause`, `Unpause`, `SetTimeScaler`, `AcquireTimeScaler`.
- `api.game`: `GetEnvironment`, `RequestTransition(sWorld)`, `RequestReturnToStart`, `HasCommandLineArgument`, `GetVersionString`.
- `api.player`: `GetGameOwner`, `RegisterGameOwnerChangeCallback`, `RegisterPlayerChangeCallback`.
- `api.debug`: `Trace`, `WriteLine`, `Warning`, `Error`, `Assert`, `IsDebugAllowed`.
- `tWorldAPIs.worldserialisation`: `RegisterWorldSerialisationClient`, `SavePlacementPartID`, `LoadPlacementPartID`, `SaveEntityID`, `LoadEntityID`.
- `api.steam`: only `IsAvailable`, `IsInBigPictureMode`, `IsOnSteamDeck` (no networking exposed to Lua).

## 12. Camera, walk mode, spawned markers (decompiled 2026-11-25; used by pz2coop.presence.lua, retail unverified)
`V` = `decompiled_lua/vanilla/Content0/Main/`.
- Walk mode is camera mode `"Walking"` (`V/components.cameras.walkingcamera.lua`), first person only, no body.
  Enter: `tWorldAPIs.CameraModeManager:RequestMode("Walking", {vStartingPos = <eye pos>, vStartingYPR = Vector3(yaw,0,0)})`
  (`cameramodemanager.lua:1168-1184`; start pos = ground + `WalkingCamera.GetDefaultWalkingHeight()` (1.55 m), `walkingcamera.lua:337-382`).
  UI mode `"WalkingCamera"` (`V/editors.cameras.walkingcamerauimode.lua`) is the native explore on foot (prompt bar,
  F photo, E buggy, compass; camera params `bIsWildArea = true, bWalkingRotateLock = true`). Vanilla opens it only from
  the research outpost; the camera panel Explore button goes `WalkingCameraInit` -> `TryRequestWalkingMode` -> UI `"Select"`.
  All zoo walk requests (Explore button `walkingcamerainituimode.lua:95`, `GameCamera_WalkingCam` hotkey `:452`, shell
  `:224`) call `CameraModeManager.TryRequestWalkingMode`; start pos = `WalkingCamera.GetStartingPos(tData.tModeData, tWorldAPIs)`.
  Current UI mode: `tWorldAPIs.ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity())`.
- Research vehicle third person (vanilla): `Editors.Vehicle.DriveVehicleUIMode`, key `GameCamera_ToggleThirdPerson` (C)
  -> `self:SwitchCamera(b)` (sets `self.bThirdPersonCamera`); `TransitionIn` ends with
  `self:SwitchCamera(_tParams.bThirdPersonCamera)`. Camera sweep: `tWorldAPIs.voxelterrain:SphereSweep(
  CameraModeManager:GetVoxelTerrainID(), vStart, vDir, nLen, nRadius)` -> hit distance or nil (`thirdpersonvehiclecamera.lua:390-404`).
- Prompt bar: `GameDatabase.GetButtonPromptData("Empty").WalkingCamera.tMouse/tGamepad` (live table, read on each refresh,
  `managers.buttonpromptsmanager.lua:327`); entries `{sLocString, sLogicalControl, sLocation = "HUD_CenterPrompts"}`.
  Vanilla switch camera entry: `HUD_Controls_SwitchCamera` / `GameCamera_ToggleThirdPerson` (`database.c0buttonprompts.lua:1213`).
- Player avatar look: `GameDatabase.GetPlayer(GameDatabase.GetPlayerKey(api.player.GetGameOwner())):GetMainAvatarData()`
  -> `StartScreenAvatar.AvatarVersionCheck(tSaved.tData)` -> `api.multipart2.GetProperties(tAvatar)` -> `sPrefab, tProps`
  (start screen appends `"_StartScreen"` for its motion-graph prefab, `startscreen.shared.startscreenavatar.lua:142`).
  `sPrefab` is `"Peep_Avatar"`; spawning it bare in a park crashes the game (tested 2026-11-25).
- Avatar body in a park (the vehicle driver recipe): `StartScreenAvatar:new():Create(tAvatar, nParentID, sType, "Static")`
  (`editors.vehicle.drivevehicleuimode.lua:SwitchCamera`). Spawns `"Peep_Avatar_StartScreen"` with `MotionGraphName`,
  `AvatarType`, `AudioAvatar/IsPlayer` props as child of the parent; yields while loading (run it in a coroutine);
  `oAvatar.nAnimatedEntityID` = the avatar; destroy its `"Lights"` child. Motion graph layer `"Guest"`,
  `motiongraph:EnqueueLoopAction(id, "Guest", state)` with start-screen states only (`Static` etc., startscreenentity.lua:19).
- Mouse wheel: `tWorldAPIs.InputManager:GetMouseInput().RawZAxis` (`cameralogic.lua:500`); native explore on foot
  passes `bMagnifyEnabled = false`, so the walking camera ignores the wheel there.
- Avatar motion graph (`<group>.motiongraph`, vars `avatarguestbase.motiongraphvars`, both in
  `Content0/Worlds/StartScreenGlobeWorld/StartScreenGlobeWorld.ovl`): clips `TM$Appear_Low`, `CheckClothes`,
  `Clicked`, `Disappear`, `DriveBuggySteerLeft/Right/Straight`, `MouseOver_Smile/Wave`, `New_*`, `PeekAtUI_*`,
  `StandBaseIdle01/02`; no locomotion. Prefab `PeepBase_StartScreen` has `Animation` (`AnimName` = `DefaultAnimName`
  property) and `MotionGraph` components and loads package `Guests` (where `<group>$WalkBase/RunBase` live).
- Guest prefab: `api.multipart2.GenerateRandom(sGroup, variant)` returns a prefab name that varies (`"Peep"`,
  `"Peep_Acc"`, ...) plus `tProps` (55-69 props, `DefaultAnimName` `"AF$StandBaseIdle01"`). Spawning ANY of them with
  `InstantiatePrefab` in a park crashes the game (`PlanetZoo2.exe+0xb9af7b2`, 2026-11-25). `"Peep_" .. sGroup`
  (helpers.trackedrideutils.lua, Planet Zoo 1 leftover) does not exist: the request completes and no entity appears.
- Guest animation clips (`Content0/Characters/Guests/Guests.ovl`, 1,385 baked `.bani` files): `<group>$StandBaseIdle01` (`02`/`03`), `$WalkBase`, `$JogBase`, `$RunBase` for groups `AF`, `AM`, `TF`, `TM` (plus `CF`/`CM`; no crouch clip). All locomotion clips are in-place (zero root drift).
- **Verified runtime animation APIs (2026-11-25, live-verified in retail `PlanetZoo2.exe`, lazily bound so invisible to `pairs()`):**
  - Global `api.animationcontrol` (dot syntax, drives `AnimationControl` + `BakedAnimation` components):
    `SetBaseAnimation(nEntityID, sClipName[, nPlaybackRate=1.0, bWaitForCurrent=false, nBlendTime=0.0, bSkipIfPlaying=true])` (passing `nBlendTime > 0` activates native `BakedAnimation` hardware crossfade blending), `SetPlaybackRate(nEntityID, nRate)`,
    `IsRequestedBaseAnimationPlayingNow(nEntityID)`, `QueueOneShotAnimation`, `StopAnimation`,
    `ForceStopOneShot`, `ClearOneShotQueue`, `ClearOneShotQueueAndForceStopOneShot`.
  - World `tWorldAPIs.bakedanimation` (colon syntax): `RequestAllBonesForCalculate(nEntityID)`, `GetFloatStreamValue(nEntityID, sName)`.
  - World `tWorldAPIs.animation` (colon syntax, drives skeletal `.mani` `Animation` component): `PlayAnimation`, `SetPlaybackRate`, `SetPlaybackDirection`, `SetPropThrough`, `GetPropThrough`, `GetLength`, `GetFloatStreamValue`.
  - Clean animated avatar recipe (`src/ovl_mod/pz2coop.avatar.lua`): spawn a Lua root table with `Transform`, `AssetPackageLoader({PackageNames = {"CharacterPatterns", "Guests"}})`, `AssetPackageProvider`, `ModelSkeleton`, `BakedAnimation`, `AnimationControl`, `LevelOfDetail`, `RenderBoundingVolume`, `RenderGroup` (omitting crowd components `GuestVisual`/`GuestAnimation`/`BakedAnimTree` that crash outside the crowd sim, and omitting `MotionGraph`), then attach each multipart part (`Head`, `Hair`, `Torso`, `Legs`, optional `Accessory`/`Beard`) using vanilla `"PeepBodyPart"` with `BoundingScaler` and props from `api.multipart2.GetProperties(tAvatar)`. Switch clips at runtime via `api.animationcontrol.SetBaseAnimation(nAvatarID, "<G>$WalkBase")`.
- **Do NOT retry on avatars:** spawning `Peep` / `Peep_Acc` / `Peep_Avatar` crashes (`PlanetZoo2.exe+0xb9af7b2`); spawning with `MotionGraphName = ""` crashes; setting `DefaultAnimName` via `GetProperties` is overridden by the motion graph; `pairs()` on world API tables misses lazily bound methods.
- **Native IK feasibility (future research):** `PlanetZoo2.exe` ships CPU `IKHeadLook` + `IKFootPlant`, but they only run on CPU skeletal `Animation` (`.mani`, Staff OVLs, `AF`/`AM` only — no Teen `TF`/`TM` locomotion `.mani` clips), not GPU `BakedAnimation` (`.bani` in `Guests.ovl`).
- Staff skeletal `.mani` animations (`Content0/Characters/Staff/<Role>/<Role>.ovl`, `AF`/`AM` only — no Teen `TF`/`TM`): `<Role><AF|AM>$StandIdleContent01`, `Walk*OnSpot`, `RunOnSpot`, plus `WildLifeResearcher` crouch/prone/camera/binoculars and `Diver` swim clips. Share core `def_c_*`/`def_l_*`/`def_r_*` bones with avatars.
- Own pose: `CameraModeManager:GetPosYPRZoom()` -> `vPos, vYPR, nZoom` (yaw = `vYPR:X()`), `GetCurrentModeName()`,
  `GetCameraDataFinal()` -> `tFinal` (`vCentrePos` = orbit centre) (`cameramodemanager.lua:588,725-758`).
- Yaw/pitch convention (`components.cameras.camerautils.lua:39-44`): yaw = atan(x, z), pitch = -atan(y, horizontal);
  forward = (sin yaw cos pitch, -sin pitch, cos yaw cos pitch).
- Per frame `CameraModeManager.Advance` calls `tModeAPIs[mode].Advance` (the mode's module table, looked up each frame,
  `:414`), then writes `tModeData.tFinal.transformQ` to the main camera (`:424-426`). `CameraLogic.ApplyFinal` rebuilds
  `transformQ` from `vCameraPos` + `vCameraYPR` (`cameralogic.lua:1132-1147`), so replacing only `transformQ` after
  `WalkingCamera.Advance` moves the view without touching walking/collision state.
- Markers without the change list: `api.entity.InstantiatePrefab(sPrefab, sName, token, transformQ, parent, bAttach, tProps)`,
  `api.entity.CreateRequestCompletionToken`, `api.entity.HaveRequestsCompleted(token)`, `transform:HasTransform`,
  `transform:SetTransform / SetPosition`, `api.entity.DestroyEntity`. Ring: `"Char_Props_PlacementRing"`
  (`V/editors.cameras.walkingcamerainituimode.lua:42-89`). Guest bodies: do not spawn (see the avatar notes above).
- World label: `tEnvironment:RequireInterface("Interfaces.IUIBillboardWidgetsManager")`, widget type
  `tWorldAPIs.billboardwidgets.WidgetType_WidgetLabel`, `SetBillboardWidgetUIInfo(type, 1, {sLabel, vPos, nOpacity})`,
  `SetBillboardWidgetData(type, {...})`, `ClearBillboardWidgetData(type)` (`V/editors.volume.volumeedithelper.lua:67-68,599-608`).
  Shared with the volume / fence / camera-route editors.
- Airborne clips for a jump (`FEAT-03`; measured 2026-12-20 from the `Guests.ovl` baked clips, feet / hip / head per frame).
  Player bodies are `AF`, `AM`, `TF`, `TM`; staff `.mani` clips do not play on `BakedAnimation` avatars.
  - `$CoasterCrash_Air`: all four, 1.30-1.43 s loop, arms out, hip at standing height, no vertical travel. **Used.**
  - `$CoasterCrash_Air_Neutral`: `AF`/`TF` only; `AM`/`TM` are 3-4 frame stubs with the body collapsed at the origin.
  - `$CoasterCrash_Air_Ball`: all four, bent forward 45-75 degrees. `$PickedUp_In/Loop/Out`: 3 m of lift baked in.
  - `$StandReactExcitedJump` (a real jump): children only (`CF`/`CM`), different skeleton.
  - No adult clip is a takeoff or a landing. The first pose of `$PicnicSitNoFood` is a squat on `AM`/`TF`/`TM` (feet flat,
    hips 0.36-0.43 m down); `AF` crosses her ankles there, so she uses `$PicnicSitHoldFoodR` (0.50 m). `$StandReactDuck`
    bows `AM`/`TM` 80-110 degrees; `$StandTerrified` bends only 0.07-0.18 m.
- `SetBaseAnimation` switching rules (live neck traces 2026-12-21, `avatar_ui` jump case):
  - The new clip starts at the **relative position** of the old one (49 % through -> starts at 49 %), never at 0. One-shots
    (`QueueOneShotAnimation`) do start at 0, but `ClearOneShotQueueAndForceStopOneShot` cuts in one frame.
  - `nBlendTime` works only between clips of the **same `.banis` archive** (linear, exact length). Switching between our
    `Anims.ovl` and `Guests.ovl` always cuts in one frame: do it between matching poses.
  - A blend that is running is finished first, then the next one starts. `StopAnimation` is nil at runtime.
- Own baked clips (`.banis` / `.bani` version 8, `tools/anim_ovl.py`): the `.banis` root pointer at offset 0 must lead to a
  CPU bone map (pool type 4, 256 B per clip: `(bone, 255)` pairs, rest `0xFF`). Without it the game loads and shows the
  clips, then crashes at `PlanetZoo2.exe+0x1B8E411` when it reads one bone of a playing clip (crash 2026-12-21, read `0x22A`).
- Space on foot: `InputManager:GetKeyPressed("ToggleRotationSnap")` (logical control `Editors_ToggleRotationSnap`).

## 13. Part customisation and plumbing (decompiled + live `build_water`, 2026-11-29)
- Scale: `tWorldAPIs.scenery:GetPartScaleData(nPartID)` -> `{nScale, nMinScale, nMaxScale}`
  (`V/editors.audio.audioplacementutils.lua:68`); set on an edit/move object with `mo:SetScale(n, {})`
  (`V/editors.scenery.brushplacement.lua:1023`). Live: works on a new part and on an edited one.
- Custom image: `tWorldAPIs.scenery_customisables:CustomTextureActive(nPartID)`, `:GetCustomTexture(nPartID)` ->
  `nSource, sName` (`V/components.ui.custommediahelper.lua:77`); setters on the part's edit object
  `:SetCustomTextureActive(mo, b)`, `:SetCustomTexture(mo, nSource, sName)` (same file :269-274). `TextureSource_Provided = 0`,
  `TextureSource_User = 1` (retail). A provided name reads `[CustomTexture:TEX=|<file>|:DIR=|/run/ProvidedCustomTextures/<set>/|]`.
  Live: ignored on a part still being created; applied through `SceneryEditHelper.Yielding_EditExistingPart_Scenery`.
- Sign text: `tWorldAPIs.scenery:IsSignPart(nPartID)`, `scenery_signage:GetTextOnSign/GetFontOnSign(nPartID)`,
  `:SetTextOnSign/SetFontOnSign(mo, s)` (`V/components.ui.modularscenery.modularsceneryinfo_signtext.lua`). Live: works on a new part.
- Plumbing (water treatment, `V/editors.plumbing.plumbingeditmode.lua`, outside the undo system): entered with
  `BaseEditMode.SetNewMode("Plumbing"[, nEntityID])` (placing a pump/filter opens it, `V/editors.scenery.submodeplacement.lua:974`).
  Junction = `api.entity.InstantiatePrefab("PlumbingJunction", nil, token, TransformQ)`, removed with `api.entity.DestroyEntity`.
  `tWorldAPIs.park`: `IsPlumbingNode(e)`, `GetPlumbingNodeFromSpatial(e)`, `GetPlumbingNodeType(e)` (`PlumbingNodeType_Junction`),
  `PlumbingAddPipe(a, b)`, `PlumbingRemovePipe(a, b)`, `ArePlumbingNodesNeighbours(a, b)`, `PlumbingGetPipeFromSpatial(e)` -> `a, b`.
  Nodes are found with `spatial:SphereQuery(..., spatial.Flag_Plumbing, ...)`. Live: all used by `pz2coop.watersync.lua`.
- `GetPartResourceName` returns the engine's spelling, often lower case (`so_bench_01`); `CreateNewPart` accepts it.

## 14. Dynamic physics enrichment objects (live probe, 2026-12-03)
- `tWorldAPIs.spatial.Flag_Enrichment = 274877906944` (`1 << 38`, 64-bit flag — 32-bit `0xFFFFFFFF` masks miss it).
- `spatial:CylinderQuery(vBottom, vTop, radius, sp.Flag_Enrichment, 0, maxCount)` returns both static enrichment
  placements (`scenery_puppets:EntityIDToPlacementID(e) ~= nil`, e.g. `en_melon`, `en_mud_bath`) and dynamically
  spawned physics objects (`EntityIDToPlacementID(e) == nil`, e.g. `_Prefab en_large_ball_Game 49186`,
  `_Prefab en_small_ball_Game 49190`, `_Prefab en_bamboo_feeder_Game 49189`), spawned by `*_Spawner` parts
  listed in `Animals / GetEnrichmentItemNameData`.
- **Case B (Havok overwrites root transform):** `transform:SetTransform(nEnt, TransformQ.FromOrPos(q, vPos))`
  succeeds immediately (`CalculateWorldTransform` reflects the new pose), and the physics solver restores the
  rigidbody pose on the next simulation tick. Sync therefore follows the `MobSync` pattern: read simulated pose
  before writing, stream quantized 3D poses at 10 Hz (`0x31` field `p`), and apply smooth per-frame interpolated
  `SetTransform` overlays on non-owners.
- Per-frame `SetTransform` never moves the Havok body either (live 2026-12-04: pose read before each write stayed put
  for 1 s), and no physics flag's `RayCast` / walking sweep hits these toys. Vanilla's kinematic `FirstPersonCollider`
  prefab (`api.entity.InstantiatePrefab("FirstPersonCollider", ...)`, moved by `SetTransform`) pushes them like the
  walking camera does. `DestroyEntity` + `InstantiatePrefab("<name from _Prefab <name> <n>>", ...)` re-seats a toy as
  a new body at any pose; its spawner does not respawn one (G4, `pz2coop.physicssync.lua` StartReseat). The
  walking camera names its pusher `"FirstPersonCollider"` (`api.entity.FindEntityByName` finds it).
