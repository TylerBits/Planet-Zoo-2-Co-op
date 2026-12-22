-- Player NPC activities, Radial Emote Wheel, world object interactions, and carried props.
--   Pillar A: 3-page x 8-wedge Radial Emote Wheel (Social, Reactions, Props) triggered on foot via B / L3.
--   Pillar B: Proximity world interactions (Benches w/ 2 co-op seats, Picnic/Restaurant tables, Photo Boards,
--             Education Stations, Shops/Kiosks, Vending Machines, ATMs, Trash Bins, Restrooms, Donation Boxes,
--             Exhibit/Aquarium/Aviary reactions, Viewing Domes) with native floating tooltip.
--   Pillar C: Hand-bone prop attachment (Main_SmallResources.ovl), balloon pop gag, and playful PickedUp
--             Go-to-Friend arrival.
--   Sync:     Reliable JSON packet 0x12 with k = "action". Strict local whitelists — peer packets NEVER pass
--             raw clip or prefab strings to the engine. Late-joiners receive persistent prop/seat state on connect.
local global = _G
local api = global.api
local math = global.math
local string = global.string
local table = global.table
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local pairs = global.pairs
local ipairs = global.ipairs
local next = global.next
local pcall = global.pcall
local rawget = global.rawget
local rawset = global.rawset
local require = global.require
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Quaternion = require("Quaternion")
local Bridge = require("PZ2Coop.Bridge")
local Avatar = require("PZ2Coop.Avatar")
local Presence = require("PZ2Coop.Presence")
local Seats = require("PZ2Coop.Seats")

local Actions = module(...)

-- Feature flag: held props, facility/vending item pickup, and trash-bin tossing are temporarily disabled in the build
-- (code kept intact so we can revisit and polish them later).
local c_bPropsEnabled = false
-- FEAT-02: placeable scenery doors and shutters get no Open Door prompt and ignore remote door packets; their doorways stay
-- walkable as before the door feature. Staff gates, guest gates and facility doors are not affected.
local c_bSceneryDoorsEnabled = false

local c_nActionPacket = 0x12
local c_nScanInterval = 0.15 -- proximity scanner
local c_nScanRadiusM = 3.4 -- spatial query radius covering standard props + wide gates
local c_nDoorAnimDur = 0.40 -- seconds to smoothly swing/slide modular scenery doors open or closed
local c_nExhibitScanRadiusM = 3.2 -- idle exhibit viewing radius (never shows a hover popup)
local c_nExhibitIdleDelay = 30.0 -- seconds standing completely idle near an exhibit before smoothly watching it
local c_nExhibitBlendIn = 0.45 -- smooth crossfade into exhibit watching idle
local c_nExhibitBlendOut = 0.16 -- snappy crossfade out when moving away
local c_nEmoteMaxSeconds = 60 -- upper bound only; IsOneShotPlayingNow ends the move-cancel window when the clip ends
local c_nStandEyeHeight = 1.55
local c_nApproachWalkSpeed = 1.75 -- m/s natural NPC walk-up pace to chairs/benches
local c_nApproachTurnRate = 10.0 -- rad/s facing walk direction while approaching
local c_nAlignTurnRate = 8.5 -- rad/s turning in place to align with seat facing before sitting down
local c_nApproachTimeout = 3.0
local c_nTeenSitIdleSwap = 8.5 -- cycle SitBenchIdle01 <-> SitBenchIdle02 on teens while seated

-- Per-kind close proximity thresholds (horizontal metres from avatar feet to nearest interaction/seat point).
local c_tInteractionRange = {
  chair       = 1.55,
  bench       = 1.65,
  talkseating = 1.85,
  picnic      = 1.65,
  restaurant  = 1.65,
  bin        = 1.75,
  atm        = 1.60,
  vending    = 1.95,
  donation   = 1.55,
  photoboard = 1.65,
  education  = 1.65,
  restroom   = 1.60,
  shop       = 3.20,
  dome       = 1.95,
  door       = 2.05,
  gate       = 2.45,
  wide_gate  = 3.40,
}

-- Exact baked .bani clip durations (seconds) measured from Content0/Characters/Guests/Guests.ovl.
local c_tClipDuration = {
  ["$SitBenchIn"]        = {AF = 2.10, AM = 1.50, TF = 2.50, TM = 1.60},
  ["$SitBenchOut"]       = {AF = 1.53, AM = 1.53, TF = 1.37, TM = 1.27},
  ["$PicnicSitInNoFood"] = {AF = 2.53, AM = 2.07, TF = 2.10, TM = 2.97},
  ["$PicnicSitOut"]      = {AF = 3.40, AM = 3.43, TF = 2.77, TM = 2.43},
}

-- Non-seat scenery tokens that must never trigger Sit prompts (e.g. EA_PicnicCanopy, AnimalTalkSeatingRailing, Feeder_AquaticStation).
local c_tNonSeatTokens = {
  "canopy", "roof", "sign", "lamp", "light", "pillar", "column", "wall",
  "fence", "arch", "banner", "statue", "feeder", "filter", "heater", "cooler", "speaker",
  "railing", "stair",
}

-- Strict local whitelist: Emotes (Pages 1 & 2) — every clip verified in Guests.ovl across AF/AM/TF/TM.
local c_tEmotes = {
  -- Page 1: Social
  cheer      = {page = 1, label = "Cheer",         clip = "$StandReactCheer",       walkClip = "$WalkReactCheer",   loop = false},
  clap       = {page = 1, label = "Clap",          clip = "$FireworkShow_Clap",     walkClip = nil,                 loop = false},
  point      = {page = 1, label = "Point",         clip = "$StandReactPoint",       walkClip = "$WalkReactPoint_L", loop = false},
  laugh      = {page = 1, label = "Laugh",         clip = "$StandReactLaugh",       walkClip = nil,                 loop = false},
  cute       = {page = 1, label = "Cute / Aww",    clip = "$StandReactCute",        walkClip = nil,                 loop = false},
  dance      = {page = 1, label = "Groove",        clip = "$StandReactMusic",       walkClip = nil,                 loop = true},
  phone      = {page = 1, label = "Check Phone",   clip = "$StandCheckPhone",       walkClip = nil,                 loop = false, tempProp = "acc_mobilephoneright", bone = "def_r_attach_joint"},
  photo      = {page = 1, label = "Take Photo",    clip = "$StandInteractTakePhoto01", walkClip = nil,              loop = false},
  -- Page 2: Reactions
  excited    = {page = 2, label = "Excited!",      clip = "$FireworkShowStand_Exc", walkClip = nil,                 loop = false},
  spooked    = {page = 2, label = "Spooked",       clip = "$StandReactSpooked",     walkClip = nil,                 loop = false},
  disapprove = {page = 2, label = "Disapprove",    clip = "$StandReactDisapproval", walkClip = nil,                 loop = false},
  bored      = {page = 2, label = "Bored / Yawn",  clip = "$StandReactBored",       walkClip = "$WalkReactYawn",    loop = false},
  sad        = {page = 2, label = "Sad",           clip = "$StandReactSad",         walkClip = nil,                 loop = false},
  taunt      = {page = 2, label = "Taunt Glass",   clip = "$StandAnnoyAnimal",      walkClip = nil,                 loop = false},
  calm       = {page = 2, label = "Calm Down",     clip = "$StandCalmDown",         walkClip = nil,                 loop = false},
  sick       = {page = 2, label = "Sick / Gag",    clip = "$StandVomit",            walkClip = nil,                 loop = false},
}

-- Strict local whitelist: Carried Props (Page 3 wheel + authentic facility/vending items).
-- Prefabs, attach bones (def_l_attach_joint / def_r_attach_joint), and mode=2 partial clips verified in
-- Content0/Characters/Main_SmallResources.ovl and Content0/Characters/Guests/Guests.ovl across AM/AF/TM/TF.
local c_tProps = {
  prop_umbrella  = {label = "Umbrella",       prefab = "umbrella_blue",               bone = "def_r_attach_joint", clip = "$Partial_WalkHoldUmbrellaR", enterClip = "$Partial_WalkHoldUmbrellaRIn", exitClip = "$Partial_WalkHoldUmbrellaROut", kind = "umbrella"},
  prop_coffee    = {label = "Coffee",         prefab = "fad_coffeecup",               bone = "def_l_attach_joint", clip = "$Partial_WalkHoldCup_ArmL",  useClip = "$Partial_WalkDrinkCupL",   kind = "cup"},
  prop_burger    = {label = "Burger",         prefab = "fad_burger",                  bone = "def_r_attach_joint", clip = "$Partial_WalkHoldFood_ArmR", useClip = "$Partial_WalkEatFoodR",    kind = "food"},
  prop_icecream  = {label = "Ice Cream",      prefab = "fad_icecream",                bone = "def_l_attach_joint", clip = "$Partial_WalkHoldCup_ArmL",  useClip = "$Partial_WalkEatIceL",     kind = "ice"},
  prop_slushie   = {label = "Slushie",        prefab = "fad_slushiecup_blue",         bone = "def_l_attach_joint", clip = "$Partial_WalkHoldCup_ArmL",  useClip = "$Partial_WalkDrinkStrawL", kind = "straw"},
  prop_balloon   = {label = "Animal Balloon", prefab = "mch_novelty_balloon_giraffe", bone = "def_l_attach_joint", clip = "$Partial_WalkHoldItemL",     kind = "balloon", popFx = "mch_balloonpopfx_red"},
  prop_bag       = {label = "Shopping Bag",   prefab = "shoppingbag",                 bone = "def_r_attach_joint", clip = "$Partial_WalkWithBagR",      kind = "bag"},
  -- Additional authentic facility / vending machine props (syncable over 0x12 action packets)
  prop_hotdog    = {label = "Hotdog",         prefab = "fad_hotdog",                  bone = "def_r_attach_joint", clip = "$Partial_WalkHoldFood_ArmR", useClip = "$Partial_WalkEatFoodR",    kind = "food"},
  prop_donut     = {label = "Donut",          prefab = "fad_donut",                   bone = "def_r_attach_joint", clip = "$Partial_WalkHoldFood_ArmR", useClip = "$Partial_WalkEatFoodR",    kind = "food"},
  prop_cupcake   = {label = "Cupcake",        prefab = "fad_cupcakes_01",             bone = "def_r_attach_joint", clip = "$Partial_WalkHoldFood_ArmR", useClip = "$Partial_WalkEatFoodR",    kind = "food"},
  prop_chicken   = {label = "Fried Chicken",  prefab = "fad_chicken",                 bone = "def_r_attach_joint", clip = "$Partial_WalkHoldFood_ArmR", useClip = "$Partial_WalkEatFoodR",    kind = "food"},
  prop_taco      = {label = "Taco",           prefab = "fad_taco",                    bone = "def_r_attach_joint", clip = "$Partial_WalkHoldFood_ArmR", useClip = "$Partial_WalkEatFoodR",    kind = "food"},
  prop_soda      = {label = "Soda",           prefab = "fad_soda_blue",               bone = "def_l_attach_joint", clip = "$Partial_WalkHoldCup_ArmL",  useClip = "$Partial_WalkDrinkStrawL", kind = "straw"},
  prop_smoothie  = {label = "Smoothie",       prefab = "fad_smoothie",                bone = "def_l_attach_joint", clip = "$Partial_WalkHoldCup_ArmL",  useClip = "$Partial_WalkDrinkStrawL", kind = "straw"},
  prop_coffeecan = {label = "Iced Coffee",    prefab = "fad_coffeecan",               bone = "def_l_attach_joint", clip = "$Partial_WalkHoldCup_ArmL",  useClip = "$Partial_WalkDrinkCupL",   kind = "cup"},
}

-- Whitelisted partial bin-toss clips (1.10s, 71 upper-body/arm bones, verified in Guests.ovl across AM/AF/TM/TF).
local c_tBinTossClips = {
  ["$Partial_WalkBinLeftL"]  = true,
  ["$Partial_WalkBinRightL"] = true,
  ["$Partial_WalkBinLeftR"]  = true,
  ["$Partial_WalkBinRightR"] = true,
}

-- Strict local whitelist: World Interactions (Pillar B & C).
local c_tInteractions = {
  bench       = {label = "Sit",           enter = "$SitBenchIn",          idle = "$SitBenchIdle",     teenIdle = "$SitBenchIdle01", teenIdle2 = "$SitBenchIdle02", exit = "$SitBenchOut",   seat = true,  eyeHeight = 1.15},
  talkseating = {label = "Sit",           enter = "$SitBenchIn",          idle = "$SitBenchIdle",     teenIdle = "$SitBenchIdle01", teenIdle2 = "$SitBenchIdle02", exit = "$SitBenchOut",   seat = true,  eyeHeight = 1.15},
  chair       = {label = "Sit",           enter = "$SitBenchIn",          idle = "$SitBenchIdle",     teenIdle = "$SitBenchIdle01", teenIdle2 = "$SitBenchIdle02", exit = "$SitBenchOut",   seat = true,  eyeHeight = 1.15, singleSeat = true},
  picnic      = {label = "Sit at Table",  enter = "$PicnicSitInNoFood",   idle = "$PicnicSitNoFood",  exit = "$PicnicSitOut",       seat = true,  eyeHeight = 1.15},
  restaurant  = {label = "Dine",          enter = "$PicnicSitInNoFood",   idle = "$PicnicSitNoFood",  exit = "$PicnicSitOut",       seat = true,  eyeHeight = 1.15},
  photoboard = {label = "Pose at Board", enter = "$StandInteractEducationStationPhotoBoard_Shark01", loop = false},
  education  = {label = "Read Info",     enter = "$StandLearn",          loop = false, noPrompt = true}, -- AVA-12: no popup
  shop       = {label = "Buy Item",      enter = "$StandInteractKioskNormalIn",  loop = false, grantProp = "prop_coffee",  dur = 1.95, grantAt = 0.65},
  vending    = {label = "Use Vending",   enter = "$StandInteractiVMInteractIn",  loop = false, grantProp = "prop_slushie", dur = 1.30, grantAt = 0.60},
  atm        = {label = "Use ATM",       enter = "$StandInteractATMNormalIn",   loop = false},
  bin        = {label = "Toss Item",     enter = "$Partial_WalkBinRightR",      loop = false, clearProp = true, dur = 1.10, clearAt = 0.52},
  restroom   = {label = "Wash Hands",    enter = "$WashHands",                  loop = false},
  donation   = {label = "Donate",        enter = "$StandThrowItem",             loop = false, noPrompt = true}, -- AVA-12: no popup
  aquarium   = {label = "Watch Aquarium",enter = "$StandReactAquarium01",       idleWatch = true},
  aviary     = {label = "Watch Aviary",  enter = "$StandReactAviary01",         idleWatch = true},
  exhibit    = {label = "Watch Exhibit", enter = "$StandWatchExhibit",          idleWatch = true},
  dome       = {label = "Enter Dome",    enter = "$StandWatchExhibit",          loop = false, teleport = true},
  pickedup   = {label = "Drop In",       enter = "$PickedUp_In",         loop = false},
  door       = {label = "Open Door",     enter = "$StandInteractKioskNormalIn", loop = false, door = true},
  gate       = {label = "Open Gate",     enter = "$StandInteractKioskNormalIn", loop = false, door = true},
  wide_gate  = {label = "Open Gate",     enter = "$StandInteractKioskNormalIn", loop = false, door = true},
}

-- Decorative shop/facility sub-parts and foliage/trees that must never trigger Grab/Use prompts.
local c_tNonShopTokens = {
  "_sign", "_awning", "_wall_prop", "_roof_prop", "_screen", "_decal", "_wall_",
  "canopy", "fascia", "_architecture", "_shelf", "_island", "_fitting",
  "tree", "thorn", "acacia", "pine", "foliage", "plant", "bush", "palm", "fern", "shrub",
}

-- Non-trash tokens that contain "bin" as a substring and must never trigger Toss Item.
local c_tNonBinTokens = {
  "donation", "bobbin", "rubbing", "cabin", "turbine", "combin", "binturong", "binbag",
}

-- Specific Planet Zoo 2 shop brands & vending machines (verified from Content0/Environment/Scenery/Facilities/Facilities_Guest/Shops/).
-- If the resource name also contains "_machine" or "vending", ClassifyResourceName resolves kind="vending"; otherwise kind="shop".
local c_tShopBrandMatchers = {
  {pat = "perkypanda",          shopProp = "prop_coffee",   vmProp = "prop_coffeecan"},
  {pat = "chiefbeef",           shopProp = "prop_burger",   vmProp = "prop_burger"},
  {pat = "chiefleaf",           shopProp = "prop_burger",   vmProp = "prop_burger"},
  {pat = "hotdogsquad",         shopProp = "prop_hotdog",   vmProp = "prop_hotdog"},
  {pat = "berniesbakes",        shopProp = "prop_cupcake",  vmProp = "prop_cupcake"},
  {pat = "moonjellydoughnuts",  shopProp = "prop_donut",    vmProp = "prop_donut"},
  {pat = "toucaneat",           shopProp = "prop_chicken",  vmProp = "prop_chicken"},
  {pat = "vivalavegan",         shopProp = "prop_taco",     vmProp = "prop_taco"},
  {pat = "gelatobros",          shopProp = "prop_icecream", vmProp = "prop_icecream"},
  {pat = "cosmiccowmilkshake",  shopProp = "prop_smoothie", vmProp = "prop_smoothie"},
  {pat = "slushhour",           shopProp = "prop_slushie",  vmProp = "prop_slushie"},
  {pat = "pipshotsmoothie",     shopProp = "prop_smoothie", vmProp = "prop_smoothie"},
  {pat = "gulpeesoda",          shopProp = "prop_soda",     vmProp = "prop_soda"},
  {pat = "sodalightful",        shopProp = "prop_soda",     vmProp = "prop_soda"},
  {pat = "loonyblooons",        shopProp = "prop_balloon",  vmProp = "prop_balloon"},
  {pat = "balloonstand",        shopProp = "prop_balloon",  vmProp = "prop_balloon"},
  {pat = "informationcentre",   shopProp = "prop_umbrella", vmProp = "prop_umbrella"},
  {pat = "umbrelladisplay",     shopProp = "prop_umbrella", vmProp = "prop_umbrella"},
  {pat = "hatsfantastic",       shopProp = "prop_bag",      vmProp = "prop_bag"},
  {pat = "natureskeepers",      shopProp = "prop_bag",      vmProp = "prop_bag"},
  {pat = "trunkoftrinkets",     shopProp = "prop_bag",      vmProp = "prop_bag"},
  {pat = "souvenir_counter",    shopProp = "prop_bag",      vmProp = "prop_bag"},
  {pat = "shirtstand",          shopProp = "prop_bag",      vmProp = "prop_bag"},
  -- Generic keyword fallbacks (checked before generic "shop"/"kiosk"/"vending"!)
  {pat = "coffee",              shopProp = "prop_coffee",   vmProp = "prop_coffeecan"},
  {pat = "burger",              shopProp = "prop_burger",   vmProp = "prop_burger"},
  {pat = "hotdog",              shopProp = "prop_hotdog",   vmProp = "prop_hotdog"},
  {pat = "donut",               shopProp = "prop_donut",    vmProp = "prop_donut"},
  {pat = "doughnut",            shopProp = "prop_donut",    vmProp = "prop_donut"},
  {pat = "icecream",            shopProp = "prop_icecream", vmProp = "prop_icecream"},
  {pat = "gelato",              shopProp = "prop_icecream", vmProp = "prop_icecream"},
  {pat = "slush",               shopProp = "prop_slushie",  vmProp = "prop_slushie"},
  {pat = "smoothie",            shopProp = "prop_smoothie", vmProp = "prop_smoothie"},
  {pat = "soda",                shopProp = "prop_soda",     vmProp = "prop_soda"},
  {pat = "balloon",             shopProp = "prop_balloon",  vmProp = "prop_balloon"},
  {pat = "souvenirshop_umbrella", shopProp = "prop_umbrella", vmProp = "prop_umbrella"},
  {pat = "gift",                shopProp = "prop_bag",      vmProp = "prop_bag"},
  {pat = "souvenir",            shopProp = "prop_bag",      vmProp = "prop_bag"},
}

