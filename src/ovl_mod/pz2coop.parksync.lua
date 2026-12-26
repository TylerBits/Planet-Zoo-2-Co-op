-- Park ticket prices, opening hours and shop item prices sync (src/ovl_mod/pz2coop.parksync.lua). Same shape as OpenSync.
--   read:  park:GetParkEntranceAdultTicketPrice(), GetParkEntranceChildTicketPrice(), GetOpeningClosingProps(),
--          facilities:GetAllShopEntityIDs(), GetShopInventoryEntityID(shop), GetShopInventory(inventory)
--   write: park:SetParkEntranceAdultTicketPrice(n), SetParkEntranceChildTicketPrice(n), SetOpeningProp(minutes / 1440),
--          SetClosingProp(minutes / 1440), facilities:SetShopItemPrice(inventory, index, price)
--          (components.ui.parkentranceinfopopup.lua:151-234, editors.park.zoooverviewtab.lua:137-180,
--           components.ui.shopinfopopup.lua:814-819,1212-1247, helpers.notificationtasks.lua:224)
-- The UIs call the setters directly, so a 1 s poll compares with the last known state and sends only what changed (a
-- dragged slider sends one value a second): packet 0x30 {k = "parkset", a, c = ticket prices, o, e = opening / closing
-- minute} or {k = "shopprice", x, y, z (cm), s = first item, p = {price of every item}}. A shop is found by position and
-- goods, never by entity ID (AGENTS.md rule 3). Applies update the known state, so they are never sent back. When two
-- players change a ticket price at the same moment the host's repeat every c_nRepeat s settles it.
local global = _G
local api = global.api
local math = global.math
local string = global.string
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")

local ParkSync = module(...)

local c_nPacket = 0x30
local c_nPollInterval = 1.0
local c_nRepeat = 30.0
local c_nShopsPerPoll = 20 -- a big zoo's shops are read in turns
local c_nMatchCm = 100
local c_nMaxCm = 10000000 -- 100 km: any real zoo coordinate
local c_nMaxTicket = 10000 -- the vanilla sliders' own limit
local c_nMaxItemPrice = 1000000
local c_nMaxItems = 64
local c_nMinutesPerDay = 1440
local c_nAreaHalfCm = 2000 -- the shop's own placement job, if still queued, runs first
local c_nLogLimit = 200
local c_tFields = {"a", "c", "o", "e"}

