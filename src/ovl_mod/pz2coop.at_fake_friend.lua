-- Autotest plan module (loaded lazily by pz2coop.autotest.lua). Plan "fake_friend": one real game and a scripted friend.
-- This game hosts; the friend is a builder (slot 2) and a viewer (slot 1) in the player table whose packets enter through
-- Bridge.InjectMsgForTest, so role checks, edit counts, queues and applies run as for a real guest, without the 50 m
-- mirror of the loopback. What this game sends is captured at Bridge.SendPacket. Not covered: Steam, the DLL's relay
-- and a second game (docs/PENDING_2PC.md).
local global = _G
local api = global.api
local string = global.string
local math = global.math
local table = global.table
local pcall = global.pcall
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_nViewer, c_nBuilder = 1, 2
local c_sPart = "en_melon"
local c_nPolled = 2.5 -- past ParkSync's 1 s poll
local c_nShopPolled = 6.0 -- shops are read 20 a second
local c_nLagMs = 800

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  s.ff = nil -- per-run state (Register runs once per Autotest.Start)

  local Stat = function(_sName)
    return tonumber(string.match(require("PZ2Coop.BuildSync").Summary(), _sName .. "=(%d+)") or "0") or 0
  end

  local World = function()
    return api.world.GetWorldAPIs()
  end

  local Friend = function(_nSlot, _nType, _tData)
    Bridge.InjectMsgForTest({sKind = "packet", nType = _nType, nSender = _nSlot, tData = _tData})
  end

  local Sent = function(_sKind)
    local n, tLast = 0, nil
    for _, d in global.ipairs(s.ff.tSent) do
      if d.k == _sKind then
        n, tLast = n + 1, d
      end
    end
    return n, tLast
  end

  local Adult = function()
    return math.floor(World().park:GetParkEntranceAdultTicketPrice() + 0.5)
  end

  -- The first shop with goods: {shop entity, inventory entity, items}.
  local FirstShop = function()
    local facilities = World().facilities
    for _, nShop in global.ipairs(facilities:GetAllShopEntityIDs() or {}) do
      local nInventory = facilities:GetShopInventoryEntityID(nShop)
      local tItems = nInventory ~= nil and facilities:GetShopInventory(nInventory) or nil
      if type(tItems) == "table" and #tItems > 0 then
        return nShop, nInventory, tItems
      end
    end
    return nil
  end

  -- {name, seconds, act, check}: act runs once, check after the wait returns pass and detail.
  local c_tCases = {
    {"ff_learn", c_nPolled, function() end, function()
      return Sent("parkset") == 0, "sent before any change=" .. Sent("parkset")
    end},
    {"ff_host_price_sent", c_nPolled, function()
      World().park:SetParkEntranceAdultTicketPrice(s.ff.nPrice1)
    end, function()
      local n, d = Sent("parkset")
      return n == 1 and d.a == s.ff.nPrice1 and d.c == nil, string.format("packets=%d adult=%s wanted=%d", n,
        tostring(d and d.a), s.ff.nPrice1)
    end},
    {"ff_friend_price_applied", c_nPolled, function()
      Friend(c_nBuilder, 0x30, {k = "parkset", a = s.ff.nPrice0, o = 480})
    end, function()
      local nOpen = World().park:GetOpeningClosingProps()
      local nMinute = math.floor((nOpen or 0) * 1440 + 0.5)
      return Adult() == s.ff.nPrice0 and nMinute == 480 and Sent("parkset") == 1, string.format(
        "adult=%d wanted=%d opens at minute %d packets=%d", Adult(), s.ff.nPrice0, nMinute, Sent("parkset"))
    end},
    {"ff_viewer_price_refused", c_nPolled, function()
      Friend(c_nViewer, 0x30, {k = "parkset", a = s.ff.nPrice1})
    end, function()
      return Adult() == s.ff.nPrice0, "adult=" .. Adult()
    end},
    {"ff_lag_keeps_order", c_nPolled + c_nLagMs / 1000, function()
      Bridge.SetLoopLagMs(c_nLagMs)
      Friend(c_nBuilder, 0x30, {k = "parkset", a = s.ff.nPrice0})
      Friend(c_nBuilder, 0x30, {k = "parkset", a = s.ff.nPrice1})
    end, function()
      Bridge.SetLoopLagMs(0)
      return Adult() == s.ff.nPrice1, string.format("adult=%d wanted=%d", Adult(), s.ff.nPrice1)
    end},
    {"ff_friend_ledger_refused", 1.0, function()
      Friend(c_nBuilder, 0x11, {cash = 99999999900, cc = 999999, speed = 0, tod = 1})
    end, function()
      local money = World().money
      return money:GetCash() < 500000000 and money:GetConservationCredits() ~= 999999, string.format(
        "cash=%.0f credits=%s", money:GetCash(), tostring(money:GetConservationCredits()))
    end},
    {"ff_friend_builds", 6.0, function()
      s.ff.nParts, s.ff.nFailed = Stat("applied part " .. c_sPart), Stat("apply failed")
      local vCam = World().CameraModeManager:GetPosYPRZoom()
      local x, z = vCam:GetX() + 25, vCam:GetZ() + 10
      Friend(c_nBuilder, 0x20, {k = "p", n = c_sPart, yaw = 0, pitch = 0, roll = 0, h = 0, r = 250, q = 1,
        x = math.floor(x * 100 + 0.5), y = math.floor(H.RaycastGroundY(x, z, 0) * 100 + 0.5), z = math.floor(z * 100 + 0.5)})
    end, function()
      local nParts, nFailed = Stat("applied part " .. c_sPart) - s.ff.nParts, Stat("apply failed") - s.ff.nFailed
      local tBase = Bridge.GetBase()
      local nCounted = tBase ~= nil and tBase[c_nBuilder + 1] or nil
      return nParts == 1 and nFailed == 0 and nCounted == 1, string.format("placed=%d failed=%d counted edits=%s", nParts,
        nFailed, tostring(nCounted))
    end},
    {"ff_bad_packets_ignored", 3.0, function()
      s.ff.nParts = Stat("applied part " .. c_sPart)
      Friend(c_nBuilder, 0x20, {k = "p", n = c_sPart, x = "here", y = {}, z = false})
      Friend(c_nBuilder, 0x30, {k = "parkset", a = -5})
      Friend(c_nBuilder, 0x30, {k = "parkset", a = 1e300})
      Friend(c_nBuilder, 0x30, {k = "shopprice", x = 0, y = 0, z = 0, s = "x", p = {"free"}})
    end, function()
      local nParts = Stat("applied part " .. c_sPart) - s.ff.nParts
      return nParts == 0 and Adult() == s.ff.nPrice1, string.format("placed=%d adult=%d", nParts, Adult())
    end},
    {"ff_host_shop_price_sent", c_nShopPolled, function()
      local nShop, nInventory, tItems = FirstShop()
      s.ff.nShop, s.ff.nCost0 = nShop, tItems[1].nCost
      World().facilities:SetShopItemPrice(nInventory, 1, s.ff.nCost0 + 100)
    end, function()
      local n, d = Sent("shopprice")
      s.ff.tShopPacket = d
      return n == 1 and math.abs(d.p[1] - s.ff.nCost0 - 100) < 0.01, string.format("shop=%s packets=%d price=%s was=%s",
        tostring(s.ff.nShop), n, tostring(d and d.p[1]), tostring(s.ff.nCost0))
    end},
    {"ff_friend_shop_price_applied", c_nShopPolled, function()
      local d, p = s.ff.tShopPacket, {}
      for i, n in global.ipairs(d.p) do
        p[i] = n
      end
      p[1] = s.ff.nCost0
      Friend(c_nBuilder, 0x30, {k = "shopprice", x = d.x, y = d.y, z = d.z, s = d.s, p = p})
    end, function()
      local _, _, tItems = FirstShop()
      return math.abs(tItems[1].nCost - s.ff.nCost0) < 0.01 and Sent("shopprice") == 1, string.format(
        "price=%s wanted=%s packets=%d", tostring(tItems[1].nCost), tostring(s.ff.nCost0), Sent("shopprice"))
    end},
    -- The setter the guest's ledger uses (vanilla: windows.sandboxoptionsmenu.lua:745), tried on this zoo itself.
    {"ff_credits_setter", 1.0, function()
      local money = World().money
      s.ff.nCredits = money:GetConservationCredits()
      money:SetConservationCredits(s.ff.nCredits + 7)
    end, function()
      local money = World().money
      local nNow = money:GetConservationCredits()
      money:SetConservationCredits(s.ff.nCredits)
      return math.abs(nNow - s.ff.nCredits - 7) < 0.5, string.format("%s -> %s", tostring(s.ff.nCredits), tostring(nNow))
    end},
  }

  local Begin = function()
    local park = World().park
    local nPrice = Adult()
    local nOpen = park:GetOpeningClosingProps()
    s.ff = {nCase = 1, nAt = s.nStageTime, tSent = {}, fnSend = Bridge.SendPacket, nPrice0 = nPrice, nOpen0 = nOpen,
      nPrice1 = nPrice >= 5000 and nPrice - 100 or nPrice + 100}
    Bridge.SendPacket = function(_nType, _sFile, _tData)
      if type(_tData) == "table" and _nType >= 0x20 then
        table.insert(s.ff.tSent, _tData)
      end
      return s.ff.fnSend(_nType, _sFile, _tData)
    end
    Bridge.InjectMsgForTest({sKind = "event", tData = {event = "players", self = 0, list = {
      {slot = 0, role = "host", id = "1", name = "Host"},
      {slot = c_nViewer, role = "viewer", id = "76561197960265729", name = "Scripted Viewer"},
      {slot = c_nBuilder, role = "builder", id = "76561197960265730", name = "Scripted Friend"}}}})
  end

  local End = function()
    Bridge.SendPacket = s.ff.fnSend
    Bridge.SetLoopLagMs(0)
    pcall(function()
      World().park:SetParkEntranceAdultTicketPrice(s.ff.nPrice0)
      World().park:SetOpeningProp(s.ff.nOpen0)
    end)
    SetStage("cleanup")
  end

  local StepRun = function()
    if s.ff == nil then
      Begin()
      return
    end
    local ff = s.ff
    local tCase = c_tCases[ff.nCase]
    if tCase == nil then
      return End()
    end
    if not ff.bActed then
      ff.bActed, ff.nAt = true, s.nStageTime
      local bOk, sErr = pcall(tCase[3])
      if not bOk then
        Record(tCase[1], false, "act failed: " .. tostring(sErr))
        ff.nCase, ff.bActed = ff.nCase + 1, false
      end
    elseif s.nStageTime - ff.nAt >= tCase[2] then
      local bOk, bPass, sDetail = pcall(tCase[4])
      Record(tCase[1], bOk and bPass == true, bOk and sDetail or ("check failed: " .. tostring(bPass)))
      ff.nCase, ff.bActed = ff.nCase + 1, false
    end
  end

  return {ff_run = StepRun}
end