-- Resource-name pattern matchers for placed park scenery / facilities (lowercase substring match).
local c_tObjectMatchers = {
  {pat = "picnic",       kind = "picnic"},
  {pat = "bench",        kind = "bench"},
  {pat = "chair",        kind = "chair"},
  {pat = "stool",        kind = "chair"},
  {pat = "lounger",      kind = "chair"},
  {pat = "sofa",         kind = "bench"},
  {pat = "couch",        kind = "bench"},
  {pat = "pew",          kind = "bench"},
  {pat = "seating",      kind = "bench"},
  {pat = "seat",         kind = "chair"},
  {pat = "restauranttable", kind = "restaurant"}, -- AVA-10: not the Restaurant Station (FAC_Guest_Restaurant_Kitchen)
  {pat = "table",        kind = "picnic"},
  {pat = "photoboard",   kind = "photoboard"},
  {pat = "photo_board",  kind = "photoboard"},
  {pat = "education",    kind = "education"},
  {pat = "atm",          kind = "atm"},
  {pat = "donation",     kind = "donation"},
  {pat = "bin",          kind = "bin"},
  {pat = "trash",        kind = "bin"},
  {pat = "litter",       kind = "bin"},
  {pat = "toilet",       kind = "restroom"},
  {pat = "restroom",     kind = "restroom"},
  {pat = "viewingdome",  kind = "dome"},
  {pat = "viewing_dome", kind = "dome"},
  {pat = "dome",         kind = "dome"},
  {pat = "vending",      kind = "vending"},
  {pat = "shop",         kind = "shop"},
  {pat = "kiosk",        kind = "shop"},
}

-- Viewing-zone matchers: only trigger smoothly after the player stands idle beside an exhibit/aquarium/aviary.
local c_tViewingMatchers = {
  {pat = "aquarium", kind = "aquarium"},
  {pat = "aviary",   kind = "aviary"},
  {pat = "exhibit",  kind = "exhibit"},
}

local c_tEmotePrompt = {sLocString = "STRING_LITERAL:Value=|Emotes|", sLogicalControl = "Editors_ToggleAlignToSuggestions",
  sLocation = "HUD_CenterPrompts"}

local s = rawget(global, "__PZ2CoopActionsState")
if s == nil then
  s = {
    bInstalled = false,
    bWheelOpen = false,
    nWheelPage = 1,
    bWheelDirty = true,
    nWheelBlockUntil = 0,
    sActiveProp = nil,
    bAutoUmbrella = false,
    tPendingPropAction = nil, -- {op="grab"|"toss", nTimer, nTriggerAt, sPropId}
    sActiveLoopEmote = nil,
    sExhibitIdleKind = nil,
    nExhibitIdleTimer = 0,
    tActiveSeat = nil, -- {kind, x, y, z, yaw, eyeHeight, slot}
    tFriends = {}, -- remote player slot -> {sProp, tSeat, nGate}
    nScanTimer = 0,
    tHovered = nil, -- {kind, label, nEntityID, x, y, z, yaw, grantProp}
    nHighlightId = nil,
    bTooltipShown = false,
    bPromptAdded = false,
    tPopFx = {}, -- temporary pop VFX entities {nId, nUntil}
    tOpenDoors = {}, -- nEntityID -> animated scenery door / non-FPI habitat gate state
    nClock = 0,
  }
  rawset(global, "__PZ2CoopActionsState", s)
end

local Log = function(_sMsg)
  Bridge.Log("actions: " .. _sMsg)
end

local WorldAPIs = function()
  return api.world.GetWorldAPIs()
end

local IsFinite = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

local Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

local Clamp = function(_n, _lo, _hi)
  if _n < _lo then return _lo end
  if _n > _hi then return _hi end
  return _n
end

local Smoothstep = function(_t)
  local t = Clamp(_t, 0, 1)
  return t * t * (3.0 - 2.0 * t)
end

local WrapAngle = function(_n)
  return (_n + math.pi) % (2 * math.pi) - math.pi
end

local ClipDuration = function(_sClipSuffix, _sGroup, _nFallback)
  local tByGroup = _sClipSuffix and c_tClipDuration[_sClipSuffix]
  if type(tByGroup) == "table" then
    local nDur = tByGroup[_sGroup or "AM"] or tByGroup.AM
    if type(nDur) == "number" and nDur > 0 then
      return nDur
    end
  end
  return _nFallback or 1.6
end

-- AVA-07: the table lengths run long in game (seat trace: TM $SitBenchIn wraps ~1.0 s in, table 1.60), so a looping base clip
-- jumped back to its standing first frame before the phase ended (26-33 cm hip pop, sit 2x slower than guests).
-- Seat transitions now play once as one-shots over the next pose's base clip: the engine stops them at their real end.
-- ponytail: one scale from the TM trace (bench in/out, picnic out); per-clip lengths if another group still slides.
local c_nSeatClipScale = 0.62
local c_sStandIdleClip = "$StandBaseIdle01"

local SeatClipDuration = function(_sClipSuffix, _sGroup, _nFallback)
  return ClipDuration(_sClipSuffix, _sGroup, _nFallback) * c_nSeatClipScale
end

-- Plays a sit/stand clip once over _sBaseClip; without one-shots it falls back to looping the clip as the base.
local PlaySeatTransition = function(_tBody, _sClip, _sBaseClip, _nTableDur)
  if _tBody == nil or _tBody.tAnim == nil or _tBody.nAvatar == nil or _sClip == nil then
    return
  end
  Avatar.CancelOneShot(_tBody.tAnim, _tBody.nAvatar)
  local bOneShot = Avatar.PlayOneShot(_tBody.tAnim, _tBody.nAvatar, _sClip, (_nTableDur or 1.6) + 0.3, true)
  Avatar.SetBaseOverride(_tBody.tAnim, _tBody.nAvatar, bOneShot and _sBaseClip or _sClip, bOneShot and 0.10 or 0.18)
end

-- A transition ends once its root glide is done and the clip has stopped playing (or ran 0.3 s past its table length).
local SeatTransitionDone = function(_tBody, _nPhaseTime, _nDur)
  if _nPhaseTime < _nDur then
    return false
  end
  local bPlaying = _tBody ~= nil and _tBody.tAnim ~= nil and _tBody.tAnim.bOneShotActive == true
  return not bPlaying or _nPhaseTime >= _nDur / c_nSeatClipScale + 0.3
end

local CurrentPlayerPose = function()
  local tPose = Presence.GetOwnPose()
  if tPose ~= nil then
    local nBodyYaw = Presence.GetOwnBodyYaw and Presence.GetOwnBodyYaw() or nil
    return tPose.x, tPose.y, tPose.z, tPose.camYaw or tPose.yaw or 0, nBodyYaw or tPose.yaw or 0
  end
  local tWorld = WorldAPIs()
  if tWorld ~= nil and tWorld.CameraModeManager ~= nil then
    local vPos, vYPR = tWorld.CameraModeManager:GetPosYPRZoom()
    if vPos ~= nil then
      local nCamYaw = vYPR ~= nil and (vYPR.GetX and vYPR:GetX() or vYPR:X()) or 0
      return vPos:GetX(), vPos:GetY() - c_nStandEyeHeight, vPos:GetZ(), nCamYaw, nCamYaw
    end
  end
  return nil
end

local CurrentUIMode = function()
  local bOk, sMode = pcall(function()
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    return WorldAPIs().ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity())
  end)
  return bOk and sMode or nil
end

local SendAction = function(_tPayload)
  if Bridge.GetRole() == "none" or not (Bridge.IsPeerConnected() or Bridge.IsLoopback()) then
    return
  end
  local tOut = {k = "action"}
  for k, v in pairs(_tPayload) do
    tOut[k] = v
  end
  Bridge.SendPacket(c_nActionPacket, nil, tOut)
end

local PicnicClipForProp = function(_sPropId)
  local tP = _sPropId and c_tProps[_sPropId]
  if tP == nil then
    return "$PicnicSitNoFood"
  end
  if tP.kind == "food" then return "$PicnicSitHoldFoodR" end
  if tP.kind == "cup" then return "$PicnicSitHoldCupL" end
  if tP.kind == "straw" then return "$PicnicSitUseStrawL" end
  if tP.kind == "ice" then return "$PicnicSitUseIceL" end
  return "$PicnicSitNoFood"
end

local OwnAvatarGroup = function()
  local tBody = Presence.GetOwnBody()
  return tBody ~= nil and tBody.tAnim ~= nil and tBody.tAnim.sGroup or nil
end

local SeatIdleClip = function(_sKind, _sGroup, _sPropId, _nVariantIdx)
  local tInt = c_tInteractions[_sKind]
  if tInt == nil then
    return "$SitBenchIdle"
  end
  if _sKind == "picnic" then
    return PicnicClipForProp(_sPropId)
  end
  if _sKind == "restaurant" then
    local tP = _sPropId and c_tProps[_sPropId]
    if tP ~= nil and tP.kind == "food" then
      return "$SitRestaurantEat"
    end
    return PicnicClipForProp(_sPropId)
  end
  if (_sKind == "bench" or _sKind == "chair" or _sKind == "talkseating") and (_sGroup == "TF" or _sGroup == "TM") and tInt.teenIdle ~= nil then
    if _nVariantIdx == 2 and tInt.teenIdle2 ~= nil then
      return tInt.teenIdle2
    end
    return tInt.teenIdle
  end
  return tInt.idle or "$SitBenchIdle"
end

local GetFriend = function(_nSlot)
  local t = s.tFriends[_nSlot]
  if t == nil then
    t = {}
    s.tFriends[_nSlot] = t
  end
  return t
end

-- ---- own avatar actions --------------------------------------------------------------------------
local AttachPropWithClip = function(_tAnim, _nAvatar, _tP)
  if _tAnim == nil or _nAvatar == nil or _tP == nil then
    return false
  end
  return Avatar.AttachProp(_tAnim, _nAvatar, _tP.prefab, _tP.bone, _tP.clip, _tP.enterClip, _tP.exitClip, _tP.useClip)
end

local ApplyOwnProp = function(_sPropId, _bManual, _bNoSend, _bSuppressPopFx, _bKeepOneShot)
  if not c_bPropsEnabled then
    return false
  end
  local tBody = Presence.GetOwnBody()
  if _sPropId == nil or _sPropId == "prop_clear" then
    -- Balloon pop gag when clearing an equipped balloon manually (suppressed when tossing cleanly in a trash bin).
    local tOld = s.sActiveProp and c_tProps[s.sActiveProp]
    if not _bSuppressPopFx and tOld ~= nil and tOld.popFx ~= nil and tBody ~= nil and tBody.nAvatar ~= nil then
      pcall(function()
        local tok = api.entity.CreateRequestCompletionToken()
        local nFx = api.entity.InstantiatePrefab(tOld.popFx, "PZ2CoopBalloonPop", tok, nil, tBody.nAvatar, true, nil)
        if nFx ~= nil then
          table.insert(s.tPopFx, {nId = nFx, nUntil = s.nClock + 1.5})
        end
      end)
    end
    s.sActiveProp = nil
    s.bAutoUmbrella = false
    s.bWheelDirty = true
    if tBody ~= nil and tBody.tAnim ~= nil then
      Avatar.DetachProp(tBody.tAnim, tBody.nAvatar, _bKeepOneShot == true)
      if s.tActiveSeat == nil and s.sActiveLoopEmote == nil then
        Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar)
      end
    end
    if not _bNoSend then
      SendAction({op = "prop", id = "prop_clear", toss = _bSuppressPopFx == true or nil})
    end
    return true
  end
  local tP = c_tProps[_sPropId]
  if tP == nil then
    return false
  end
  s.sActiveProp = _sPropId
  s.bAutoUmbrella = not _bManual
  s.bWheelDirty = true
  if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
    AttachPropWithClip(tBody.tAnim, tBody.nAvatar, tP)
  end
  if not _bNoSend then
    SendAction({op = "prop", id = _sPropId})
  end
  return true
end

local PickBinTossClip = function(_sPropId, _tTarget)
  local tP = _sPropId and c_tProps[_sPropId]
  local bLeftHand = tP ~= nil and tP.bone == "def_l_attach_joint"
  local bBinOnLeft = false
  if type(_tTarget) == "table" and type(_tTarget.x) == "number" and type(_tTarget.z) == "number" then
    local px, _, pz, nYaw = CurrentPlayerPose()
    if px ~= nil and pz ~= nil then
      local nY = nYaw or 0
      local rx, rz = math.cos(nY), -math.sin(nY)
      local nSideDot = (_tTarget.x - px) * rx + (_tTarget.z - pz) * rz
      bBinOnLeft = nSideDot < 0
    end
  end
  if bBinOnLeft then
    return bLeftHand and "$Partial_WalkBinLeftL" or "$Partial_WalkBinLeftR"
  end
  return bLeftHand and "$Partial_WalkBinRightL" or "$Partial_WalkBinRightR"
end

local StepPendingPropAction = function(_nDt)
  local tAct = s.tPendingPropAction
  if tAct == nil then
    return
  end
  tAct.nTimer = (tAct.nTimer or 0) + (type(_nDt) == "number" and _nDt > 0 and _nDt or (1 / 60))
  if tAct.nTimer >= (tAct.nTriggerAt or 0) then
    s.tPendingPropAction = nil
    if tAct.op == "toss" then
      ApplyOwnProp("prop_clear", true, false, true, true)
    elseif tAct.op == "grab" and tAct.sPropId ~= nil then
      ApplyOwnProp(tAct.sPropId, true, false)
    end
  end
end

local CancelSeatImmediate = function(_bNoSend)
  if s.tActiveSeat == nil then
    return
  end
  local tOld = s.tActiveSeat
  local bWasCommitted = tOld.phase ~= "approaching"
  s.tActiveSeat = nil
  if Presence.CompleteSeatExit ~= nil and type(tOld.x) == "number" and type(tOld.y) == "number" and type(tOld.z) == "number" then
    Presence.CompleteSeatExit(tOld.x, tOld.y, tOld.z, tOld.yaw)
  else
    Presence.SetSeatOverride(nil)
  end
  local tBody = Presence.GetOwnBody()
  if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
    Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar, 0.18)
  end
  if bWasCommitted and not _bNoSend then
    SendAction({op = "clear", x = Cm(tOld.x), y = Cm(tOld.y), z = Cm(tOld.z)})
  end
end

local BeginSeatExit = function(_tSeat, _bNoSend)
  if _tSeat == nil or _tSeat.phase == "exiting" then
    return
  end
  local tInt = c_tInteractions[_tSeat.kind]
  local tBody = Presence.GetOwnBody()
  local sGroup = tBody ~= nil and tBody.tAnim ~= nil and tBody.tAnim.sGroup or "AM"
  local sExitClip = tInt and tInt.exit or "$SitBenchOut"
  _tSeat.phase = "exiting"
  _tSeat.nPhaseTime = 0
  _tSeat.nExitProgress = 0
  _tSeat.nWalkSpeed = 0
  _tSeat.nYawRate = 0
  _tSeat.exitStartX, _tSeat.exitStartY, _tSeat.exitStartZ = _tSeat.x, _tSeat.y, _tSeat.z
  _tSeat.exitStartEye = _tSeat.eyeHeight or _tSeat.sitEyeHeight or 1.15
  if Presence.SampleGroundY ~= nil and type(_tSeat.entryX) == "number" and type(_tSeat.entryY) == "number" and type(_tSeat.entryZ) == "number" then
    local nGroundY = Presence.SampleGroundY(_tSeat.entryX, _tSeat.entryY, _tSeat.entryZ, 0.60, 0.80)
    if nGroundY ~= nil and math.abs(nGroundY - _tSeat.entryY) <= 0.60 then
      _tSeat.entryY = nGroundY
    end
  end
  _tSeat.nExitDur = SeatClipDuration(sExitClip, sGroup, 1.50)
  PlaySeatTransition(tBody, sExitClip, c_sStandIdleClip, ClipDuration(sExitClip, sGroup, 1.50))
  if not _bNoSend then
    SendAction({op = "clear", x = Cm(_tSeat.entryX or _tSeat.x), y = Cm(_tSeat.entryY or _tSeat.y), z = Cm(_tSeat.entryZ or _tSeat.z)})
  end
  Log("standing up from " .. tostring(_tSeat.kind))
end

local BeginSeatEnter = function(_tSeat)
  if _tSeat == nil or _tSeat.phase == "entering" then
    return
  end
  local tInt = c_tInteractions[_tSeat.kind]
  local tBody = Presence.GetOwnBody()
  local sGroup = tBody ~= nil and tBody.tAnim ~= nil and tBody.tAnim.sGroup or "AM"
  local sEnterClip = tInt and tInt.enter or "$SitBenchIn"
  _tSeat.phase = "entering"
  _tSeat.nPhaseTime = 0
  _tSeat.nWalkSpeed = 0
  _tSeat.nYawRate = 0
  _tSeat.enterStartX, _tSeat.enterStartY, _tSeat.enterStartZ = _tSeat.x, _tSeat.y, _tSeat.z
  _tSeat.enterStartYaw = _tSeat.yaw
  _tSeat.nEnterDur = SeatClipDuration(sEnterClip, sGroup, 1.80)
  PlaySeatTransition(tBody, sEnterClip, SeatIdleClip(_tSeat.kind, sGroup, s.sActiveProp, 1), ClipDuration(sEnterClip, sGroup, 1.80))
  SendAction({op = "sit", id = _tSeat.kind, x = Cm(_tSeat.seatX), y = Cm(_tSeat.seatY), z = Cm(_tSeat.seatZ),
    yaw = math.floor(_tSeat.seatYaw * 1000 + 0.5)})
  Log("sitting down at " .. tostring(_tSeat.kind) .. " (slot " .. tostring(_tSeat.slot) .. ")")
end

local StandUp = function(_bNoSend, _bImmediate)
  if s.tActiveSeat == nil then
    return
  end
  if _bImmediate == true or s.tActiveSeat.phase == "approaching" then
    CancelSeatImmediate(_bNoSend)
    return
  end
  if s.tActiveSeat.phase == "entering" then
    s.tActiveSeat.bPendingExit = true
    return
  end
  if s.tActiveSeat.phase == "seated" then
    BeginSeatExit(s.tActiveSeat, _bNoSend)
  end
end