local s = {
  bInstalled = false,
  nPollTimer = 0,
  nRepeatTimer = 0,
  nLogs = 0,
  tPark = nil, -- last known {a, c, o, e}; nil until the first poll of this zoo
  tShops = {}, -- shop entity -> {s = first item, p = {prices}}
  nShopNext = 1,
  bShopsKnown = false, -- every shop of the loaded zoo was read once
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("park sync: " .. _s)
  end
end

local IsNumber = function(_n, _nMin, _nMax)
  return type(_n) == "number" and _n == _n and _n >= _nMin and _n <= _nMax
end

local IsInt = function(_n, _nMin, _nMax)
  return IsNumber(_n, _nMin, _nMax) and _n == math.floor(_n)
end

local Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

local Minute = function(_nProp)
  return math.floor(_nProp * c_nMinutesPerDay + 0.5)
end

local Apply = function(_fnSet)
  Bridge.BeginApply()
  local bOk, sErr = pcall(_fnSet)
  Bridge.EndApply()
  return bOk, sErr
end

-- ---- ticket prices and opening hours -----------------------------------------------------------------------
local ReadPark = function(_park)
  if _park == nil or _park.GetParkEntranceAdultTicketPrice == nil or _park.GetOpeningClosingProps == nil then
    return nil
  end
  local nOpen, nClose = _park:GetOpeningClosingProps()
  return {
    a = math.floor(_park:GetParkEntranceAdultTicketPrice() + 0.5),
    c = math.floor(_park:GetParkEntranceChildTicketPrice() + 0.5),
    o = type(nOpen) == "number" and Minute(nOpen) or nil,
    e = type(nClose) == "number" and Minute(nClose) or nil,
  }
end

local WritePark = function(_park, _t)
  if _t.a ~= nil then
    _park:SetParkEntranceAdultTicketPrice(_t.a)
  end
  if _t.c ~= nil then
    _park:SetParkEntranceChildTicketPrice(_t.c)
  end
  if _t.o ~= nil then
    _park:SetOpeningProp(_t.o / c_nMinutesPerDay)
  end
  if _t.e ~= nil then
    _park:SetClosingProp(_t.e / c_nMinutesPerDay)
  end
end

local PollPark = function(_park, _bSending, _bGuest)
  local tNow = ReadPark(_park)
  if tNow == nil then
    return
  end
  local tOld = s.tPark
  if tOld == nil then
    s.tPark = tNow
    return
  end
  local tDiff, tBack, bDiff = {k = "parkset"}, {}, false
  for _, k in ipairs(c_tFields) do
    if tNow[k] ~= nil and tNow[k] ~= tOld[k] then
      tDiff[k], tBack[k], bDiff = tNow[k], tOld[k], true
    end
  end
  if not bDiff then
    return
  end
  if _bGuest then
    WritePark(_park, tBack)
    BuildSync.Count("undone park setting")
    Log("guest change of a price or opening time undone")
    return -- the old state stays the known one
  end
  s.tPark = tNow
  if _bSending then
    BuildSync.Count("sent park setting")
    Log(string.format("local tickets %s/%s, open %s-%s", tostring(tNow.a), tostring(tNow.c), tostring(tNow.o), tostring(tNow.e)))
    Bridge.SendPacket(c_nPacket, nil, tDiff)
  end
end

local Job_Park = function(_d)
  local tWorld = api.world.GetWorldAPIs()
  local park = tWorld ~= nil and tWorld.park or nil
  local tNow = ReadPark(park)
  if tNow == nil then
    BuildSync.Fail("park price API unavailable", true)
    return
  end
  local tSet, bDiff = {}, false
  for _, k in ipairs(c_tFields) do
    -- A value we already knew is the host's repeat. If ours differs now, the player changed it since the last poll:
    -- writing the repeat would lose that change before it was ever sent (two PCs, 2026-12-26).
    local bRepeat = s.tPark ~= nil and _d[k] == s.tPark[k]
    if _d[k] ~= nil and _d[k] ~= tNow[k] and not bRepeat then
      tSet[k], bDiff = _d[k], true
    end
  end
  if not bDiff then
    return
  end
  local bOk, sErr = Apply(function() WritePark(park, tSet) end)
  if not bOk then
    BuildSync.Fail("park setting: " .. tostring(sErr), true)
    return
  end
  -- Only what was applied becomes known: an own change made since the last poll is still sent.
  local tRead = ReadPark(park)
  s.tPark = s.tPark or tNow
  for k in pairs(tSet) do
    s.tPark[k] = tRead[k]
  end
  BuildSync.Count("applied park setting")
  Log(string.format("remote tickets %s/%s, open %s-%s", tostring(tRead.a), tostring(tRead.c), tostring(tRead.o), tostring(tRead.e)))
end

-- ---- shop item prices --------------------------------------------------------------------------------------
-- {n = inventory entity, s = first item, p = {prices}, d = {default prices}} or nil (no goods, or not a finished shop).
local ReadShop = function(_facilities, _nShop)
  local bOk, tOut = pcall(function()
    local nInventory = _facilities:GetShopInventoryEntityID(_nShop)
    local tItems = nInventory ~= nil and _facilities:GetShopInventory(nInventory) or nil
    if type(tItems) ~= "table" or #tItems < 1 or #tItems > c_nMaxItems then
      return nil
    end
    local t = {n = nInventory, s = tostring(tItems[1].sItem), p = {}, d = {}}
    for i, tItem in ipairs(tItems) do
      if type(tItem.nCost) ~= "number" then
        return nil
      end
      t.p[i], t.d[i] = tItem.nCost, tItem.nDefaultCost
    end
    return t
  end)
  return bOk and tOut or nil
end

local SamePrices = function(_tA, _tB)
  if #_tA ~= #_tB then
    return false
  end
  for i, n in ipairs(_tA) do
    if type(_tB[i]) ~= "number" or math.abs(n - _tB[i]) > 0.001 then
      return false
    end
  end
  return true
end

local WriteShop = function(_facilities, _tShop, _tPrices)
  for i, n in ipairs(_tPrices) do
    if math.abs(n - _tShop.p[i]) > 0.001 then
      _facilities:SetShopItemPrice(_tShop.n, i, n)
    end
  end
end

local ShopPos = function(_tWorld, _nShop)
  local bOk, v = pcall(function() return _tWorld.transform:CalculateWorldTransform(_nShop):GetPos() end)
  if not bOk or v == nil then
    return nil
  end
  return Cm(v:GetX()), Cm(v:GetY()), Cm(v:GetZ())
end

local PollShops = function(_tWorld, _bSending, _bGuest)
  local facilities = _tWorld.facilities
  if facilities == nil or facilities.GetAllShopEntityIDs == nil then
    return
  end
  local tIds = facilities:GetAllShopEntityIDs() or {}
  local nLast = math.min(s.nShopNext + c_nShopsPerPoll - 1, #tIds)
  for i = s.nShopNext, nLast do
    local id = tIds[i]
    local tNow = ReadShop(facilities, id)
    local tOld = s.tShops[id]
    if tNow ~= nil then
      if tOld ~= nil and (tOld.s ~= tNow.s or #tOld.p ~= #tNow.p) then
        tOld = nil -- the entity ID now belongs to another shop
      end
      -- A shop that appears later starts at the default prices in every game; a copied one may bring its own.
      local tBase = tOld ~= nil and tOld.p or (s.bShopsKnown and tNow.d or tNow.p)
      if SamePrices(tNow.p, tBase) then
        s.tShops[id] = {s = tNow.s, p = tNow.p}
      elseif _bGuest then
        if tOld ~= nil then
          WriteShop(facilities, tNow, tOld.p)
          BuildSync.Count("undone shop price")
          Log("guest change of a shop price undone")
        else
          s.tShops[id] = {s = tNow.s, p = tNow.p}
        end
      else
        s.tShops[id] = {s = tNow.s, p = tNow.p}
        local x, y, z = ShopPos(_tWorld, id)
        if _bSending and x ~= nil then
          BuildSync.Count("sent shop price")
          Log(string.format("local prices of a shop (%s) at %d,%d,%d", tNow.s, x, y, z))
          Bridge.SendPacket(c_nPacket, nil, {k = "shopprice", x = x, y = y, z = z, s = tNow.s, p = tNow.p})
        end
      end
    end
  end
  if nLast >= #tIds then
    s.nShopNext = 1
    s.bShopsKnown = true
  else
    s.nShopNext = nLast + 1
  end
end

local Job_Shop = function(_d)
  local tWorld = api.world.GetWorldAPIs()
  local facilities = tWorld ~= nil and tWorld.facilities or nil
  if facilities == nil or facilities.GetAllShopEntityIDs == nil then
    BuildSync.Fail("shop API unavailable", true)
    return
  end
  local nBest, tBest, nBestD = nil, nil, c_nMatchCm + 1
  for _, id in ipairs(facilities:GetAllShopEntityIDs() or {}) do
    local x, y, z = ShopPos(tWorld, id)
    local nD = x ~= nil and math.max(math.abs(x - _d.x), math.abs(y - _d.y), math.abs(z - _d.z)) or nil
    if nD ~= nil and nD < nBestD then
      local tShop = ReadShop(facilities, id)
      if tShop ~= nil and tShop.s == _d.s and #tShop.p == #_d.p then
        nBest, tBest, nBestD = id, tShop, nD
      end
    end
  end
  if nBest == nil then
    BuildSync.Count("shop price unmatched")
    BuildSync.Fail(string.format("no such shop near %d,%d", _d.x, _d.z)) -- retried: its placement may still come
    return
  end
  local bOk, sErr = Apply(function() WriteShop(facilities, tBest, _d.p) end)
  if not bOk then
    BuildSync.Fail("shop price: " .. tostring(sErr), true)
    return
  end
  local tRead = ReadShop(facilities, nBest)
  if tRead ~= nil then
    s.tShops[nBest] = {s = tRead.s, p = tRead.p}
  end
  BuildSync.Count("applied shop price")
  Log(string.format("remote prices of a shop (%s) at %d,%d (matched %d cm)", _d.s, _d.x, _d.z, nBestD))
end

-- ---- module API ------------------------------------------------------------------------------------------
-- A newly loaded zoo: its state is learned again, nothing is sent for it.
ParkSync.ResetSnapshot = function()
  s.tPark, s.tShops, s.nShopNext, s.bShopsKnown = nil, {}, 1, false
  s.nPollTimer, s.nRepeatTimer = 0, 0
end

ParkSync.Install = function()
  s.bInstalled = true
  ParkSync.ResetSnapshot()
end

ParkSync.Uninstall = function()
  s.bInstalled = false
end

ParkSync.Update = function(_nDt, _bSending)
  if not s.bInstalled then
    return
  end
  s.nRepeatTimer = s.nRepeatTimer + _nDt
  s.nPollTimer = s.nPollTimer + _nDt
  if s.nPollTimer < c_nPollInterval or Bridge.IsApplying() then
    return
  end
  s.nPollTimer = 0
  local tWorld = api.world.GetWorldAPIs()
  if tWorld == nil then
    return
  end
  local bGuest = Bridge.IsStrictGuest()
  local bOk, sErr = pcall(PollPark, tWorld.park, _bSending, bGuest)
  if not bOk then
    Log("park poll error: " .. tostring(sErr))
  end
  bOk, sErr = pcall(PollShops, tWorld, _bSending, bGuest)
  if not bOk then
    Log("shop poll error: " .. tostring(sErr))
  end
  if s.nRepeatTimer >= c_nRepeat then
    s.nRepeatTimer = 0
    if s.tPark ~= nil and Bridge.GetRole() == "host" and Bridge.IsPeerConnected() then
      local t = s.tPark
      Bridge.SendPacket(c_nPacket, nil, {k = "parkset", a = t.a, c = t.c, o = t.o, e = t.e})
    end
  end
end

local IsShopPacket = function(_d)
  if not (IsInt(_d.x, -c_nMaxCm, c_nMaxCm) and IsInt(_d.y, -c_nMaxCm, c_nMaxCm) and IsInt(_d.z, -c_nMaxCm, c_nMaxCm)) or
      type(_d.s) ~= "string" or #_d.s > 128 or type(_d.p) ~= "table" or #_d.p < 1 or #_d.p > c_nMaxItems then
    return false
  end
  for i = 1, #_d.p do
    if not IsNumber(_d.p[i], 0, c_nMaxItemPrice) then
      return false
    end
  end
  return true
end

local IsParkPacket = function(_d)
  return (_d.a == nil or IsInt(_d.a, 0, c_nMaxTicket)) and (_d.c == nil or IsInt(_d.c, 0, c_nMaxTicket)) and
    (_d.o == nil or IsInt(_d.o, 0, c_nMinutesPerDay)) and (_d.e == nil or IsInt(_d.e, 0, c_nMinutesPerDay))
end

ParkSync.OnPacket = function(_tMsg)
  local d = _tMsg.tData
  if _tMsg.nType ~= c_nPacket or type(d) ~= "table" or (d.k ~= "parkset" and d.k ~= "shopprice") then
    return false
  end
  local bShop = d.k == "shopprice"
  if (bShop and not IsShopPacket(d)) or (not bShop and not IsParkPacket(d)) then
    Log("dropped invalid " .. d.k .. " packet")
    return true
  end
  if bShop then
    BuildSync.QueueEvent(function() Job_Shop(d) end, BuildSync.AreaAround(d.x, d.z, c_nAreaHalfCm))
  else
    BuildSync.QueueEvent(function() Job_Park(d) end)
  end
  return true
end