local StepOwnSeat = function(_nDt, _bMovePressed, _bActionPressed)
  local tSeat = s.tActiveSeat
  if tSeat == nil then
    return
  end
  local nDt = type(_nDt) == "number" and _nDt > 0 and math.min(_nDt, 0.1) or (1 / 60)
  local tInt = c_tInteractions[tSeat.kind]
  local tBody = Presence.GetOwnBody()
  local sGroup = tBody ~= nil and tBody.tAnim ~= nil and tBody.tAnim.sGroup or "AM"
  tSeat.nPhaseTime = (tSeat.nPhaseTime or 0) + nDt

  if tSeat.phase == "approaching" then
    -- Allow cancelling the walk-up cleanly with WASD (zero teleport: player stays right where they stopped).
    if _bMovePressed and tSeat.nPhaseTime >= 0.15 then
      CancelSeatImmediate(true)
      return
    end
    local dx = tSeat.entryX - tSeat.x
    local dz = tSeat.entryZ - tSeat.z
    local nDist = math.sqrt(dx * dx + dz * dz)
    if nDist > 0.06 and tSeat.nPhaseTime < c_nApproachTimeout then
      -- Natural NPC walk-up speed with smooth foot-plant deceleration over the final 25 cm.
      local nTargetSpeed = c_nApproachWalkSpeed
      if nDist < 0.25 then
        nTargetSpeed = 0.65 + (c_nApproachWalkSpeed - 0.65) * (nDist / 0.25)
      end
      local nStep = math.min(nDist, nTargetSpeed * nDt)
      local nFrac = nStep / nDist
      tSeat.x = tSeat.x + dx * nFrac
      tSeat.z = tSeat.z + dz * nFrac
      local nProgress = tSeat.nInitialDist > 1e-3 and Clamp(1.0 - (nDist - nStep) / tSeat.nInitialDist, 0, 1) or 1.0
      tSeat.y = tSeat.startY + (tSeat.entryY - tSeat.startY) * nProgress
      tSeat.eyeHeight = c_nStandEyeHeight
      local nMoveYaw = math.atan(dx, dz)
      local nYawDiff = WrapAngle(nMoveYaw - tSeat.yaw)
      local nYawStep = Clamp(nYawDiff, -c_nApproachTurnRate * nDt, c_nApproachTurnRate * nDt)
      tSeat.yaw = WrapAngle(tSeat.yaw + nYawStep)
      tSeat.nWalkSpeed = nStep / nDt
      tSeat.nYawRate = nYawStep / nDt
      return
    end
    -- Reached entry spot right in front of the seat: smoothly pivot to face seatYaw before playing SitBenchIn.
    tSeat.x, tSeat.y, tSeat.z = tSeat.entryX, tSeat.entryY, tSeat.entryZ
    tSeat.nWalkSpeed = 0
    local nAlignDiff = WrapAngle(tSeat.seatYaw - tSeat.yaw)
    if math.abs(nAlignDiff) > 0.10 and tSeat.nPhaseTime < c_nApproachTimeout then
      local nTurnStep = Clamp(nAlignDiff, -c_nAlignTurnRate * nDt, c_nAlignTurnRate * nDt)
      tSeat.yaw = WrapAngle(tSeat.yaw + nTurnStep)
      tSeat.nYawRate = nTurnStep / nDt
      return
    end
    tSeat.yaw = tSeat.seatYaw
    tSeat.nYawRate = 0
    -- Re-verify right before sitting down that neither a remote peer nor an NPC took this exact seat while we walked up.
    local tWorld = WorldAPIs()
    local tFreshNpcs = Seats.CollectNearbyNpcs(tWorld, tSeat.seatX, tSeat.seatY, tSeat.seatZ, 6.0, true)
    local bOcc, sReason = Seats.IsSlotOccupied(tSeat, s.tFriends, tFreshNpcs)
    if bOcc then
      local tAlt = Seats.PickBestFreeSeat(tWorld, tSeat.nRootEnt, tSeat.kind, tSeat.sResName, tSeat.nPartID,
        tSeat.rootX, tSeat.rootY, tSeat.rootZ, tSeat.rootYaw, tSeat.x, tSeat.y, tSeat.z,
        OwnAvatarGroup(), s.tFriends, tFreshNpcs)
      if tAlt ~= nil then
        tSeat.anchorX, tSeat.anchorY, tSeat.anchorZ = tAlt.anchorX, tAlt.anchorY, tAlt.anchorZ
        tSeat.seatX, tSeat.seatY, tSeat.seatZ, tSeat.seatYaw = tAlt.seatX, tAlt.seatY, tAlt.seatZ, tAlt.seatYaw
        tSeat.entryX, tSeat.entryY, tSeat.entryZ = tAlt.entryX, tAlt.entryY, tAlt.entryZ
        tSeat.slot = tAlt.slot
        tSeat.nSeatEnt = tAlt.nSeatEnt
        tSeat.startY = tSeat.y
        tSeat.nInitialDist = math.sqrt((tAlt.entryX - tSeat.x) ^ 2 + (tAlt.entryZ - tSeat.z) ^ 2)
        tSeat.nPhaseTime = 0
        Log("seat taken by " .. tostring(sReason) .. " during walk-up; redirecting to slot " .. tostring(tAlt.slot))
        return
      end
      Log("seat taken by " .. tostring(sReason) .. " during walk-up and no free seats left; cancelling sit")
      CancelSeatImmediate(true)
      return
    end
    BeginSeatEnter(tSeat)
    return
  end

  if tSeat.phase == "entering" then
    local nDur = tSeat.nEnterDur or 1.10
    local u = Smoothstep(tSeat.nPhaseTime / math.max(0.25, nDur * 0.78))
    tSeat.x = tSeat.enterStartX + (tSeat.seatX - tSeat.enterStartX) * u
    tSeat.y = tSeat.enterStartY + (tSeat.seatY - tSeat.enterStartY) * u
    tSeat.z = tSeat.enterStartZ + (tSeat.seatZ - tSeat.enterStartZ) * u
    tSeat.yaw = WrapAngle(tSeat.enterStartYaw + WrapAngle(tSeat.seatYaw - tSeat.enterStartYaw) * u)
    tSeat.eyeHeight = c_nStandEyeHeight + (tSeat.sitEyeHeight - c_nStandEyeHeight) * u
    if (_bMovePressed or _bActionPressed) and tSeat.nPhaseTime >= 0.25 then
      tSeat.bPendingExit = true
    end
    if SeatTransitionDone(tBody, tSeat.nPhaseTime, math.max(0.25, nDur * 0.78)) then
      tSeat.x, tSeat.y, tSeat.z = tSeat.seatX, tSeat.seatY, tSeat.seatZ
      tSeat.yaw = tSeat.seatYaw
      tSeat.eyeHeight = tSeat.sitEyeHeight
      if tSeat.bPendingExit then
        BeginSeatExit(tSeat, false)
        return
      end
      -- Re-check occupancy right before committing to "seated" in case an NPC took this slot mid-sit-down.
      local tWorld = WorldAPIs()
      local tFreshNpcs = Seats.CollectNearbyNpcs(tWorld, tSeat.seatX, tSeat.seatY, tSeat.seatZ, 6.0, true)
      local bOcc, sReason = Seats.IsSlotOccupied(tSeat, s.tFriends, tFreshNpcs)
      if bOcc then
        local tAlt = Seats.PickBestFreeSeat(tWorld, tSeat.nRootEnt, tSeat.kind, tSeat.sResName, tSeat.nPartID,
          tSeat.rootX, tSeat.rootY, tSeat.rootZ, tSeat.rootYaw, tSeat.seatX, tSeat.seatY, tSeat.seatZ,
          OwnAvatarGroup(), s.tFriends, tFreshNpcs)
        if tAlt ~= nil then
          tSeat.anchorX, tSeat.anchorY, tSeat.anchorZ = tAlt.anchorX, tAlt.anchorY, tAlt.anchorZ
          tSeat.seatX, tSeat.seatY, tSeat.seatZ, tSeat.seatYaw = tAlt.seatX, tAlt.seatY, tAlt.seatZ, tAlt.seatYaw
          tSeat.entryX, tSeat.entryY, tSeat.entryZ = tAlt.entryX, tAlt.entryY, tAlt.entryZ
          tSeat.slot = tAlt.slot
          tSeat.nSeatEnt = tAlt.nSeatEnt
          tSeat.x, tSeat.y, tSeat.z, tSeat.yaw = tAlt.seatX, tAlt.seatY, tAlt.seatZ, tAlt.seatYaw
          Log("seat taken by " .. tostring(sReason) .. " during enter; shifted to slot " .. tostring(tAlt.slot))
        else
          Log("seat taken by " .. tostring(sReason) .. " during enter and no free seats left; standing up")
          BeginSeatExit(tSeat, false)
          return
        end
      end
      tSeat.phase = "seated"
      tSeat.nPhaseTime = 0
      tSeat.nIdleTimer = 0
      tSeat.nOccCheckTimer = 0
      tSeat.nIdleVariantIdx = 1
      if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
        local sIdle = SeatIdleClip(tSeat.kind, sGroup, s.sActiveProp, tSeat.nIdleVariantIdx)
        Avatar.SetBaseOverride(tBody.tAnim, tBody.nAvatar, sIdle, 0.22)
      end
    end
    return
  end

  if tSeat.phase == "seated" then
    tSeat.x, tSeat.y, tSeat.z = tSeat.seatX, tSeat.seatY, tSeat.seatZ
    tSeat.yaw = tSeat.seatYaw
    tSeat.eyeHeight = tSeat.sitEyeHeight
    tSeat.nWalkSpeed = 0
    tSeat.nYawRate = 0
    -- While seated, periodically check if an NPC sat directly in our exact slot (0.35 m tight radius).
    -- If so, shift to an adjacent free slot on the same bench/table or stand up cleanly to avoid clipping.
    tSeat.nOccCheckTimer = (tSeat.nOccCheckTimer or 0) + nDt
    if tSeat.nOccCheckTimer >= 0.5 then
      tSeat.nOccCheckTimer = 0
      local tWorld = WorldAPIs()
      local tNearNpcs = Seats.CollectNearbyNpcs(tWorld, tSeat.seatX, tSeat.seatY, tSeat.seatZ, 4.0, false)
      local bOverlap = false
      local nTightR2 = 0.35 * 0.35
      for _, tNpc in ipairs(tNearNpcs) do
        if tNpc.x ~= nil and tNpc.z ~= nil and (tNpc.y == nil or math.abs(tNpc.y - tSeat.seatY) <= 0.65) then
          local dx, dz = tNpc.x - tSeat.seatX, tNpc.z - tSeat.seatZ
          if dx * dx + dz * dz < nTightR2 then
            bOverlap = true
            break
          end
        end
      end
      if bOverlap then
        local tFreshNpcs = Seats.CollectNearbyNpcs(tWorld, tSeat.seatX, tSeat.seatY, tSeat.seatZ, 6.0, true)
        local tAlt = Seats.PickBestFreeSeat(tWorld, tSeat.nRootEnt, tSeat.kind, tSeat.sResName, tSeat.nPartID,
          tSeat.rootX, tSeat.rootY, tSeat.rootZ, tSeat.rootYaw, tSeat.seatX, tSeat.seatY, tSeat.seatZ,
          OwnAvatarGroup(), s.tFriends, tFreshNpcs)
        if tAlt ~= nil then
          tSeat.anchorX, tSeat.anchorY, tSeat.anchorZ = tAlt.anchorX, tAlt.anchorY, tAlt.anchorZ
          tSeat.seatX, tSeat.seatY, tSeat.seatZ, tSeat.seatYaw = tAlt.seatX, tAlt.seatY, tAlt.seatZ, tAlt.seatYaw
          tSeat.entryX, tSeat.entryY, tSeat.entryZ = tAlt.entryX, tAlt.entryY, tAlt.entryZ
          tSeat.slot = tAlt.slot
          tSeat.nSeatEnt = tAlt.nSeatEnt
          tSeat.x, tSeat.y, tSeat.z, tSeat.yaw = tAlt.seatX, tAlt.seatY, tAlt.seatZ, tAlt.seatYaw
          Log("NPC overlapped seated slot; shifted to adjacent slot " .. tostring(tAlt.slot))
        else
          Log("NPC overlapped seated slot and bench full; standing up")
          BeginSeatExit(tSeat, false)
          return
        end
      end
    end
    -- Subtle seated idle variety for teens (SitBenchIdle01 <-> SitBenchIdle02) & live prop updates at picnic/restaurant tables.
    if (tSeat.kind == "bench" or tSeat.kind == "chair" or tSeat.kind == "talkseating") and (sGroup == "TF" or sGroup == "TM") then
      tSeat.nIdleTimer = (tSeat.nIdleTimer or 0) + nDt
      if tSeat.nIdleTimer >= c_nTeenSitIdleSwap then
        tSeat.nIdleTimer = 0
        tSeat.nIdleVariantIdx = (tSeat.nIdleVariantIdx == 1) and 2 or 1
      end
    end
    if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
      local sDesiredIdle = SeatIdleClip(tSeat.kind, sGroup, s.sActiveProp, tSeat.nIdleVariantIdx)
      if tBody.tAnim.sOverrideSuffix ~= sDesiredIdle then
        Avatar.SetBaseOverride(tBody.tAnim, tBody.nAvatar, sDesiredIdle, 0.35)
      end
    end
    if (_bMovePressed or _bActionPressed) and tSeat.nPhaseTime >= 0.15 then
      BeginSeatExit(tSeat, false)
    end
    return
  end

  if tSeat.phase == "exiting" then
    local nDur = tSeat.nExitDur or 0.90
    local nBlendDur = math.max(0.15, nDur * 0.85)
    local u = Smoothstep(tSeat.nPhaseTime / nBlendDur)
    tSeat.nExitProgress = u
    tSeat.x = tSeat.exitStartX + (tSeat.entryX - tSeat.exitStartX) * u
    tSeat.y = tSeat.exitStartY + (tSeat.entryY - tSeat.exitStartY) * u
    tSeat.z = tSeat.exitStartZ + (tSeat.entryZ - tSeat.exitStartZ) * u
    tSeat.eyeHeight = tSeat.exitStartEye + (c_nStandEyeHeight - tSeat.exitStartEye) * u
    if SeatTransitionDone(tBody, tSeat.nPhaseTime, nBlendDur) then
      tSeat.x, tSeat.y, tSeat.z = tSeat.entryX, tSeat.entryY, tSeat.entryZ
      tSeat.eyeHeight = c_nStandEyeHeight
      tSeat.nExitProgress = 1
      s.tActiveSeat = nil
      if Presence.CompleteSeatExit ~= nil then
        Presence.CompleteSeatExit(tSeat.entryX, tSeat.entryY, tSeat.entryZ, tSeat.yaw)
      else
        Presence.SetSeatOverride(nil)
      end
      if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
        Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar, 0.18)
      end
      Log("finished standing up")
    end
  end
end

local StepOneFriendSeat = function(_nDt, _nSlot, _tFriend)
  local tF = _tFriend.tSeat
  if tF == nil then
    return
  end
  local nDt = type(_nDt) == "number" and _nDt > 0 and math.min(_nDt, 0.1) or (1 / 60)
  local tInt = c_tInteractions[tF.kind]
  local tBody = Presence.GetFriendBody(_nSlot)
  local sGroup = tBody ~= nil and tBody.tAnim ~= nil and tBody.tAnim.sGroup or "AM"
  tF.nPhaseTime = (tF.nPhaseTime or 0) + nDt

  if tF.phase == "entering" then
    local nDur = tF.nEnterDur or SeatClipDuration(tInt and tInt.enter, sGroup, 1.80)
    local nGlide = math.max(0.25, nDur * 0.78)
    if tF.enterStartX ~= nil then
      local u = Smoothstep(tF.nPhaseTime / nGlide)
      tF.x = tF.enterStartX + (tF.seatX - tF.enterStartX) * u
      tF.y = tF.enterStartY + (tF.seatY - tF.enterStartY) * u
      tF.z = tF.enterStartZ + (tF.seatZ - tF.enterStartZ) * u
      tF.yaw = WrapAngle(tF.enterStartYaw + WrapAngle(tF.seatYaw - tF.enterStartYaw) * u)
    end
    if SeatTransitionDone(tBody, tF.nPhaseTime, nGlide) then
      tF.phase = "seated"
      tF.nPhaseTime = 0
      if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
        local sIdle = SeatIdleClip(tF.kind, sGroup, _tFriend.sProp, 1)
        Avatar.SetBaseOverride(tBody.tAnim, tBody.nAvatar, sIdle, 0.22)
      end
    end
  elseif tF.phase == "exiting" then
    local nDur = tF.nExitDur or SeatClipDuration(tInt and tInt.exit, sGroup, 1.50)
    local nBlendDur = math.max(0.15, nDur * 0.85)
    if type(tF.exitStartX) == "number" and type(tF.entryX) == "number" then
      local u = Smoothstep(tF.nPhaseTime / nBlendDur)
      tF.x = tF.exitStartX + (tF.entryX - tF.exitStartX) * u
      tF.y = tF.exitStartY + (tF.entryY - tF.exitStartY) * u
      tF.z = tF.exitStartZ + (tF.entryZ - tF.exitStartZ) * u
    end
    if SeatTransitionDone(tBody, tF.nPhaseTime, nBlendDur) then
      _tFriend.tSeat = nil
      Presence.SetFriendSeatOverride(nil, _nSlot)
      if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
        Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar, 0.18)
      end
    end
  end
end

-- The game counts open requests per gate, so each player holds at most one request and gives back only its own.
local SetFriendGate = function(_nSlot, _tFriend, _nGate, _tPos)
  if _tFriend.nGate == _nGate then
    return
  end
  local tWorld = WorldAPIs()
  local attractions = tWorld ~= nil and tWorld.attractions or nil
  local nOld = _tFriend.nGate
  _tFriend.nGate = _nGate
  if attractions ~= nil then
    if nOld ~= nil and tWorld.transform:HasTransform(nOld) then
      pcall(attractions.ReleaseHabitatGateOpenRequest, attractions, nOld)
    end
    if _nGate ~= nil then
      pcall(attractions.RequestHabitatGateOpen, attractions, _nGate)
    end
  end
  Presence.SetOpenGatePos("remote" .. _nSlot, _tPos)
  Presence.SetRemoteOpenGate(_nGate, _nSlot)
end

local StepFriendSeat = function(_nDt)
  local bOnline = Bridge.IsPeerConnected() or Bridge.IsLoopback()
  for nSlot, tFriend in pairs(s.tFriends) do
    if not bOnline or (Bridge.IsPlayerHere ~= nil and not Bridge.IsPlayerHere(nSlot)) then
      SetFriendGate(nSlot, tFriend, nil)
      s.tFriends[nSlot] = nil
    else
      StepOneFriendSeat(_nDt, nSlot, tFriend)
    end
  end
end

Actions.PlayEmote = function(_sId)
  if _sId == "prop_clear" or c_tProps[_sId] ~= nil then
    if not c_bPropsEnabled then
      return false
    end
    s.tPendingPropAction = nil
    return ApplyOwnProp(_sId, true, false)
  end
  local tE = c_tEmotes[_sId]
  if tE == nil then
    return false
  end
  StandUp(false, true)
  s.sExhibitIdleKind = nil
  s.nExhibitIdleTimer = 0
  local tBody = Presence.GetOwnBody()
  local bVehiclePass = false
  pcall(function()
    local Vehicles = require("PZ2Coop.Vehicles")
    bVehiclePass = Vehicles ~= nil and Vehicles.IsLocalPassenger ~= nil and Vehicles.IsLocalPassenger() == true
  end)
  local bMoving = not bVehiclePass and tBody ~= nil and tBody.tAnim ~= nil and (tBody.tAnim.nSmoothSpeed or 0) >= 0.35
  local sClip = (bMoving and tE.walkClip) or tE.clip
  if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
    if bVehiclePass then
      -- While seated inside the Research Vehicle, play emotes as one-shots so the avatar stays cleanly seated ($SitBenchIdle).
      Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, sClip, c_nEmoteMaxSeconds)
    elseif tE.loop then
      s.sActiveLoopEmote = _sId
      Avatar.SetBaseOverride(tBody.tAnim, tBody.nAvatar, sClip, 0.22)
    else
      s.sActiveLoopEmote = nil
      Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar)
      Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, sClip, c_nEmoteMaxSeconds)
    end
  end
  SendAction({op = "emote", id = _sId, moving = bMoving})
  Log("played emote " .. _sId)
  return true
end

local ClearHoverVisuals
local ClassifyResourceName

Actions.DiscoverSeatsForEntity = function(_tWorld, _nRootEnt, _sResName, _nPartID, _ex, _ey, _ez, _nYaw, _sKindOverride)
  local sKind = _sKindOverride
  if sKind == nil and type(_sResName) == "string" then
    sKind = ClassifyResourceName(_sResName)
  end
  return Seats.DiscoverSeats(_tWorld or WorldAPIs(), _nRootEnt, sKind or "bench", _sResName, _nPartID,
    _ex, _ey, _ez, _nYaw, OwnAvatarGroup())
end

Actions.GetActiveSeat = function()
  return s.tActiveSeat
end

-- First friend seat (any slot); used by the seat trace.
Actions.GetFriendSeat = function()
  for _, tF in pairs(s.tFriends) do
    if tF.tSeat ~= nil then
      return tF.tSeat
    end
  end
  return nil
end

Actions.StandUp = function(_bImmediate)
  return StandUp(false, _bImmediate == true)
end

Actions.StartSeat = function(_sKind, _nX, _nY, _nZ, _nYaw, _nRootEnt, _sResName, _nPartID, _tPrecomputedSlot)
  local tWorld = WorldAPIs()
  local sKind = Seats.ResolveSeatKind(tWorld, _sKind, _sResName, _nPartID)
  local tInt = c_tInteractions[sKind]
  if tInt == nil or not tInt.seat then
    return false
  end
  if s.tActiveSeat ~= nil then
    return false
  end

  local px, py, pz, _, nBodyYaw = CurrentPlayerPose()
  local sGroup = OwnAvatarGroup()
  local tNpcs = Seats.CollectNearbyNpcs(tWorld, px or _nX, py or _nY, pz or _nZ, 14.0, true)
  local tSlot = nil
  if type(_tPrecomputedSlot) == "table" and not Seats.IsSlotOccupied(_tPrecomputedSlot, s.tFriends, tNpcs) then
    tSlot = _tPrecomputedSlot
  else
    local tPicked, sResolvedKind = Seats.PickBestFreeSeat(tWorld, _nRootEnt, sKind, _sResName, _nPartID,
      _nX, _nY, _nZ, _nYaw or 0, px, py, pz, sGroup, s.tFriends, tNpcs, _nRootEnt ~= nil and py == nil)
    tSlot = tPicked
    if sResolvedKind ~= nil and c_tInteractions[sResolvedKind] ~= nil and c_tInteractions[sResolvedKind].seat then
      sKind = sResolvedKind
      tInt = c_tInteractions[sKind]
    end
  end
  if tSlot == nil then
    Log("refused sit at " .. tostring(sKind) .. ": all seats occupied or obstructed")
    return false
  end

  s.sActiveLoopEmote = nil
  s.sExhibitIdleKind = nil
  s.nExhibitIdleTimer = 0
  ClearHoverVisuals()
  s.tHovered = nil

  local nSeatX, nSeatY, nSeatZ, nSeatYaw = tSlot.seatX, tSlot.seatY, tSlot.seatZ, tSlot.seatYaw
  local nEntryX, nEntryY, nEntryZ, nSlot = tSlot.entryX, tSlot.entryY, tSlot.entryZ, tSlot.slot
  local nStartX = px ~= nil and px or nEntryX
  local nStartY = py ~= nil and py or nEntryY
  local nStartZ = pz ~= nil and pz or nEntryZ
  local nStartYaw = nBodyYaw ~= nil and nBodyYaw or nSeatYaw
  local nInitDist = math.sqrt((nEntryX - nStartX) ^ 2 + (nEntryZ - nStartZ) ^ 2)

  local tBody = Presence.GetOwnBody()
  if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
    Avatar.CancelOneShot(tBody.tAnim, tBody.nAvatar)
    Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar, 0.14)
  end

  s.tActiveSeat = {
    kind = sKind,
    phase = "approaching",
    nPhaseTime = 0,
    x = nStartX, y = nStartY, z = nStartZ,
    yaw = nStartYaw,
    eyeHeight = c_nStandEyeHeight,
    nWalkSpeed = 0,
    nYawRate = 0,
    startY = nStartY,
    nInitialDist = nInitDist,
    entryX = nEntryX, entryY = nEntryY, entryZ = nEntryZ,
    anchorX = tSlot.anchorX, anchorY = tSlot.anchorY, anchorZ = tSlot.anchorZ,
    seatX = nSeatX, seatY = nSeatY, seatZ = nSeatZ,
    seatYaw = nSeatYaw,
    sitEyeHeight = tInt.eyeHeight or 1.15,
    slot = nSlot,
    nSeatEnt = tSlot.nSeatEnt,
    nRootEnt = _nRootEnt,
    sResName = _sResName,
    nPartID = _nPartID,
    rootX = _nX, rootY = _nY, rootZ = _nZ, rootYaw = _nYaw or 0,
    bInward = tSlot.bInward == true,
    bPendingExit = false,
  }
  Presence.SetSeatOverride(s.tActiveSeat)

  -- If already standing right on the entry mark and facing the seat direction, sit down immediately;
  -- otherwise walk smoothly up to the entry mark first (never teleporting).
  if nInitDist <= 0.08 and math.abs(WrapAngle(nSeatYaw - nStartYaw)) <= 0.14 then
    BeginSeatEnter(s.tActiveSeat)
  else
    Log("walking up to " .. sKind .. " (slot " .. tostring(nSlot) .. ", dist " .. string.format("%.2f m", nInitDist) .. ")")
  end
  return true
end

local ToggleDoor

Actions.TriggerInteraction = function(_tTarget)
  if type(_tTarget) ~= "table" then
    return false
  end
  local tInt = c_tInteractions[_tTarget.kind]
  if tInt == nil then
    return false
  end
  if tInt.door and ToggleDoor ~= nil then
    return ToggleDoor(_tTarget, false)
  end
  if tInt.seat then
    return Actions.StartSeat(_tTarget.kind, _tTarget.x, _tTarget.y, _tTarget.z, _tTarget.yaw or 0,
      _tTarget.nEntityID, _tTarget.sResName, _tTarget.nPartID, _tTarget.tSeat)
  end
  if tInt.teleport then
    -- Viewing dome: step smoothly inside the dome center.
    pcall(function()
      WorldAPIs().CameraModeManager:RequestMode("Walking", {
        vStartingPos = Vector3:new(_tTarget.x, _tTarget.y + 1.55, _tTarget.z),
        vStartingYPR = Vector3:new(_tTarget.yaw or 0, 0, 0),
        bIsWildArea = true, bMagnifyEnabled = false, bWalkingRotateLock = true,
      })
    end)
  end
  local tBody = Presence.GetOwnBody()
  if tInt.clearProp then
    if not c_bPropsEnabled or s.sActiveProp == nil then
      return false
    end
    local sTossClip = PickBinTossClip(s.sActiveProp, _tTarget)
    s.tPendingPropAction = {op = "toss", nTimer = 0, nTriggerAt = tInt.clearAt or 0.52, sPropId = s.sActiveProp, sClip = sTossClip}
    if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
      Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, sTossClip, tInt.dur or 1.10, true)
    end
    SendAction({op = "interact", id = _tTarget.kind, clip = sTossClip})
    Log("tossing " .. tostring(s.sActiveProp) .. " into bin (" .. sTossClip .. ")")
    return true
  end
  local sGrant = _tTarget.grantProp or tInt.grantProp
  if sGrant ~= nil and c_tProps[sGrant] ~= nil then
    if not c_bPropsEnabled then
      return false
    end
    s.tPendingPropAction = {op = "grab", nTimer = 0, nTriggerAt = tInt.grantAt or 0.60, sPropId = sGrant}
    if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil and tInt.enter ~= nil then
      Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, tInt.enter, tInt.dur or 1.60, false)
    end
    SendAction({op = "interact", id = _tTarget.kind})
    Log("grabbing " .. sGrant .. " from " .. _tTarget.kind)
    return true
  end
  if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil and tInt.enter ~= nil then
    Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, tInt.enter, tInt.dur)
  end
  SendAction({op = "interact", id = _tTarget.kind})
  Log("triggered world interaction " .. _tTarget.kind)
  return true
end

-- ---- proximity scanner & native world tooltip (Pillar B) -----------------------------------------
local GetTooltipHUD = function(_uiHUD)
  if _uiHUD ~= nil and _uiHUD.ShowHelperTooltip ~= nil and _uiHUD.HideHelperTooltip ~= nil then
    return _uiHUD
  end
  local worldScript = api.world.GetScript(api.world.GetActive())
  local mainHUD = worldScript and worldScript.GetHUD and worldScript:GetHUD()
  if mainHUD == nil then
    return nil
  end
  if mainHUD.HideHelperTooltip ~= nil then
    return mainHUD
  end
  if mainHUD.gamefaceUIHUD ~= nil and mainHUD.gamefaceUIHUD.HideHelperTooltip ~= nil then
    return mainHUD.gamefaceUIHUD
  end
  return nil
end

ClearHoverVisuals = function()
  if s.nHighlightId ~= nil then
    pcall(function()
      local EditorConfig = require("Editors.Shared.EditorConfig")
      WorldAPIs().model:SetHighlighted(s.nHighlightId, EditorConfig.HighlightChannel_Custom, false)
    end)
    s.nHighlightId = nil
  end
  if s.bTooltipShown then
    s.bTooltipShown = false
    pcall(function()
      local hud = GetTooltipHUD(nil)
      if hud ~= nil and hud.HideHelperTooltip ~= nil then
        hud:HideHelperTooltip()
      end
    end)
  end
end

local HasAnyToken = function(_sLow, _tTokens)
  for _, sTok in ipairs(_tTokens) do
    if string.find(_sLow, sTok, 1, true) ~= nil then
      return true
    end
  end
  return false
end

ClassifyResourceName = function(_sResName)
  if type(_sResName) ~= "string" or _sResName == "" then
    return nil, nil
  end
  local sLow = string.lower(_sResName)
  -- 1. Check specific Planet Zoo 2 shop brands & vending machines before generic matchers (only when props are enabled).
  if c_bPropsEnabled and not HasAnyToken(sLow, c_tNonShopTokens) then
    local bIsMachine = string.find(sLow, "_machine", 1, true) ~= nil or string.find(sLow, "vending", 1, true) ~= nil
    for _, tBrand in ipairs(c_tShopBrandMatchers) do
      if string.find(sLow, tBrand.pat, 1, true) ~= nil then
        if bIsMachine then
          return "vending", tBrand.vmProp
        end
        return "shop", tBrand.shopProp
      end
    end
  end
  -- 2. Standard world object matchers (seats, ATMs, donation bins, trash bins, restrooms, domes, generic shops/vending).
  for _, tM in ipairs(c_tObjectMatchers) do
    if string.find(sLow, tM.pat, 1, true) ~= nil then
      if not c_bPropsEnabled and (tM.kind == "shop" or tM.kind == "vending" or tM.kind == "bin") then
        return nil, nil
      end
      local tInt = c_tInteractions[tM.kind]
      if tInt ~= nil and tInt.seat and HasAnyToken(sLow, c_tNonSeatTokens) then
        return nil, nil
      end
      if tM.kind == "bin" and HasAnyToken(sLow, c_tNonBinTokens) then
        return nil, nil
      end
      if (tM.kind == "shop" or tM.kind == "vending") and HasAnyToken(sLow, c_tNonShopTokens) then
        return nil, nil
      end
      return tM.kind, tM.grantProp
    end
  end
  return nil, nil
end

Actions.ClassifyResourceName = ClassifyResourceName

Actions.IsPropsEnabled = function()
  return c_bPropsEnabled == true
end

Actions.IsSceneryDoorsEnabled = function()
  return c_bSceneryDoorsEnabled == true
end

Actions.SetSceneryDoorsEnabled = function(_bEnabled)
  c_bSceneryDoorsEnabled = (_bEnabled == true)
end

Actions.SetPropsEnabled = function(_bEnabled)
  c_bPropsEnabled = (_bEnabled == true)
  if not c_bPropsEnabled then
    s.tPendingPropAction = nil
    if s.nWheelPage > 2 then
      s.nWheelPage = 1
      s.bWheelDirty = true
    end
  end
end

-- Resolves a spatial hit EntityID to its placement resource name (converting EntityID -> PlacementPartID via
-- scenery_puppets:EntityIDToPlacementID as retail PZ2 requires, walking parents up to 4 hops, with fallbacks).
-- Returns (sResourceName, nRootEntityID, nPlacementPartID).
local ResolveEntityResourceName = function(_tWorld, _nEnt)
  if _tWorld == nil or _nEnt == nil then
    return nil, _nEnt, nil
  end
  local puppets = _tWorld.scenery_puppets
  local placement = _tWorld.placement
  local trApi = _tWorld.transform
  local nCur = _nEnt
  for _ = 1, 5 do
    if nCur == nil then
      break
    end
    if puppets ~= nil and puppets.EntityIDToPlacementID ~= nil and placement ~= nil and placement.GetPartResourceName ~= nil then
      local bPOk, nPartID = pcall(puppets.EntityIDToPlacementID, puppets, nCur)
      if bPOk and nPartID ~= nil then
        local bROk, sRes = pcall(placement.GetPartResourceName, placement, nPartID)
        if bROk and type(sRes) == "string" and sRes ~= "" then
          return sRes, nCur, nPartID
        end
      end
    end
    if trApi == nil or trApi.GetParent == nil then
      break
    end
    local bPar, nParent = pcall(trApi.GetParent, trApi, nCur)
    if not bPar or nParent == nil or nParent == nCur then
      break
    end
    nCur = nParent
  end
  -- Direct fallback (offline tests / part IDs matching entity IDs)
  if placement ~= nil and placement.GetPartResourceName ~= nil then
    local bROk, sRes = pcall(placement.GetPartResourceName, placement, _nEnt)
    if bROk and type(sRes) == "string" and sRes ~= "" then
      return sRes, _nEnt, _nEnt
    end
  end
  if api.entity ~= nil and api.entity.GetName ~= nil then
    local bNOk, sEntName = pcall(api.entity.GetName, _nEnt)
    if bNOk and type(sEntName) == "string" and sEntName ~= "" then
      return sEntName, _nEnt, nil
    end
  end
  return nil, _nEnt, nil
end

-- ---- universal doors & wide gates (scenery doors, paired double doors, shutters, guest/transport/glass-tunnel gates) --
local ClassifySceneryDoor = function(_sResName)
  if type(_sResName) ~= "string" or _sResName == "" then
    return nil
  end
  local sLow = string.lower(_sResName)
  if string.find(sLow, "aquarium", 1, true) ~= nil then
    return nil
  end
  -- Reject non-leaf door frames, toppers, canopies, signs, wall cutouts, archways, and open shutters
  for _, sSkip in ipairs({"_frame_", "_topper", "_top_", "canopy", "sign", "_wall_", "_panel_",
    "wallpaper", "emissive", "_open", "_post", "_roller", "_trim", "arch", "tunnel"}) do
    if string.find(sLow, sSkip, 1, true) ~= nil then
      return nil
    end
  end
  if string.find(sLow, "door_shutter_01_closed", 1, true) ~= nil then
    return {sKind = "door", sStyle = "shutter", nHalfW = 1.45, nHalfDepth = 0.75, nMaxY = 2.80, nSlideY = 2.25}
  end
  if string.find(sLow, "door_shutter_01_gate_2m", 1, true) ~= nil or
    string.find(sLow, "fence_05_door_2m", 1, true) ~= nil then
    return {sKind = "door", sStyle = "swing", nHalfW = 1.25, nHalfDepth = 0.75, nMaxY = 2.60, nHingeOffset = 0.95}
  end
  if string.find(sLow, "fence_05_door_3m", 1, true) ~= nil then
    return {sKind = "door", sStyle = "swing", nHalfW = 1.65, nHalfDepth = 0.75, nMaxY = 2.60, nHingeOffset = 1.40}
  end
  if string.find(sLow, "door_shutter_01_gate_1m", 1, true) ~= nil or
    string.find(sLow, "fence_05_door_1m", 1, true) ~= nil then
    return {sKind = "door", sStyle = "swing", nHalfW = 0.75, nHalfDepth = 0.65, nMaxY = 2.45, nHingeOffset = 0.48}
  end
  if string.find(sLow, "pl_hatch_wood", 1, true) ~= nil then
    return {sKind = "door", sStyle = "swing", nHalfW = 0.75, nHalfDepth = 0.65, nMaxY = 2.40, nHingeOffset = 0.45}
  end
  if string.find(sLow, "_door_0", 1, true) ~= nil or
    string.find(sLow, "_singledoor_", 1, true) ~= nil or
    string.find(sLow, "_olddoor", 1, true) ~= nil or
    string.sub(sLow, -5) == "_door" then
    return {sKind = "door", sStyle = "swing", nHalfW = 0.75, nHalfDepth = 0.65, nMaxY = 2.45, nHingeOffset = 0.52}
  end
  return nil
end

local IsVanillaFPIGate = function(_tWorld, _nGateId)
  local fpi = _tWorld and _tWorld.FirstPersonInteraction
  if fpi == nil or type(fpi.tEntities) ~= "table" then
    return false
  end
  for nEnt, tInfo in pairs(fpi.tEntities) do
    if type(tInfo) == "table" and tInfo.sType == "HabitatGate" and
      (tInfo.nParentEntityID == _nGateId or nEnt == _nGateId) then
      return true
    end
  end
  return false
end

local ClassifyHabitatBoundaryGate = function(_tWorld, _nEnt)
  if _tWorld == nil or _nEnt == nil then
    return nil
  end
  if Presence.IsAquariumStaffDoorEntity ~= nil and Presence.IsAquariumStaffDoorEntity(_nEnt) then
    return nil
  end
  local hb = _tWorld.habitatboundary
  if hb == nil or hb.GetBoundaryObjectFromEntity == nil then
    return nil
  end
  local bOk, bHit, oPanel, _, oProp = pcall(hb.GetBoundaryObjectFromEntity, hb, _nEnt)
  if not bOk or not bHit then
    return nil
  end
  if oProp == nil and oPanel ~= nil and oPanel.GetAllData ~= nil then
    local bP, dP = pcall(oPanel.GetAllData, oPanel)
    if bP and type(dP) == "table" then
      oProp = dP.oAttachedProp
    end
  end
  if oProp == nil then
    return nil
  end
  local nGateId = _nEnt
  local sPropName = nil
  if oProp.GetAllData ~= nil then
    local bD, dProp = pcall(oProp.GetAllData, oProp)
    if bD and type(dProp) == "table" then
      nGateId = dProp.nEntityID or nGateId
      sPropName = dProp.sPropType or dProp.sAttachablePropType or dProp.sType or dProp.sPrefabName or dProp.sName
    end
  end
  if Presence.IsAquariumStaffDoorEntity ~= nil and Presence.IsAquariumStaffDoorEntity(nGateId) then
    return nil
  end
  if IsVanillaFPIGate(_tWorld, nGateId) then
    return nil -- vanilla FirstPersonInteraction already owns this gate
  end
  if type(sPropName) ~= "string" or sPropName == "" then
    sPropName = ResolveEntityResourceName(_tWorld, nGateId) or ""
  end
  local sLow = string.lower(sPropName)
  if string.find(sLow, "aquariumentrance", 1, true) ~= nil then
    return nil
  end
  if string.find(sLow, "trackairlock", 1, true) ~= nil or string.find(sLow, "transportgate", 1, true) ~= nil then
    return {nEntityID = nGateId, sKind = "wide_gate", sStyle = "habitat_gate", sMgVar = "GateOpen",
      nHalfW = 2.50, nHalfDepth = 1.20, nMaxY = 3.80, bAllowAcrylic = false, bIsHabitatGate = true}
  elseif string.find(sLow, "glasstunnel", 1, true) ~= nil then
    return {nEntityID = nGateId, sKind = "gate", sStyle = "habitat_gate", sMgVar = "GateState",
      nHalfW = 1.50, nHalfDepth = 0.95, nMaxY = 2.85, bAllowAcrylic = true, bIsHabitatGate = true}
  elseif string.find(sLow, "guestgate", 1, true) ~= nil then
    return {nEntityID = nGateId, sKind = "gate", sStyle = "habitat_gate", sMgVar = "GateState",
      nHalfW = 1.50, nHalfDepth = 0.90, nMaxY = 2.85, bAllowAcrylic = false, bIsHabitatGate = true}
  elseif string.find(sLow, "small", 1, true) ~= nil then
    return {nEntityID = nGateId, sKind = "gate", sStyle = "habitat_gate", sMgVar = "GateState",
      nHalfW = 0.70, nHalfDepth = 0.75, nMaxY = 2.15, bAllowAcrylic = false, bIsHabitatGate = true}
  end
  return {nEntityID = nGateId, sKind = "gate", sStyle = "habitat_gate", sMgVar = "GateState",
    nHalfW = 1.15, nHalfDepth = 0.75, nMaxY = 2.65, bAllowAcrylic = false, bIsHabitatGate = true}
end

local ExtractTransformPose = function(_tr)
  if _tr == nil then
    return nil
  end
  local vPos = _tr.GetPos and _tr:GetPos() or (_tr.Pos and _tr:Pos())
  if vPos == nil then
    return nil
  end
  local x = vPos.GetX and vPos:GetX() or vPos:X()
  local y = vPos.GetY and vPos:GetY() or vPos:Y()
  local z = vPos.GetZ and vPos:GetZ() or vPos:Z()
  local nYaw, nPitch, nRoll = 0, 0, 0
  if _tr.GetOr ~= nil then
    pcall(function()
      local vYpr = _tr:GetOr():ToYawPitchRoll()
      if vYpr ~= nil then
        nYaw = vYpr.GetX and vYpr:GetX() or vYpr:X()
        nPitch = vYpr.GetY and vYpr:GetY() or vYpr:Y()
        nRoll = vYpr.GetZ and vYpr:GetZ() or vYpr:Z()
      end
    end)
  end
  local fx, fz = math.sin(nYaw), math.cos(nYaw)
  if _tr.GetF ~= nil then
    pcall(function()
      local vF = _tr:GetF()
      if vF ~= nil then
        local vx = vF.GetX and vF:GetX() or vF:X()
        local vz = vF.GetZ and vF:GetZ() or vF:Z()
        local nL = math.sqrt(vx * vx + vz * vz)
        if nL > 1e-4 then
          fx, fz = vx / nL, vz / nL
        end
      end
    end)
  end
  return x, y, z, nYaw, nPitch, nRoll, fx, fz, fz, -fx
end

local DriveHabitatGateAnim = function(_tWorld, _nGateId, _sMgVar, _bOpen)
  local attractions = _tWorld and _tWorld.attractions
  if attractions ~= nil then
    if _bOpen and attractions.RequestHabitatGateOpen ~= nil then
      pcall(attractions.RequestHabitatGateOpen, attractions, _nGateId)
    elseif not _bOpen and attractions.ReleaseHabitatGateOpenRequest ~= nil then
      pcall(attractions.ReleaseHabitatGateOpenRequest, attractions, _nGateId)
    end
  end
  local mg = _tWorld and _tWorld.motiongraph
  if mg ~= nil and mg.SetVariable ~= nil then
    local val = (_sMgVar == "GateOpen") and (_bOpen == true) or (_bOpen and "FullOpen" or "Closed")
    pcall(mg.SetVariable, mg, _nGateId, _sMgVar or "GateState", val)
    if api.entity ~= nil and api.entity.FindEntityByName ~= nil then
      for _, sChild in ipairs({"GateModel", "DoorModel", "Model"}) do
        local bC, nChild = pcall(api.entity.FindEntityByName, sChild, _nGateId)
        if bC and nChild ~= nil then
          pcall(mg.SetVariable, mg, nChild, _sMgVar or "GateState", val)
        end
      end
    end
  end
end

-- ---- facility doors (staff rooms etc.) ----------------------------------------------------------------------
-- A facility's "Door" part-swap model plays vanilla FS_Facility_Door$FullOpen / $FullClose on its hinge bone
-- through motion graph enum GateState (0 closed, 1 open; live-verified), so the frame never moves. The door has no
-- spatial entry, no physics collider and no findable name, so an entity-ID scan indexes the motion graphs that
-- report the "Gate" data stream and sit under a facility.
-- IDs climb with every park loaded in one game session (a second park started at 172324), so the first scan looks
-- for the park's lowest ID and later scans start there.
-- shortcut: full entity-ID scan (~55k ids), rerun at most every c_nFacDoorRescanS while a
-- facility is near; replace if an API from a facility to its part-swap children turns up.
local c_nFacDoorRescanS = 5.0
local c_nFacDoorHalfW = 0.55 -- closed-door collision slab half-width (doorway between the Flag_Building jambs)

local RescanFacilityDoors = function()
  local tWorld = WorldAPIs()
  local trApi, mg = tWorld and tWorld.transform, tWorld and tWorld.motiongraph
  s.nFacDoorScanAt = s.nClock or 0
  if trApi == nil or trApi.HasTransform == nil or mg == nil or mg.GetDataStreamValue == nil then
    return
  end
  local bF, nMGFeat = pcall(api.componentmanager.LookupFeatureID, "motiongraph")
  local bG, nFacFeat = pcall(api.componentmanager.LookupFeatureID, "facility")
  if not bF or not bG or nMGFeat == nil or nFacFeat == nil then
    return
  end
  local tDoors, tLocked = {}, {}
  local n = s.nFacScanFrom or 1
  local nStop = s.nFacScanFrom ~= nil and n + 150000 or 3000000
  local bFirst = true
  while n <= nStop do
    local bH, bHas = pcall(trApi.HasTransform, trApi, n)
    if bH and bHas then
      if bFirst then
        bFirst = false
        s.nFacScanFrom = n
        nStop = n + 150000
      end
      nStop = math.max(nStop, n + 50000)
      local bM, bMG = pcall(api.entity.IsFeatureProvidedByEntity, n, nMGFeat)
      if bM and bMG then
        local bV, nV = pcall(mg.GetDataStreamValue, mg, n, "GateClosed", "Gate")
        if bV and type(nV) == "number" then
          local nCur = n
          for _ = 1, 3 do
            local bP, nPar = pcall(trApi.GetParent, trApi, nCur)
            if not bP or nPar == nil or nPar == nCur then
              break
            end
            local bIs, bFac = pcall(api.entity.IsFeatureProvidedByEntity, nPar, nFacFeat)
            if bIs and bFac then
              -- Only facility parts (fac_*): habitat staff gates share this Gate motion graph but vanilla opens them.
              local sFac = string.lower(ResolveEntityResourceName(tWorld, nPar) or "")
              if string.find(sFac, "fac_", 1, true) == 1 then
                tDoors[n] = nPar
                -- Quarantine and animal trade centre doors stay shut: collision slab, but no open prompt.
                if string.find(sFac, "quarantine", 1, true) ~= nil or string.find(sFac, "tradecentre", 1, true) ~= nil then
                  tLocked[n] = true
                end
                -- AVA-11: food stall, shop and Restaurant Station staff doors stay shut too.
                if string.find(sFac, "fac_guest_", 1, true) == 1 then
                  for _, tBrand in ipairs(c_tShopBrandMatchers) do
                    tLocked[n] = tLocked[n] or string.find(sFac, tBrand.pat, 1, true) ~= nil
                  end
                  tLocked[n] = tLocked[n] or string.find(sFac, "restaurant", 1, true) ~= nil or nil
                end
              end
              break
            end
            nCur = nPar
          end
        end
      end
    end
    n = n + 1
  end
  if bFirst then
    s.nFacScanFrom = nil -- nothing found from the remembered start: search from 1 next time
  end
  s.tFacDoors = tDoors
  s.tFacDoorLocked = tLocked
end

local EnsureFacilityDoors = function(_bAllowRescan)
  if s.tFacDoors == nil or (_bAllowRescan and (s.nClock or 0) - (s.nFacDoorScanAt or -math.huge) >= c_nFacDoorRescanS) then
    RescanFacilityDoors()
  end
  return s.tFacDoors or {}
end

-- Facility doors whose world origin is within _nR (horizontal) and 1.5 m (vertical) of (x, y, z):
-- {nEntityID, gx, gy, gz, nYaw, rx, rz, d2, bLocked}. (rx, rz) runs along the doorway: the door model's own axes need not
-- match it, so it is taken square to the facility-centre -> door offset (doors sit in an outer wall), falling back to
-- the facility's right axis when the door is near the centre.
local FacilityDoorsNear = function(_x, _y, _z, _nR)
  local tOut = {}
  local trApi = WorldAPIs().transform
  for nMG, nFac in pairs(s.tFacDoors or {}) do
    local bT, tr = pcall(trApi.CalculateWorldTransform, trApi, nMG)
    local gx, gy, gz, nYaw = ExtractTransformPose(bT and tr or nil)
    local bF, trF = pcall(trApi.CalculateWorldTransform, trApi, nFac)
    local fx, _, fz, _, _, _, _, _, frx, frz = ExtractTransformPose(bF and trF or nil)
    if gx == nil or fx == nil then
      s.tFacDoors[nMG] = nil -- facility demolished
    else
      local ox, oz = gx - fx, gz - fz
      local nOff = math.sqrt(ox * ox + oz * oz)
      local rx, rz = frx, frz
      if nOff > 1.0 then
        rx, rz = oz / nOff, -ox / nOff
      end
      local d2 = (gx - _x) ^ 2 + (gz - _z) ^ 2
      if d2 <= _nR * _nR and math.abs(gy - _y) <= 1.5 then
        tOut[#tOut + 1] = {nEntityID = nMG, gx = gx, gy = gy, gz = gz, nYaw = nYaw, rx = rx, rz = rz, d2 = d2,
          bLocked = s.tFacDoorLocked ~= nil and s.tFacDoorLocked[nMG] == true}
      end
    end
  end
  return tOut
end

-- Presence collision hook: slabs across the doorway of every closed facility door near the player's feet.
-- Open/closed comes from the door's own GateOpen stream, so a door opened by anything else never stays solid.
local ClosedFacilityDoorSlabs = function(_x, _feetY, _z)
  local tSlabs = {}
  local mg = WorldAPIs().motiongraph
  for _, d in ipairs(FacilityDoorsNear(_x, _feetY, _z, 3.0)) do
    local bV, nOpen = pcall(mg.GetDataStreamValue, mg, d.nEntityID, "GateOpen", "Gate")
    local tRec = s.tOpenDoors and s.tOpenDoors[d.nEntityID]
    local bOpen = (bV and type(nOpen) == "number" and nOpen >= 0.5) or (tRec ~= nil and tRec.bOpen)
    if not bOpen then
      tSlabs[#tSlabs + 1] = {d.gx - d.rx * c_nFacDoorHalfW, d.gz - d.rz * c_nFacDoorHalfW,
        d.gx + d.rx * c_nFacDoorHalfW, d.gz + d.rz * c_nFacDoorHalfW}
    end
  end
  return tSlabs
end

local ApplySceneryDoorPose = function(_tWorld, _tRec, _nT)
  local trApi = _tWorld and _tWorld.transform
  local nEased = Smoothstep(_nT)
  if _tRec.bHiddenFallback then
    if _tWorld and _tWorld.model and _tWorld.model.SetHidden then
      pcall(_tWorld.model.SetHidden, _tWorld.model, _tRec.nEntityID, _nT > 0.05)
    end
    return
  end
  if trApi == nil or trApi.SetTransform == nil then
    _tRec.bHiddenFallback = true
    if _tWorld and _tWorld.model and _tWorld.model.SetHidden then
      pcall(_tWorld.model.SetHidden, _tWorld.model, _tRec.nEntityID, _nT > 0.05)
    end
    return
  end
  local trNew
  if _nT <= 0.001 and _tRec.origTr ~= nil then
    trNew = _tRec.origTr
  elseif _tRec.sStyle == "shutter" then
    local nLift = (_tRec.nSlideY or 2.25) * nEased
    local vNew = Vector3:new(_tRec.gx, _tRec.gy + nLift, _tRec.gz)
    if _tRec.origTr ~= nil and _tRec.origTr.WithPos ~= nil then
      trNew = _tRec.origTr:WithPos(vNew)
    else
      trNew = TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(_tRec.nYaw, _tRec.nPitch or 0, _tRec.nRoll or 0)), vNew)
    end
  else
    -- Swing around hinge edge (offset along local right axis by nHingeDir * nHingeOffset)
    local nAngle = (_tRec.nSwingSign or 1) * (math.pi * 0.5) * nEased
    local nOff = (_tRec.nHingeDir or 1) * (_tRec.nHingeOffset or 0.52)
    local hx = _tRec.gx + _tRec.rx * nOff
    local hz = _tRec.gz + _tRec.rz * nOff
    local dx0, dz0 = _tRec.gx - hx, _tRec.gz - hz
    local nCos, nSin = math.cos(nAngle), math.sin(nAngle)
    local nx = hx + dx0 * nCos + dz0 * nSin
    local nz = hz - dx0 * nSin + dz0 * nCos
    local nNewYaw = WrapAngle(_tRec.nYaw + nAngle)
    trNew = TransformQ.FromOrPos(
      Quaternion.FromYawPitchRoll(Vector3:new(nNewYaw, _tRec.nPitch or 0, _tRec.nRoll or 0)),
      Vector3:new(nx, _tRec.gy, nz))
  end
  -- trNew is a world pose but SetTransform is parent-relative, and placed parts are parented (a new part can be
  -- re-parented a few frames after it spawns, so read the parent every time).
  local bOk, nParent = pcall(trApi.GetParent, trApi, _tRec.nEntityID)
  if bOk and nParent ~= nil and nParent ~= _tRec.nEntityID then
    bOk, trNew = pcall(function()
      return trApi:CalculateWorldTransform(nParent):ToLocal(trNew)
    end)
  else
    bOk = true
  end
  bOk = bOk and pcall(trApi.SetTransform, trApi, _tRec.nEntityID, trNew)
  if not bOk then
    _tRec.bHiddenFallback = true
    if _tWorld and _tWorld.model and _tWorld.model.SetHidden then
      pcall(_tWorld.model.SetHidden, _tWorld.model, _tRec.nEntityID, _nT > 0.05)
    end
  end
end

local FindPairedDoorLeaf = function(_tWorld, _nEnt, _gx, _gy, _gz, _fx, _fz, _rx, _rz)
  local sp = _tWorld and _tWorld.spatial
  local trApi = _tWorld and _tWorld.transform
  if sp == nil or sp.SphereQuery == nil or trApi == nil or trApi.CalculateWorldTransform == nil then
    return nil
  end
  local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0)
  if nFlags == 0 then
    return nil
  end
  local bQ, tHits = pcall(sp.SphereQuery, sp, Vector3:new(_gx, _gy + 0.8, _gz), 2.1, nFlags, 0, 24)
  if not bQ or type(tHits) ~= "table" then
    return nil
  end
  local nBestSide, tBest = math.huge, nil
  for _, nOther in ipairs(tHits) do
    if nOther ~= _nEnt then
      local sName = ResolveEntityResourceName(_tWorld, nOther)
      local tInfo = ClassifySceneryDoor(sName)
      if tInfo ~= nil and tInfo.sStyle == "swing" then
        local bTr, tr = pcall(trApi.CalculateWorldTransform, trApi, nOther)
        if bTr and tr ~= nil then
          local ox, oy, oz, oYaw, oPitch, oRoll, ofx, ofz, orx, orz = ExtractTransformPose(tr)
          if ox ~= nil and math.abs(oy - _gy) <= 0.45 then
            local dx, dz = ox - _gx, oz - _gz
            local nDepth = math.abs(dx * _fx + dz * _fz)
            local nSide = dx * _rx + dz * _rz
            local nAbsSide = math.abs(nSide)
            local nFaceDot = math.abs(_fx * ofx + _fz * ofz)
            if nDepth <= 0.45 and nAbsSide >= 0.55 and nAbsSide <= 1.85 and nFaceDot >= 0.80 and nAbsSide < nBestSide then
              nBestSide = nAbsSide
              tBest = {
                nEntityID = nOther, origTr = tr, tInfo = tInfo,
                gx = ox, gy = oy, gz = oz, nYaw = oYaw, nPitch = oPitch, nRoll = oRoll,
                fx = ofx, fz = ofz, rx = orx, rz = orz, nSideOffset = nSide,
              }
            end
          end
        end
      end
    end
  end
  return tBest
end

local RegisterDoorPortal = function(_tRec, _tPair)
  if Presence.SetOpenPortal == nil then
    return
  end
  local sKey = "door_" .. tostring(_tRec.nEntityID)
  if not _tRec.bOpen then
    Presence.SetOpenPortal(sKey, nil)
    return
  end
  if _tPair ~= nil then
    local mx = (_tRec.gx + _tPair.gx) * 0.5
    local my = math.min(_tRec.gy, _tPair.gy)
    local mz = (_tRec.gz + _tPair.gz) * 0.5
    local nSpan = math.sqrt((_tPair.gx - _tRec.gx) ^ 2 + (_tPair.gz - _tRec.gz) ^ 2)
    Presence.SetOpenPortal(sKey, {
      nId = _tRec.nEntityID,
      gx = mx, gy = my, gz = mz,
      fx = _tRec.fx, fz = _tRec.fz,
      rx = _tRec.rx, rz = _tRec.rz,
      nHalfW = math.max(1.35, nSpan * 0.5 + 0.65),
      nHalfDepth = math.max(_tRec.nHalfDepth or 0.75, 0.80),
      nMinY = -0.35,
      nMaxY = math.max(_tRec.nMaxY or 2.55, 2.60),
      bAllowAcrylic = _tRec.bAllowAcrylic == true,
    })
  else
    Presence.SetOpenPortal(sKey, {
      nId = _tRec.nEntityID,
      gx = _tRec.gx, gy = _tRec.gy, gz = _tRec.gz,
      fx = _tRec.fx, fz = _tRec.fz,
      rx = _tRec.rx, rz = _tRec.rz,
      nHalfW = _tRec.nHalfW or 0.75,
      nHalfDepth = _tRec.nHalfDepth or 0.70,
      nMinY = -0.35,
      nMaxY = _tRec.nMaxY or 2.50,
      bAllowAcrylic = _tRec.bAllowAcrylic == true,
    })
  end
end

local SetDoorOpenState = function(_tTarget, _bOpen, _bRemote)
  if type(_tTarget) ~= "table" or _tTarget.nEntityID == nil then
    return false
  end
  local nEnt = _tTarget.nEntityID
  if Presence.IsAquariumStaffDoorEntity ~= nil and Presence.IsAquariumStaffDoorEntity(nEnt) then
    return false
  end
  local tWorld = WorldAPIs()
  local trApi = tWorld and tWorld.transform
  s.tOpenDoors = s.tOpenDoors or {}
  local tRec = s.tOpenDoors[nEnt]
  if tRec == nil then
    local origTr = trApi ~= nil and trApi.CalculateWorldTransform ~= nil and trApi:CalculateWorldTransform(nEnt) or nil
    local gx, gy, gz, nYaw, nPitch, nRoll, fx, fz, rx, rz = ExtractTransformPose(origTr)
    if gx == nil then
      gx, gy, gz = _tTarget.x or 0, _tTarget.y or 0, _tTarget.z or 0
      nYaw, nPitch, nRoll = _tTarget.yaw or 0, 0, 0
      fx, fz = math.sin(nYaw), math.cos(nYaw)
      rx, rz = fz, -fx
    end
    tRec = {
      nEntityID = nEnt,
      sKind = _tTarget.kind or "door",
      sStyle = _tTarget.sStyle or "swing",
      sMgVar = _tTarget.sMgVar,
      bIsHabitatGate = _tTarget.bIsHabitatGate == true,
      bMotionGraphDoor = _tTarget.sStyle == "facility",
      bAllowAcrylic = _tTarget.bAllowAcrylic == true,
      nHalfW = _tTarget.nHalfW or 0.75,
      nHalfDepth = _tTarget.nHalfDepth or 0.70,
      nMaxY = _tTarget.nMaxY or 2.50,
      nHingeOffset = _tTarget.nHingeOffset or 0.52,
      nHingeDir = 1,
      nSlideY = _tTarget.nSlideY or 2.25,
      origTr = origTr,
      gx = gx, gy = gy, gz = gz,
      nYaw = nYaw, nPitch = nPitch, nRoll = nRoll,
      fx = fx, fz = fz, rx = rx, rz = rz,
      bOpen = false,
      nProgress = 0,
      nTarget = 0,
      nSwingSign = 1,
    }
    s.tOpenDoors[nEnt] = tRec
  end

  local bNextOpen = (_bOpen == true)
  tRec.bOpen = bNextOpen
  tRec.nTarget = bNextOpen and 1.0 or 0.0

  if tRec.bMotionGraphDoor then
    local mg = tWorld and tWorld.motiongraph
    if mg ~= nil and mg.SetVariable ~= nil then
      pcall(mg.SetVariable, mg, nEnt, "GateState", bNextOpen and 1 or 0)
    end
    if bNextOpen then
      -- A default facility shell's wall collider has no hole behind its door (custom shells do).
      for _, d in ipairs(FacilityDoorsNear(tRec.gx, tRec.gy, tRec.gz, 0.5)) do
        if d.nEntityID == nEnt then
          tRec.rx, tRec.rz, tRec.fx, tRec.fz = d.rx, d.rz, -d.rz, d.rx
          tRec.nHalfW = c_nFacDoorHalfW
          RegisterDoorPortal(tRec, nil)
        end
      end
    else
      RegisterDoorPortal(tRec, nil)
      s.tOpenDoors[nEnt] = nil
    end
  elseif tRec.bIsHabitatGate then
    DriveHabitatGateAnim(tWorld, nEnt, tRec.sMgVar, bNextOpen)
    RegisterDoorPortal(tRec, nil)
    if not bNextOpen then
      s.tOpenDoors[nEnt] = nil
    end
  else
    -- Swing away from the player when opening a swinging scenery door
    if bNextOpen and tRec.sStyle == "swing" then
      local px, _, pz = CurrentPlayerPose()
      local nSideDot = (px ~= nil) and ((px - tRec.gx) * tRec.fx + (pz - tRec.gz) * tRec.fz) or 1
      local nAwaySign = nSideDot >= 0 and -1 or 1
      -- Detect paired second leaf in a double doorway and swing both leaves outward away from player!
      local tPair = nil
      if tRec.nPairedId ~= nil and s.tOpenDoors[tRec.nPairedId] ~= nil then
        tPair = s.tOpenDoors[tRec.nPairedId]
      else
        local tFound = FindPairedDoorLeaf(tWorld, nEnt, tRec.gx, tRec.gy, tRec.gz, tRec.fx, tRec.fz, tRec.rx, tRec.rz)
        if tFound ~= nil then
          tPair = s.tOpenDoors[tFound.nEntityID] or {
            nEntityID = tFound.nEntityID,
            sKind = "door",
            sStyle = "swing",
            nHalfW = tFound.tInfo.nHalfW or 0.75,
            nHalfDepth = tFound.tInfo.nHalfDepth or 0.70,
            nMaxY = tFound.tInfo.nMaxY or 2.50,
            nHingeOffset = tFound.tInfo.nHingeOffset or 0.52,
            origTr = tFound.origTr,
            gx = tFound.gx, gy = tFound.gy, gz = tFound.gz,
            nYaw = tFound.nYaw, nPitch = tFound.nPitch, nRoll = tFound.nRoll,
            fx = tFound.fx, fz = tFound.fz, rx = tFound.rx, rz = tFound.rz,
            bOpen = false, nProgress = 0, nTarget = 0,
            nPairedId = nEnt,
          }
          s.tOpenDoors[tFound.nEntityID] = tPair
          tRec.nPairedId = tFound.nEntityID
          -- Place each leaf's hinge on its OUTER edge (away from the partner leaf)
          local nRelSide = (tFound.gx - tRec.gx) * tRec.rx + (tFound.gz - tRec.gz) * tRec.rz
          tRec.nHingeDir = nRelSide >= 0 and -1 or 1
          local nPairRel = (tRec.gx - tPair.gx) * tPair.rx + (tRec.gz - tPair.gz) * tPair.rz
          tPair.nHingeDir = nPairRel >= 0 and -1 or 1
        end
      end
      if tPair ~= nil then
        tRec.nSwingSign = nAwaySign * tRec.nHingeDir
        tPair.bOpen = true
        tPair.nTarget = 1.0
        local nPairDot = (px ~= nil) and ((px - tPair.gx) * tPair.fx + (pz - tPair.gz) * tPair.fz) or 1
        local nPairAway = nPairDot >= 0 and -1 or 1
        tPair.nSwingSign = nPairAway * (tPair.nHingeDir or -1)
        RegisterDoorPortal(tRec, tPair)
      else
        tRec.nHingeDir = 1
        tRec.nSwingSign = nAwaySign
        RegisterDoorPortal(tRec, nil)
      end
    else
      -- Closing (or shutter): also close paired leaf if any
      if tRec.nPairedId ~= nil and s.tOpenDoors[tRec.nPairedId] ~= nil then
        local tPair = s.tOpenDoors[tRec.nPairedId]
        tPair.bOpen = bNextOpen
        tPair.nTarget = bNextOpen and 1.0 or 0.0
        if Presence.SetOpenPortal ~= nil then
          Presence.SetOpenPortal("door_" .. tostring(tPair.nEntityID), nil)
        end
      end
      RegisterDoorPortal(tRec, nil)
    end
  end

  if not _bRemote then
    local sWireKind = tRec.bMotionGraphDoor and "facility_door" or tRec.bIsHabitatGate and (tRec.sKind == "wide_gate" and "wide_gate" or "gate") or
      (tRec.sStyle == "shutter" and "shutter" or "scenery_door")
    SendAction({
      op = "door",
      open = bNextOpen,
      kind = sWireKind,
      x = Cm(tRec.gx),
      y = Cm(tRec.gy),
      z = Cm(tRec.gz),
    })
    Log((bNextOpen and "opened " or "closed ") .. sWireKind .. " (id=" .. tostring(nEnt) .. ")")
  end
  return true
end

-- Facility doors near (x, y, z) after a fresh index scan (autotest fac_door_*): {nEntityID, gx, gy, gz, rx, rz, d2}.
Actions.FacilityDoorsNear = function(_x, _y, _z, _nR)
  RescanFacilityDoors()
  return FacilityDoorsNear(_x, _y, _z, _nR)
end

-- Read-only: the animated door record for an entity (autotest door_open_pose / door_close_pose).
Actions.GetDoorRecord = function(_nEnt)
  return s.tOpenDoors and s.tOpenDoors[_nEnt]
end

ToggleDoor = function(_tTarget, _bRemote)
  if type(_tTarget) ~= "table" or _tTarget.nEntityID == nil then
    return false
  end
  local tExisting = s.tOpenDoors and s.tOpenDoors[_tTarget.nEntityID]
  local bNextOpen = not (tExisting ~= nil and tExisting.bOpen == true)
  return SetDoorOpenState(_tTarget, bNextOpen, _bRemote)
end

local StepAnimatedDoors = function(_nDt)
  if type(s.tOpenDoors) ~= "table" or next(s.tOpenDoors) == nil then
    return
  end
  local nDt = type(_nDt) == "number" and _nDt > 0 and _nDt or (1 / 60)
  local tWorld = WorldAPIs()
  local tRemove = nil
  for nEnt, tRec in pairs(s.tOpenDoors) do
    if not tRec.bIsHabitatGate and not tRec.bMotionGraphDoor then
      local nTarget = tRec.nTarget or 0
      local nCur = tRec.nProgress or 0
      if math.abs(nTarget - nCur) > 1e-4 then
        local nStep = nDt / c_nDoorAnimDur
        if nTarget > nCur then
          nCur = math.min(nTarget, nCur + nStep)
        else
          nCur = math.max(nTarget, nCur - nStep)
        end
        tRec.nProgress = nCur
        ApplySceneryDoorPose(tWorld, tRec, nCur)
      end
      if not tRec.bOpen and (tRec.nProgress or 0) <= 1e-4 then
        tRemove = tRemove or {}
        table.insert(tRemove, nEnt)
      end
    elseif tRec.bMotionGraphDoor and tWorld ~= nil and tWorld.transform ~= nil and tWorld.transform.HasTransform ~= nil then
      local bH, bHas = pcall(tWorld.transform.HasTransform, tWorld.transform, nEnt)
      if bH and not bHas then -- facility demolished with its door open: drop the doorway portal
        tRemove = tRemove or {}
        table.insert(tRemove, nEnt)
      end
    end
  end
  if tRemove ~= nil then
    for _, nEnt in ipairs(tRemove) do
      if Presence.SetOpenPortal ~= nil then
        Presence.SetOpenPortal("door_" .. tostring(nEnt), nil)
      end
      s.tOpenDoors[nEnt] = nil
    end
  end
end

local RestoreAllDoors = function()
  if type(s.tOpenDoors) ~= "table" then
    return
  end
  local tWorld = WorldAPIs()
  for nEnt, tRec in pairs(s.tOpenDoors) do
    if tRec.bMotionGraphDoor then
      local mg = tWorld and tWorld.motiongraph
      if mg ~= nil and mg.SetVariable ~= nil then
        pcall(mg.SetVariable, mg, nEnt, "GateState", 0)
      end
    elseif tRec.bIsHabitatGate then
      DriveHabitatGateAnim(tWorld, nEnt, tRec.sMgVar, false)
    else
      tRec.bOpen = false
      tRec.nProgress = 0
      tRec.nTarget = 0
      ApplySceneryDoorPose(tWorld, tRec, 0)
    end
    if Presence.SetOpenPortal ~= nil then
      Presence.SetOpenPortal("door_" .. tostring(nEnt), nil)
    end
  end
  s.tOpenDoors = {}
end

-- Returns true if a CLOSED interactive modular scenery door sits at (x, y, z) so wall cutouts stay solid until opened.
local HasClosedDoorAt = function(_x, _y, _z)
  if not c_bSceneryDoorsEnabled then
    return false
  end
  local bOk, bClosed = pcall(function()
    local tWorld = WorldAPIs()
    local sp = tWorld and tWorld.spatial
    local trApi = tWorld and tWorld.transform
    if sp == nil or sp.SphereQuery == nil or trApi == nil or trApi.CalculateWorldTransform == nil then
      return false
    end
    local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0)
    if nFlags == 0 then
      return false
    end
    local tHits = sp:SphereQuery(Vector3:new(_x, _y + 0.8, _z), 1.15, nFlags, 0, 16)
    if type(tHits) ~= "table" then
      return false
    end
    for _, nEnt in ipairs(tHits) do
      local sName = ResolveEntityResourceName(tWorld, nEnt)
      if ClassifySceneryDoor(sName) ~= nil then
        local tRec = s.tOpenDoors and s.tOpenDoors[nEnt]
        if tRec == nil or not tRec.bOpen then
          local tr = trApi:CalculateWorldTransform(nEnt)
          local vPos = tr and (tr.GetPos and tr:GetPos() or tr:Pos())
          if vPos ~= nil then
            local dx = (vPos.GetX and vPos:GetX() or vPos:X()) - _x
            local dz = (vPos.GetZ and vPos:GetZ() or vPos:Z()) - _z
            if dx * dx + dz * dz <= 1.05 * 1.05 then
              return true
            end
          end
        end
      end
    end
    return false
  end)
  return bOk and bClosed == true
end

-- Returns horizontal squared distance from player feet (px, pz) to an object center (non-seat interactions).
local NearestInteractionDistSq = function(_ex, _ez, _px, _pz)
  local dx0, dz0 = _ex - _px, _ez - _pz
  return dx0 * dx0 + dz0 * dz0
end

local ScanNearbyInteraction = function()
  if s.tActiveSeat ~= nil then
    return nil
  end
  local px, py, pz, nCamYaw = CurrentPlayerPose()
  local tWorld = WorldAPIs()
  if px == nil then
    return nil
  end
  local camFx, camFz = math.sin(nCamYaw or 0), math.cos(nCamYaw or 0)

  if tWorld.spatial == nil or tWorld.spatial.SphereQuery == nil then
    return nil
  end
  -- Benches, chairs, bins, and donation boxes placed on paths live under Flag_PathExtra;
  -- shops/restrooms/ATMs under Flag_Facility; custom chairs/benches/doors under Flag_Scenery / Flag_NonStaticScenery;
  -- guest gates, wide transport gates, and glass tunnel gates under Flag_HabitatBoundary.
  local nFlags = (tWorld.spatial.Flag_Scenery or 0) | (tWorld.spatial.Flag_PathExtra or 0) |
    (tWorld.spatial.Flag_Facility or 0) | (tWorld.spatial.Flag_NonStaticScenery or 0) |
    (tWorld.spatial.Flag_HabitatBoundary or 0)
  local bOk, tHits = pcall(tWorld.spatial.SphereQuery, tWorld.spatial, Vector3:new(px, py + 0.8, pz),
    c_nScanRadiusM, nFlags, 0, 64)
  if not bOk or type(tHits) ~= "table" then
    return nil
  end
  local nBestD2 = math.huge
  local tBest = nil
  local tSeenEnt = {}
  local tNpcs = nil
  local sAvatarGroup = OwnAvatarGroup()
  for _, nEnt in ipairs(tHits) do
    local sName, nRootEnt, nPartID = ResolveEntityResourceName(tWorld, nEnt)
    local tDoorInfo = ClassifySceneryDoor(sName)
    local tGateInfo = tDoorInfo == nil and ClassifyHabitatBoundaryGate(tWorld, nEnt) or nil
    local sKind, sGrant = nil, nil
    local nTargetId = nRootEnt or nEnt
    if tDoorInfo ~= nil then
      sKind = c_bSceneryDoorsEnabled and tDoorInfo.sKind or nil
      nTargetId = nEnt
    elseif tGateInfo ~= nil then
      sKind = tGateInfo.sKind
      nTargetId = tGateInfo.nEntityID or nEnt
    else
      sKind, sGrant = ClassifyResourceName(sName)
      if sKind == "bin" and s.sActiveProp == nil then
        sKind = nil -- only prompt trash bin when holding an item
      end
      if sKind ~= nil and c_tInteractions[sKind].noPrompt then
        sKind = nil -- AVA-12: donation bins and info boards show no popup
      end
    end
    if sKind ~= nil and not tSeenEnt[nTargetId] then
      tSeenEnt[nTargetId] = true
      local bTr, tr = pcall(tWorld.transform.CalculateWorldTransform, tWorld.transform, nTargetId)
      if bTr and tr ~= nil then
        local vPos = tr.GetPos and tr:GetPos() or tr:Pos()
        local ex, ey, ez = vPos:GetX(), vPos:GetY(), vPos:GetZ()
        local tInt0 = c_tInteractions[sKind]
        local bIsSeat = tInt0 ~= nil and tInt0.seat == true
        local nMaxDY = (sKind == "wide_gate" or bIsSeat) and 2.6 or 1.4
        if math.abs(ey - py) <= nMaxDY then
          local nYaw = 0
          pcall(function()
            local vYpr = tr:GetOr():ToYawPitchRoll()
            nYaw = vYpr:GetX()
          end)
          local d2, fxTarget, fzTarget, tFreeSlot = nil, ex, ez, nil
          if bIsSeat then
            if tNpcs == nil then
              tNpcs = Seats.CollectNearbyNpcs(tWorld, px, py, pz, 14.0, false)
            end
            local sResolvedKind = nil
            tFreeSlot, sResolvedKind = Seats.PickBestFreeSeat(tWorld, nTargetId, sKind, sName, nPartID,
              ex, ey, ez, nYaw, px, py, pz, sAvatarGroup, s.tFriends, tNpcs)
            if tFreeSlot ~= nil then
              if sResolvedKind ~= nil and c_tInteractions[sResolvedKind] ~= nil and c_tInteractions[sResolvedKind].seat then
                sKind = sResolvedKind
              end
              d2 = tFreeSlot.d2
              fxTarget, fzTarget = tFreeSlot.seatX, tFreeSlot.seatZ
            end
          else
            d2 = NearestInteractionDistSq(ex, ez, px, pz)
          end
          local nMaxR = c_tInteractionRange[sKind] or 1.65
          if d2 ~= nil and d2 <= nMaxR * nMaxR then
            -- Only show popup when close right beside the object/seat (<= 0.95 m) or roughly in front of the camera.
            local cdx, cdz = fxTarget - px, fzTarget - pz
            local nCenterDist = math.sqrt(cdx * cdx + cdz * cdz)
            local nCloseR = (sKind == "wide_gate") and 1.8 or 0.95
            local bFacing = nCenterDist <= nCloseR or ((cdx * camFx + cdz * camFz) / nCenterDist) >= -0.05
            if bFacing and d2 < nBestD2 then
              nBestD2 = d2
              local tInt = c_tInteractions[sKind]
              local sLabel = tInt.label
              local tMeta = tDoorInfo or tGateInfo
              if tMeta ~= nil then
                local bIsOpen = s.tOpenDoors ~= nil and s.tOpenDoors[nTargetId] ~= nil and s.tOpenDoors[nTargetId].bOpen == true
                if tMeta.bIsHabitatGate then
                  sLabel = bIsOpen and "Close Gate" or "Open Gate"
                else
                  sLabel = bIsOpen and "Close Door" or "Open Door"
                end
              elseif sKind == "bin" and s.sActiveProp ~= nil and c_tProps[s.sActiveProp] ~= nil then
                sLabel = "Toss " .. c_tProps[s.sActiveProp].label
              elseif (sKind == "shop" or sKind == "vending") then
                local tGP = c_tProps[sGrant or tInt.grantProp]
                if tGP ~= nil then
                  sLabel = (sKind == "vending" and "Get " or "Grab ") .. tGP.label
                end
              end
              tBest = {
                kind = sKind,
                label = sLabel,
                nEntityID = nTargetId,
                sResName = sName,
                nPartID = nPartID,
                tSeat = tFreeSlot,
                x = ex, y = ey, z = ez, yaw = nYaw,
                grantProp = sGrant,
                sStyle = tMeta and tMeta.sStyle or nil,
                sMgVar = tMeta and tMeta.sMgVar or nil,
                bIsHabitatGate = tMeta and tMeta.bIsHabitatGate == true or false,
                bAllowAcrylic = tMeta and tMeta.bAllowAcrylic == true or false,
                nHalfW = tMeta and tMeta.nHalfW or nil,
                nHalfDepth = tMeta and tMeta.nHalfDepth or nil,
                nMaxY = tMeta and tMeta.nMaxY or nil,
                nHingeOffset = tMeta and tMeta.nHingeOffset or nil,
                nSlideY = tMeta and tMeta.nSlideY or nil,
              }
            end
          end
        end
      end
    end
  end
  -- Facility doors (no spatial entry of their own): index them once a facility is near, then compete on distance.
  local sp = tWorld.spatial
  local bFacOk, tFacHits = pcall(sp.SphereQuery, sp, Vector3:new(px, py + 0.8, pz), 8.0, sp.Flag_Facility or 0, 0, 1)
  if bFacOk and type(tFacHits) == "table" and #tFacHits > 0 then
    EnsureFacilityDoors(true)
    local nMaxR = c_tInteractionRange.door or 2.05
    for _, d in ipairs(FacilityDoorsNear(px, py, pz, nMaxR)) do
      local cdx, cdz = d.gx - px, d.gz - pz
      local nCenterDist = math.sqrt(d.d2)
      local bFacing = nCenterDist <= 0.95 or ((cdx * camFx + cdz * camFz) / nCenterDist) >= -0.05
      if bFacing and not d.bLocked and d.d2 < nBestD2 then
        nBestD2 = d.d2
        local tRec = s.tOpenDoors and s.tOpenDoors[d.nEntityID]
        tBest = {
          kind = "door",
          label = (tRec ~= nil and tRec.bOpen) and "Close Door" or "Open Door",
          nEntityID = d.nEntityID,
          x = d.gx, y = d.gy, z = d.gz, yaw = d.nYaw,
          sStyle = "facility",
          nHalfW = c_nFacDoorHalfW,
        }
      end
    end
  end
  return tBest
end

-- Detects nearby exhibit / aquarium / aviary ONLY when the player has stood idle beside it (never highlights or prompts).
local ScanNearbyViewingKind = function()
  local tPose = Presence.GetOwnPose()
  local tWorld = WorldAPIs()
  local px, py, pz
  if tPose ~= nil then
    px, py, pz = tPose.x, tPose.y, tPose.z
  elseif tWorld.CameraModeManager ~= nil then
    local vPos = tWorld.CameraModeManager:GetPosYPRZoom()
    if vPos ~= nil then
      px, py, pz = vPos:GetX(), vPos:GetY() - 1.55, vPos:GetZ()
    end
  end
  if px == nil or tWorld.spatial == nil or tWorld.spatial.SphereQuery == nil then
    return nil
  end
  local nFlags = (tWorld.spatial.Flag_Exhibit or 0) | (tWorld.spatial.Flag_HabitatBoundary or 0) |
    (tWorld.spatial.Flag_Scenery or 0)
  local bOk, tHits = pcall(tWorld.spatial.SphereQuery, tWorld.spatial, Vector3:new(px, py + 0.8, pz),
    c_nExhibitScanRadiusM, nFlags, 0, 32)
  if not bOk or type(tHits) ~= "table" then
    return nil
  end
  for _, nEnt in ipairs(tHits) do
    local sName = ResolveEntityResourceName(tWorld, nEnt)
    if type(sName) == "string" and sName ~= "" then
      local sLow = string.lower(sName)
      for _, tM in ipairs(c_tViewingMatchers) do
        if string.find(sLow, tM.pat, 1, true) ~= nil then
          return tM.kind
        end
      end
    end
  end
  return nil
end

local ClearExhibitIdle = function(_bNoSend, _nBlendOut)
  if s.sExhibitIdleKind == nil then
    return
  end
  s.sExhibitIdleKind = nil
  local tBody = Presence.GetOwnBody()
  if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
    Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar, _nBlendOut or c_nExhibitBlendOut)
  end
  if not _bNoSend then
    SendAction({op = "clear"})
  end
end

-- Called both from UpdateHoverTooltip and from our wrapped FirstPersonInteraction._UpdateTooltip so vanilla
-- never erases our [E] Sit / world-interaction tooltip on the next frame.
local RenderHoverTooltip = function(_uiHUD)
  if CurrentUIMode() ~= "WalkingCamera" then
    return false
  end
  local tTarget = s.tHovered
  if s.tActiveSeat ~= nil then
    if s.tActiveSeat.phase == "seated" then
      tTarget = {label = "Stand Up", x = s.tActiveSeat.seatX or s.tActiveSeat.x,
        y = s.tActiveSeat.seatY or s.tActiveSeat.y, z = s.tActiveSeat.seatZ or s.tActiveSeat.z}
    else
      -- Hide tooltip cleanly while walking up, sitting down, or standing up.
      tTarget = nil
    end
  end
  if tTarget == nil or s.bWheelOpen then
    return false
  end
  local bShown = false
  pcall(function()
    local tWorld = WorldAPIs()
    local hud = GetTooltipHUD(_uiHUD)
    if hud == nil or hud.ShowHelperTooltip == nil or tWorld.camera == nil then
      return
    end
    local nCam = tWorld.camera:GetMainCameraID()
    local vUV = tWorld.camera:GetTopDownScreenUVFromWorldPosition(nCam,
      Vector3:new(tTarget.x, tTarget.y + 0.85, tTarget.z))
    if vUV ~= nil then
      local ux = vUV.GetX and vUV:GetX() or vUV:X()
      local uy = vUV.GetY and vUV:GetY() or vUV:Y()
      if ux >= 0.02 and ux <= 0.98 and uy >= 0.02 and uy <= 0.98 then
        hud:ShowHelperTooltip({
          value = "[STRING_LITERAL:Value=|" .. tTarget.label .. "|]",
          inputName = "GameCamera_EnterVehicle",
          type = "LocString",
          posX = ux,
          posY = uy,
          noAutoHide = true,
          followMouse = false,
        })
        s.bTooltipShown = true
        bShown = true
      end
    end
  end)
  return bShown
end

local UpdateHoverTooltip = function(_tTarget)
  local bSeatedPrompt = s.tActiveSeat ~= nil and s.tActiveSeat.phase == "seated"
  if _tTarget == nil and not bSeatedPrompt then
    ClearHoverVisuals()
    return
  end
  -- Never overwrite a vanilla FirstPersonInteraction target (buggy / habitat gate).
  local bVanillaActive = false
  pcall(function()
    local fpi = WorldAPIs().FirstPersonInteraction
    local tSel = fpi and fpi:GetSelection()
    bVanillaActive = type(tSel) == "table" and tSel.nEntityID ~= nil
  end)
  if bVanillaActive then
    ClearHoverVisuals()
    return
  end
  RenderHoverTooltip(nil)
  pcall(function()
    local tWorld = WorldAPIs()
    local nTargetId = _tTarget and _tTarget.nEntityID or nil
    if nTargetId ~= s.nHighlightId then
      local EditorConfig = require("Editors.Shared.EditorConfig")
      if s.nHighlightId ~= nil then
        tWorld.model:SetHighlighted(s.nHighlightId, EditorConfig.HighlightChannel_Custom, false)
      end
      s.nHighlightId = nTargetId
      if s.nHighlightId ~= nil then
        EditorConfig.SetChannelHighlightSettings(EditorConfig.HighlightChannel_Custom, EditorConfig.Highlight_Hover)
        tWorld.model:SetHighlighted(s.nHighlightId, EditorConfig.HighlightChannel_Custom, true)
      end
    end
  end)
end

-- ---- emote wheel UI state & prompt bar -----------------------------------------------------------
Actions.SetWheelOpen = function(_bOpen)
  local bNext = _bOpen == true
  if s.bWheelOpen ~= bNext then
    s.bWheelOpen = bNext
    s.bWheelDirty = true
    if not bNext then
      -- Hold a short grace period so the click/right-click that closed the wheel never leaks into WalkingCameraUIMode.
      s.nWheelBlockUntil = (s.nClock or 0) + 0.20
    end
    Log("emote wheel " .. (bNext and "opened" or "closed"))
  end
end

Actions.IsWheelOpen = function()
  return s.bWheelOpen == true
end

Actions.IsWheelBlockingInput = function()
  return s.bWheelOpen == true or (s.nClock or 0) < (s.nWheelBlockUntil or 0)
end

Actions.SetWheelPage = function(_nPage)
  local nP = tonumber(_nPage)
  local nMaxPage = c_bPropsEnabled and 3 or 2
  if nP ~= nil and nP >= 1 and nP <= nMaxPage then
    s.nWheelPage = math.floor(nP)
    s.bWheelDirty = true
  end
end

Actions.GetWheelState = function()
  return {
    open = s.bWheelOpen,
    page = s.nWheelPage,
    activeProp = s.sActiveProp,
    activeEmote = s.sActiveLoopEmote,
    seated = s.tActiveSeat ~= nil,
  }
end

Actions.ConsumeWheelDirty = function()
  local bD = s.bWheelDirty
  s.bWheelDirty = false
  return bD
end

local AddEmotePrompt = function()
  local GameDatabase = require("Database.GameDatabase")
  local tEmpty = GameDatabase.GetButtonPromptData("Empty")
  local tWalking = type(tEmpty) == "table" and tEmpty.WalkingCamera
  if type(tWalking) ~= "table" then
    return false
  end
  for _, sList in ipairs({"tMouse", "tGamepad"}) do
    local tList = tWalking[sList]
    if tList ~= nil then
      local bHas = false
      for _, tEntry in ipairs(tList) do
        if tEntry.sLogicalControl == c_tEmotePrompt.sLogicalControl then
          bHas = true
        end
      end
      if not bHas then
        local tEntry = {}
        for k, v in pairs(c_tEmotePrompt) do
          tEntry[k] = v
        end
        table.insert(tList, math.max(1, #tList), tEntry)
      end
    end
  end
  return true
end

-- ---- remote friend action application (trust boundary: whitelists only!) -------------------------
local ApplyFriendAction = function(_tData, _nSlot)
  local tBody = Presence.GetFriendBody(_nSlot)
  local tFriend = GetFriend(_nSlot)
  local sOp = _tData.op
  if sOp == "prop" then
    if not c_bPropsEnabled then
      return
    end
    local sId = _tData.id
    if sId == "prop_clear" then
      tFriend.sProp = nil
      if tBody ~= nil and tBody.tAnim ~= nil then
        Avatar.DetachProp(tBody.tAnim, tBody.nAvatar, _tData.toss == true)
      end
    elseif c_tProps[sId] ~= nil then
      tFriend.sProp = sId
      if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
        AttachPropWithClip(tBody.tAnim, tBody.nAvatar, c_tProps[sId])
      end
    end
  elseif sOp == "emote" then
    local tE = c_tEmotes[_tData.id]
    if tE == nil then
      return
    end
    tFriend.tSeat = nil
    Presence.SetFriendSeatOverride(nil, _nSlot)
    if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
      local sClip = (_tData.moving == true and tE.walkClip) or tE.clip
      if tE.loop then
        Avatar.SetBaseOverride(tBody.tAnim, tBody.nAvatar, sClip, 0.22)
      else
        Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar)
        Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, sClip, c_nEmoteMaxSeconds)
      end
    end
  elseif sOp == "sit" then
    local tInt = c_tInteractions[_tData.id]
    if tInt == nil or not tInt.seat or not (IsFinite(_tData.x) and IsFinite(_tData.y) and IsFinite(_tData.z)) then
      return
    end
    local nYaw = IsFinite(_tData.yaw) and (_tData.yaw / 1000) or 0
    local bImmediate = _tData.immediate == true
    local sGroup = tBody ~= nil and tBody.tAnim ~= nil and tBody.tAnim.sGroup or "AM"
    local sx, sy, sz = _tData.x / 100, _tData.y / 100, _tData.z / 100
    tFriend.tSeat = {
      kind = _tData.id,
      phase = bImmediate and "seated" or "entering",
      nPhaseTime = 0,
      x = sx, y = sy, z = sz,
      seatX = sx, seatY = sy, seatZ = sz,
      yaw = nYaw,
      nEnterDur = SeatClipDuration(tInt.enter, sGroup, 1.80),
      nExitDur = SeatClipDuration(tInt.exit, sGroup, 1.50),
    }
    -- AVA-07: the sit clip starts standing, so the friend glides from where they stand (own side: StepOwnSeat).
    local tPose = not bImmediate and Presence.GetFriendPose ~= nil and Presence.GetFriendPose(_nSlot) or nil
    if tPose ~= nil and IsFinite(tPose.x) and IsFinite(tPose.y) and IsFinite(tPose.z) and
      (tPose.x - sx) ^ 2 + (tPose.y - sy) ^ 2 + (tPose.z - sz) ^ 2 < 9 then
      local tS = tFriend.tSeat
      tS.x, tS.y, tS.z = tPose.x, tPose.y, tPose.z
      tS.yaw = IsFinite(tPose.yaw) and tPose.yaw or nYaw
      tS.enterStartX, tS.enterStartY, tS.enterStartZ, tS.enterStartYaw, tS.seatYaw = tS.x, tS.y, tS.z, tS.yaw, nYaw
    end
    Presence.SetFriendSeatOverride(tFriend.tSeat, _nSlot)
    if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
      Avatar.CancelOneShot(tBody.tAnim, tBody.nAvatar)
      if bImmediate or tInt.enter == nil then
        local sIdle = SeatIdleClip(_tData.id, tBody.tAnim.sGroup, tFriend.sProp, 1)
        Avatar.SetBaseOverride(tBody.tAnim, tBody.nAvatar, sIdle, 0.22)
      else
        PlaySeatTransition(tBody, tInt.enter, SeatIdleClip(_tData.id, tBody.tAnim.sGroup, tFriend.sProp, 1),
          ClipDuration(tInt.enter, tBody.tAnim.sGroup, 1.80))
      end
    end
  elseif sOp == "interact" then
    if not c_bPropsEnabled and (_tData.id == "shop" or _tData.id == "vending" or _tData.id == "bin") then
      return
    end
    local tInt = c_tInteractions[_tData.id]
    if tInt ~= nil and tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
      if _tData.id == "bin" and type(_tData.clip) == "string" and c_tBinTossClips[_tData.clip] then
        Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, _tData.clip, tInt.dur or 1.10, true)
      elseif tInt.enter ~= nil then
        Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, tInt.enter, tInt.dur, _tData.id == "bin")
      end
    end
  elseif sOp == "exhibit_idle" then
    local tInt = c_tInteractions[_tData.id]
    if tInt ~= nil and tInt.idleWatch and tInt.enter ~= nil and tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
      Avatar.SetBaseOverride(tBody.tAnim, tBody.nAvatar, tInt.enter, c_nExhibitBlendIn)
    end
  elseif sOp == "door" then
    if not (IsFinite(_tData.x) and IsFinite(_tData.y) and IsFinite(_tData.z)) then
      return
    end
    local sWireKind = _tData.kind
    if sWireKind ~= "scenery_door" and sWireKind ~= "shutter" and sWireKind ~= "gate" and sWireKind ~= "wide_gate" and
      sWireKind ~= "facility_door" then
      return
    end
    if (sWireKind == "scenery_door" or sWireKind == "shutter") and not c_bSceneryDoorsEnabled then
      return
    end
    if sWireKind == "facility_door" then
      pcall(function()
        local gx, gy, gz = _tData.x / 100, _tData.y / 100, _tData.z / 100
        EnsureFacilityDoors(false)
        local tNear = FacilityDoorsNear(gx, gy, gz, 1.0)
        if #tNear == 0 then
          EnsureFacilityDoors(true) -- friend's door may be on a facility placed since the last scan
          tNear = FacilityDoorsNear(gx, gy, gz, 1.0)
        end
        table.sort(tNear, function(a, b) return a.d2 < b.d2 end)
        local d = tNear[1]
        if d ~= nil and not d.bLocked then
          SetDoorOpenState({kind = "door", sStyle = "facility", nEntityID = d.nEntityID, x = d.gx, y = d.gy, z = d.gz},
            _tData.open == true, true)
        end
      end)
      return
    end
    pcall(function()
      local tWorld = WorldAPIs()
      local sp = tWorld and tWorld.spatial
      local trApi = tWorld and tWorld.transform
      if sp == nil or sp.SphereQuery == nil or trApi == nil or trApi.CalculateWorldTransform == nil then
        return
      end
      local gx, gy, gz = _tData.x / 100, _tData.y / 100, _tData.z / 100
      local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0) | (sp.Flag_HabitatBoundary or 0)
      local tHits = sp:SphereQuery(Vector3:new(gx, gy + 0.8, gz), 2.6, nFlags, 0, 48)
      if type(tHits) ~= "table" then
        return
      end
      local nBestD2, tBest = 2.6 * 2.6, nil
      for _, nEnt in ipairs(tHits) do
        local sName = ResolveEntityResourceName(tWorld, nEnt)
        local tMeta = (sWireKind == "scenery_door" or sWireKind == "shutter") and ClassifySceneryDoor(sName) or
          ClassifyHabitatBoundaryGate(tWorld, nEnt)
        if tMeta ~= nil then
          local nId = tMeta.nEntityID or nEnt
          if not (Presence.IsAquariumStaffDoorEntity ~= nil and Presence.IsAquariumStaffDoorEntity(nId)) then
            local tr = trApi:CalculateWorldTransform(nId)
            local vPos = tr and (tr.GetPos and tr:GetPos() or tr:Pos())
            if vPos ~= nil then
              local dx, dy, dz = vPos:GetX() - gx, vPos:GetY() - gy, vPos:GetZ() - gz
              local d2 = dx * dx + dy * dy + dz * dz
              if d2 < nBestD2 then
                nBestD2 = d2
                tBest = {
                  kind = tMeta.sKind,
                  nEntityID = nId,
                  x = vPos:GetX(), y = vPos:GetY(), z = vPos:GetZ(),
                  sStyle = tMeta.sStyle,
                  sMgVar = tMeta.sMgVar,
                  bIsHabitatGate = tMeta.bIsHabitatGate == true,
                  bAllowAcrylic = tMeta.bAllowAcrylic == true,
                  nHalfW = tMeta.nHalfW,
                  nHalfDepth = tMeta.nHalfDepth,
                  nMaxY = tMeta.nMaxY,
                  nHingeOffset = tMeta.nHingeOffset,
                  nSlideY = tMeta.nSlideY,
                }
              end
            end
          end
        end
      end
      if tBest ~= nil then
        SetDoorOpenState(tBest, _tData.open == true, true)
      end
    end)
  elseif sOp == "gate" then
    if not (IsFinite(_tData.x) and IsFinite(_tData.y) and IsFinite(_tData.z)) then
      return
    end
    pcall(function()
      local tWorld = WorldAPIs()
      local attractions = tWorld.attractions
      local fpi = tWorld.FirstPersonInteraction
      if attractions == nil then
        return
      end
      local gx, gy, gz = _tData.x / 100, _tData.y / 100, _tData.z / 100
      local nBestGate, nBestD2 = nil, 4.0 * 4.0
      if fpi ~= nil and type(fpi.tEntities) == "table" and tWorld.transform ~= nil then
        for nEnt, tInfo in pairs(fpi.tEntities) do
          if type(tInfo) == "table" and tInfo.sType == "HabitatGate" then
            local nGateId = tInfo.nParentEntityID or nEnt
            local tr = tWorld.transform:CalculateWorldTransform(nGateId)
            local vPos = tr and (tr.GetPos and tr:GetPos() or tr:Pos())
            if vPos ~= nil then
              local dx, dy, dz = vPos:GetX() - gx, vPos:GetY() - gy, vPos:GetZ() - gz
              local d2 = dx * dx + dy * dy + dz * dz
              if d2 < nBestD2 then
                nBestD2 = d2
                nBestGate = nGateId
              end
            end
          end
        end
      end
      if nBestGate == nil and tWorld.facilities ~= nil and tWorld.facilities.GetAllHabitatsEntityIDs ~= nil and tWorld.transform ~= nil then
        for _, nHabEnt in pairs(tWorld.facilities:GetAllHabitatsEntityIDs() or {}) do
          local tr = tWorld.transform:CalculateWorldTransform(nHabEnt)
          local vPos = tr and (tr.GetPos and tr:GetPos() or tr:Pos())
          if vPos ~= nil then
            local dx, dy, dz = vPos:GetX() - gx, vPos:GetY() - gy, vPos:GetZ() - gz
            local d2 = dx * dx + dy * dy + dz * dz
            if d2 < nBestD2 then
              nBestD2 = d2
              nBestGate = nHabEnt
            end
          end
        end
      end
      if nBestGate ~= nil and not (Presence.IsAquariumStaffDoorEntity ~= nil and Presence.IsAquariumStaffDoorEntity(nBestGate)) then
        if _tData.open == true then
          SetFriendGate(_nSlot, tFriend, nBestGate, {x = gx, y = gy, z = gz})
        elseif tFriend.nGate == nBestGate then
          SetFriendGate(_nSlot, tFriend, nil)
        end
      end
    end)
  elseif sOp == "clear" then
    local tOld = tFriend.tSeat
    local tInt = tOld ~= nil and c_tInteractions[tOld.kind] or nil
    if tOld ~= nil and tOld.phase ~= "exiting" and tInt ~= nil and tInt.exit ~= nil and
      tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
      tOld.phase = "exiting"
      tOld.nPhaseTime = 0
      tOld.exitStartX, tOld.exitStartY, tOld.exitStartZ = tOld.x, tOld.y, tOld.z
      local ex = type(_tData.x) == "number" and _tData.x == _tData.x and (_tData.x * 0.01) or nil
      local ey = type(_tData.y) == "number" and _tData.y == _tData.y and (_tData.y * 0.01) or nil
      local ez = type(_tData.z) == "number" and _tData.z == _tData.z and (_tData.z * 0.01) or nil
      if ex ~= nil and ey ~= nil and ez ~= nil and
        ((ex - tOld.x) ^ 2 + (ey - tOld.y) ^ 2 + (ez - tOld.z) ^ 2) <= 9.0 then
        tOld.entryX, tOld.entryY, tOld.entryZ = ex, ey, ez
      else
        local nYaw = tOld.yaw or 0
        tOld.entryX = tOld.x + math.sin(nYaw) * 0.45
        tOld.entryY = tOld.y
        tOld.entryZ = tOld.z + math.cos(nYaw) * 0.45
      end
      tOld.nExitDur = SeatClipDuration(tInt.exit, tBody.tAnim.sGroup, 1.50)
      PlaySeatTransition(tBody, tInt.exit, c_sStandIdleClip, ClipDuration(tInt.exit, tBody.tAnim.sGroup, 1.50))
    else
      tFriend.tSeat = nil
      Presence.SetFriendSeatOverride(nil, _nSlot)
      if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
        Avatar.ClearBaseOverride(tBody.tAnim, tBody.nAvatar, 0.18)
      end
    end
  end
end

-- Late-join sync: whenever Presence sends our 0x12 avatar on peer connect, also transmit persistent prop/seat.
local SyncPersistentState = function()
  if c_bPropsEnabled and s.sActiveProp ~= nil then
    SendAction({op = "prop", id = s.sActiveProp})
  end
  if s.tActiveSeat ~= nil and (s.tActiveSeat.phase == "seated" or s.tActiveSeat.phase == "entering") then
    SendAction({op = "sit", id = s.tActiveSeat.kind,
      x = Cm(s.tActiveSeat.seatX or s.tActiveSeat.x),
      y = Cm(s.tActiveSeat.seatY or s.tActiveSeat.y),
      z = Cm(s.tActiveSeat.seatZ or s.tActiveSeat.z),
      yaw = math.floor((s.tActiveSeat.seatYaw or s.tActiveSeat.yaw) * 1000 + 0.5),
      immediate = s.tActiveSeat.phase == "seated"})
  end
end

local OnGoToFriendArrival = function()
  local tBody = Presence.GetOwnBody()
  if tBody ~= nil and tBody.tAnim ~= nil and tBody.nAvatar ~= nil then
    Avatar.PlayOneShot(tBody.tAnim, tBody.nAvatar, "$PickedUp_In")
  end
  SendAction({op = "interact", id = "pickedup"})
end

-- ---- module API ----------------------------------------------------------------------------------
Actions.Install = function()
  if s.bInstalled then
    return
  end
  s.bInstalled = true
  Presence.SetActionHooks(SyncPersistentState, OnGoToFriendArrival)
  if Presence.SetWheelOpenCheck ~= nil then
    Presence.SetWheelOpenCheck(Actions.IsWheelOpen, Actions.IsWheelBlockingInput)
  end
  if Presence.SetCustomTooltipProvider ~= nil then
    Presence.SetCustomTooltipProvider(RenderHoverTooltip)
  end
  if Presence.SetClosedDoorCheck ~= nil then
    Presence.SetClosedDoorCheck(HasClosedDoorAt)
  end
  if Presence.SetClosedDoorSlabs ~= nil then
    Presence.SetClosedDoorSlabs(ClosedFacilityDoorSlabs)
  end
  Log("installed")
end

Actions.Uninstall = function()
  RestoreAllDoors()
  ClearHoverVisuals()
  ClearExhibitIdle(true)
  StandUp(true, true)
  Actions.SetWheelOpen(false)
  Presence.SetActionHooks(nil, nil)
  if Presence.SetWheelOpenCheck ~= nil then
    Presence.SetWheelOpenCheck(nil, nil)
  end
  if Presence.SetCustomTooltipProvider ~= nil then
    Presence.SetCustomTooltipProvider(nil)
  end
  if Presence.SetClosedDoorCheck ~= nil then
    Presence.SetClosedDoorCheck(nil)
  end
  if Presence.SetClosedDoorSlabs ~= nil then
    Presence.SetClosedDoorSlabs(nil)
  end
  Seats.ClearCache()
  s.bInstalled = false
end

Actions.Reset = function()
  RestoreAllDoors()
  ClearHoverVisuals()
  Presence.SetSeatOverride(nil)
  Seats.ClearCache()
  s.bWheelOpen = false
  s.bWheelDirty = true
  s.nWheelBlockUntil = 0
  s.sActiveProp = nil
  s.bAutoUmbrella = false
  s.tPendingPropAction = nil
  s.sActiveLoopEmote = nil
  s.sExhibitIdleKind = nil
  s.nExhibitIdleTimer = 0
  s.tActiveSeat = nil
  s.tFriends = {}
  s.tHovered = nil
  s.bPromptAdded = false
  s.tPopFx = {}
  s.tOpenDoors = {}
  s.tFacDoors = nil -- entity ids are per park: rescan after a load
  s.nFacScanFrom = nil
end

Actions.Update = function(_nDt, _bActive)
  if not s.bInstalled then
    return
  end
  s.nClock = (s.nClock or 0) + (_nDt or 0)
  StepAnimatedDoors(_nDt)

  -- Clean up temporary balloon-pop VFX entities.
  for i = #s.tPopFx, 1, -1 do
    if s.nClock >= s.tPopFx[i].nUntil then
      pcall(api.entity.DestroyEntity, s.tPopFx[i].nId)
      table.remove(s.tPopFx, i)
    end
  end

  if not s.bPromptAdded then
    local bOk, bAdded = pcall(AddEmotePrompt)
    s.bPromptAdded = bOk and bAdded == true
  end

  local bOnFoot = CurrentUIMode() == "WalkingCamera"
  local bVehiclePass = false
  pcall(function()
    local Vehicles = require("PZ2Coop.Vehicles")
    bVehiclePass = Vehicles ~= nil and Vehicles.IsLocalPassenger ~= nil and Vehicles.IsLocalPassenger() == true
  end)
  if not bOnFoot then
    if not bVehiclePass and s.bWheelOpen then
      Actions.SetWheelOpen(false)
    end
    s.tHovered = nil
    s.tPendingPropAction = nil
    ClearHoverVisuals()
    s.nExhibitIdleTimer = 0
    ClearExhibitIdle(false)
    if s.tActiveSeat ~= nil then
      StandUp(false, true)
    end
    -- Allow passengers in seats 2..4 to open the Emote Wheel (B / L3) and equip held props while riding!
    if bVehiclePass then
      if c_bPropsEnabled then
        local tOwnPass = Presence.GetOwnBody()
        if tOwnPass ~= nil and tOwnPass.tAnim ~= nil and tOwnPass.nAvatar ~= nil and s.sActiveProp ~= nil and tOwnPass.tAnim.tProp == nil then
          local tP = c_tProps[s.sActiveProp]
          if tP ~= nil then
            AttachPropWithClip(tOwnPass.tAnim, tOwnPass.nAvatar, tP)
          end
        end
      end
      local inpPass = WorldAPIs().InputManager
      if inpPass ~= nil then
        local bKeyB, bPressedB = pcall(inpPass.GetKeyPressed, inpPass, "ToggleAlignToSuggestions")
        local bPadL3, bPressedL3 = pcall(inpPass.GetGamepadButtonDown, inpPass, "Gamepad_LeftStickPress")
        if (bKeyB and bPressedB) or (bPadL3 and bPressedL3) then
          Actions.SetWheelOpen(not s.bWheelOpen)
        end
      end
    end
    StepFriendSeat(_nDt)
    return
  end

  -- Re-attach held props once avatar entity finishes spawning asynchronously.
  local tOwn = Presence.GetOwnBody()
  if c_bPropsEnabled then
    if tOwn ~= nil and tOwn.tAnim ~= nil and tOwn.nAvatar ~= nil and s.sActiveProp ~= nil and tOwn.tAnim.tProp == nil then
      local tP = c_tProps[s.sActiveProp]
      if tP ~= nil then
        AttachPropWithClip(tOwn.tAnim, tOwn.nAvatar, tP)
      end
    end
    for nSlot, tFriend in pairs(s.tFriends) do
      local tP = tFriend.sProp ~= nil and c_tProps[tFriend.sProp] or nil
      local tFriendBody = tP ~= nil and Presence.GetFriendBody(nSlot) or nil
      if tFriendBody ~= nil and tFriendBody.tAnim ~= nil and tFriendBody.nAvatar ~= nil and tFriendBody.tAnim.tProp == nil then
        AttachPropWithClip(tFriendBody.tAnim, tFriendBody.nAvatar, tP)
      end
    end

    -- Advance timed prop grab (shop/vending) and smooth trash-bin toss release.
    StepPendingPropAction(_nDt)
  end

  -- Input checks (keys MUST exist in components.input.keyinput.lua tButtons):
  --   ToggleAlignToSuggestions = B (keyboard), Gamepad_LeftStickPress = L3 (gamepad) -> toggle Emote Wheel
  --   WASD / ToggleRotationSnap (Space) -> cancel seated/loop emotes (triggers full stand-up animation when seated)
  --   GameCamera_EnterVehicle = E -> trigger hovered world interaction / stand up
  local inp = WorldAPIs().InputManager
  local bMoved = false
  local bActionPressed = false
  if inp ~= nil then
    local bKeyB, bPressedB = pcall(inp.GetKeyPressed, inp, "ToggleAlignToSuggestions")
    local bPadL3, bPressedL3 = pcall(inp.GetGamepadButtonDown, inp, "Gamepad_LeftStickPress")
    if (bKeyB and bPressedB) or (bPadL3 and bPressedL3) then
      Actions.SetWheelOpen(not s.bWheelOpen)
    end

    if not s.bWheelOpen then
      local bOkMove, bMoveNow = pcall(function()
        return (inp.GetKeyDown and (inp:GetKeyDown("GameCamera_Forward") or inp:GetKeyDown("GameCamera_Backward") or
          inp:GetKeyDown("GameCamera_Left") or inp:GetKeyDown("GameCamera_Right"))) or
          (inp.GetKeyPressed and inp:GetKeyPressed("ToggleRotationSnap"))
      end)
      bMoved = bOkMove and bMoveNow == true
      -- Gamepad stick movement has no key to read, so a loop emote also ends on real body speed.
      if bMoved or (s.sActiveLoopEmote ~= nil and tOwn ~= nil and tOwn.tAnim ~= nil and (tOwn.tAnim.nRealSpeed or 0) >= 0.4) then
        if s.sExhibitIdleKind ~= nil then
          s.nExhibitIdleTimer = 0
          ClearExhibitIdle(false, c_nExhibitBlendOut)
        end
        if s.sActiveLoopEmote ~= nil and tOwn ~= nil and tOwn.tAnim ~= nil then
          s.sActiveLoopEmote = nil
          Avatar.ClearBaseOverride(tOwn.tAnim, tOwn.nAvatar, c_nExhibitBlendOut)
          SendAction({op = "clear"})
        end
      end

      local bOkE, bPressedE = pcall(inp.GetKeyPressed, inp, "GameCamera_EnterVehicle")
      local bVanillaSel = false
      local bClickUse = false
      pcall(function()
        local fpi = WorldAPIs().FirstPersonInteraction
        local tSel = fpi and fpi:GetSelection()
        bVanillaSel = type(tSel) == "table" and tSel.nEntityID ~= nil
        local tM = inp.GetMouseInput and inp:GetMouseInput()
        if not bVanillaSel and tM ~= nil and tM.Button == "mouseleft" and tM.Action == "click" then
          bClickUse = true
        end
      end)
      bActionPressed = (bOkE and bPressedE and not bVanillaSel) or bClickUse
      if bActionPressed and s.tActiveSeat == nil and s.tHovered ~= nil then
        Actions.TriggerInteraction(s.tHovered)
        bActionPressed = false -- consume E/click so it never doubles into StepOwnSeat on the start frame
      end
    end
  end

  -- Advance 4-phase sitting choreography (walk-up -> sit-down -> seated idle -> stand-up) for own & friend avatars.
  StepOwnSeat(_nDt, bMoved, bActionPressed)
  StepFriendSeat(_nDt)

  -- Exhibit/aquarium/aviary watching animations ONLY play after the player genuinely goes idle beside them.
  local bCanExhibitIdle = not bMoved and tOwn ~= nil and tOwn.tAnim ~= nil and tOwn.nAvatar ~= nil and
    tOwn.tAnim.sState ~= "swim" and (tOwn.tAnim.nRealSpeed or 0) < 0.30 and
    s.tActiveSeat == nil and s.sActiveLoopEmote == nil
  if bCanExhibitIdle then
    s.nExhibitIdleTimer = (s.nExhibitIdleTimer or 0) + (_nDt or 0)
    if s.sExhibitIdleKind == nil and s.nExhibitIdleTimer >= c_nExhibitIdleDelay then
      local sViewKind = ScanNearbyViewingKind()
      local tInt = sViewKind and c_tInteractions[sViewKind]
      if tInt ~= nil and tInt.idleWatch and tInt.enter ~= nil then
        s.sExhibitIdleKind = sViewKind
        Avatar.SetBaseOverride(tOwn.tAnim, tOwn.nAvatar, tInt.enter, c_nExhibitBlendIn)
        SendAction({op = "exhibit_idle", id = sViewKind})
        Log("entered idle viewing animation " .. sViewKind)
      else
        -- Re-check gently once per second if still idle without re-scanning every frame.
        s.nExhibitIdleTimer = c_nExhibitIdleDelay - 1.0
      end
    end
  else
    s.nExhibitIdleTimer = 0
    if s.sExhibitIdleKind ~= nil then
      ClearExhibitIdle(false, c_nExhibitBlendOut)
    end
  end

  -- Proximity scanner for world object interactions (refresh tooltip UV smoothly every frame while hovered).
  s.nScanTimer = (s.nScanTimer or 0) + (_nDt or 0)
  if s.nScanTimer >= c_nScanInterval then
    s.nScanTimer = 0
    s.tHovered = ScanNearbyInteraction()
  end
  UpdateHoverTooltip(s.tHovered)
end

Actions.OnPacket = function(_tMsg)
  if _tMsg.nType ~= c_nActionPacket or type(_tMsg.tData) ~= "table" or _tMsg.tData.k ~= "action" then
    return false
  end
  local bOk, sErr = pcall(ApplyFriendAction, _tMsg.tData, _tMsg.nSender or 0)
  if not bOk then
    Log("friend action error: " .. tostring(sErr))
  end
  return true
end

Actions.GetCatalog = function()
  return c_tEmotes, c_tProps, c_tInteractions
end
