-- Lua <-> version.dll transport: a Lua table used as shared memory (src/proxy_dll/mem_bridge.hpp).
-- Retail PZ2 stubs api.debug file I/O and Lua HTTP, so the DLL instead finds this table's array part in
-- process memory (by its magic values) and both sides exchange text lines through two integer rings.
-- Lines use the protocol in src/proxy_dll/file_bridge.hpp ({"cmd":...} / "<type> <file|-> <json>").
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local tostring = global.tostring
local tonumber = global.tonumber
local pairs = global.pairs
local ipairs = global.ipairs
local next = global.next
local type = global.type
local rawget = global.rawget
local rawset = global.rawset
local pcall = global.pcall
local xpcall = global.xpcall
local debug = global.debug

-- Like vanilla modules, every global is captured above: module() replaces the environment.
local Bridge = module(...)

local c_nMagic = 0x5A32434F4F500000
local c_nVersion = 1
local c_nRing = 8192
local c_nHeader = 16
local c_nTotal = c_nHeader + 2 * c_nRing
local c_nSlotClaim, c_nSlotBeat, c_nSlotVersion, c_nSlotUiOverlay = 5, 6, 7, 8
local c_nSlotOutHead, c_nSlotOutTail, c_nSlotInHead, c_nSlotInTail = 9, 10, 11, 12
local c_nOutData = c_nHeader + 1
local c_nInData = c_nOutData + c_nRing
local c_nFlushInterval = 0.025
local c_nHeartbeat = 1.0
local c_nMaxPendingLines = 4000
local c_nJoinHoldTimeout = 300.0 -- s a guest keeps the host's edits while the host's zoo loads
local c_nGuestResyncGap = 5.0 -- s between two snapshots one guest may ask for (G5 Resync button)
-- ponytail: engine-side file APIs (SaveParkToFile, blueprints) take paths whose root is still unverified;
-- version.dll's diag.log records the real path the first time one is used.
local c_sEnginePrefix = "/run/PZ2Coop/"
-- Solo test mode (Bridge.SetLoopback): mirror offset and a cap so a leaking echo cannot loop forever.
local c_nLoopOffsetCm = 5000 -- 50 m: wider than the prefab aquariums (29 m)
local c_nLoopLimit = 200
local c_nPlayerList, c_nSaveBegin, c_nSaveLoading = 0x04, 0x05, 0x06
local c_nHandshakeHello, c_nSaveChunkData, c_nSaveLoadCommit, c_nCursor, c_nLedgerSync, c_nPresenceAvatar, c_nVehiclePose =
  0x01, 0x02, 0x03, 0x10, 0x11, 0x12, 0x13
local c_sModVersion = "0.7.0"
-- Offline/local park modes supported in co-op. Franchise is strictly excluded (CLAUDE.md rules 6 & 8).
local c_tAllowedModes = {
  Sandbox = true,
  Challenge = true,
  ScenarioCareer = true,
  ScenarioChallenge = true,
  WildArea = true,
}
local c_tAllowedDiffs = {
  Easy = true,
  Default = true,
  Hard = true,
}

-- One state per Lua VM, kept in _G so it survives module reloads (the game can re-run its database
-- init) as well as world changes: the DLL keeps its claim on this one table for the whole process.
local s = rawget(global, "__PZ2CoopBridgeState")
if s == nil then
  s = {
    t = nil,
    bCodecOk = nil,
    sSid = nil,
    bNeedHello = false,
    nOutHead = 0,
    nInTail = 0,
    sRx = "",
    tOutLines = {},
    nFlushTimer = 0,
    nSinceWrite = 0,
    bApplying = false,
    nApplyDepth = 0,
    sRole = "none",
    bPeerConnected = false,
    fnHandler = nil,
    bAnnounced = false,
  }
  rawset(global, "__PZ2CoopBridgeState", s)
end

-- Forward-declared so early helpers (e.g. Bridge.GetHostHideTags) resolve the local Session() upvalue instead of global nil.
local Session

-- 8 bytes <-> one Lua integer, little-endian, with plain integer arithmetic (Lua 5.3 integer
-- multiplication wraps; % and // floor, which extracts bytes correctly from negative values too).
local Pack8 = function(_s, _i)
  local v = 0
  for k = _i + 7, _i, -1 do
    v = v * 256 + string.byte(_s, k)
  end
  return v
end

local Unpack8 = function(_v)
  local b = {}
  for k = 1, 8 do
    local n = _v % 256
    b[k] = n
    _v = (_v - n) // 256
  end
  return string.char(b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8])
end

local CodecSelfTest = function()
  local sProbe = "\255\254\128\001\000\127\200\009"
  return math.type(256) == "integer" and Unpack8(Pack8(sProbe, 1)) == sProbe
end

local Encode = function(_tData)
  local bOk, sJson = api.json.Stringify(_tData or {})
  if not bOk or sJson == nil or sJson == "" or sJson == "[]" then
    sJson = "{}"
  end
  return (string.gsub(sJson, "[\r\n]", " "))
end

local Decode = function(_sJson)
  local bOk, tData = api.json.Parse(_sJson)
  if bOk and type(tData) == "table" then
    return tData
  end
  return nil
end

local Queue = function(_sLine)
  if #s.tOutLines < c_nMaxPendingLines then
    table.insert(s.tOutLines, _sLine)
  else
    s.nDropped = (s.nDropped or 0) + 1
  end
end

Bridge.GetPrefix = function()
  return c_sEnginePrefix
end

Bridge.GetTableId = function()
  return tostring(s.t)
end

Bridge.IsOpen = function()
  return s.sSid ~= nil
end

-- True once version.dll has found and claimed the shared table.
Bridge.IsConnected = function()
  return s.t ~= nil and s.t[c_nSlotClaim] ~= 0
end

-- Creates the shared table once per Lua state and starts a fresh protocol session.
Bridge.Open = function()
  if s.bCodecOk == nil then
    s.bCodecOk = CodecSelfTest()
  end
  if not s.bCodecOk then
    return false
  end
  if s.t == nil then
    local t = {}
    for i = 1, c_nTotal do
      t[i] = 0 -- sequential fill: everything lives in the array part, allocated once
    end
    t[c_nSlotVersion] = c_nVersion
    for i = 1, 4 do
      t[i] = c_nMagic + i -- written last, so no discarded, smaller array copy ever held the magic
    end
    s.t = t
  end
  local nNow = api.time.GetTotalTimeUnscaled()
  s.sSid = "s" .. string.format("%.0f", (nNow * 1000) % 1000000000) .. string.format("%06d", math.random(0, 999999))
  s.bNeedHello = true
  s.bApplying = false
  s.nApplyDepth = 0
  s.tApplyOut = nil
  return true
end

Bridge.Close = function()
  if s.sSid ~= nil and s.bApplying then
    s.nApplyDepth = 1
    Bridge.EndApply()
  end
  Bridge.Flush(true)
  s.sSid = nil
end

-- The start-screen environment only shuts down when the game quits (park changes Activate/Deactivate it), a few
-- seconds before the Lua state and this table are freed. First the DLL is told "quitting" (it stops its background
-- Steam pump, which would otherwise race the game's Steam shutdown), then the magic is cleared so it drops the table
-- instead of writing its ring into freed heap (crash reporter on exit, NET-02). The gap lets it read the command.
local c_nDetachDelay = 0.3

Bridge.Detach = function()
  if s.t == nil or s.nDetachIn ~= nil or s.bDetached then
    return
  end
  Bridge.Log("bridge: game is quitting, detaching shared table")
  Bridge.SendCommand("quitting")
  Bridge.Flush(true)
  s.nDetachIn = c_nDetachDelay
end

-- Per-frame while quitting (instead of the normal pump): keeps the heartbeat so the DLL keeps reading, then detaches.
Bridge.QuitTick = function(_nDeltaTime)
  local t = s.t
  if t == nil or s.bDetached then
    return
  end
  t[c_nSlotBeat] = t[c_nSlotBeat] + 1
  s.nDetachIn = s.nDetachIn - (_nDeltaTime or 0)
  if s.nDetachIn <= 0 then
    Bridge.Close()
    s.bDetached = true
    for i = 1, 4 do
      t[i] = 0
    end
  end
end

Bridge.IsQuitting = function()
  return s.nDetachIn ~= nil
end

Bridge.IsDetached = function()
  return s.bDetached == true
end

Bridge.SendCommand = function(_sCmd, _tExtra)
  local tMsg = {cmd = _sCmd}
  for k, v in pairs(_tExtra or {}) do
    tMsg[k] = v
  end
  Queue(Encode(tMsg))
end

-- Lua's only log channel in retail: lands in <game>/Win64/ovldata/PZ2Coop/logs/diag.log as "lua: ...".
Bridge.Log = function(_sMessage)
  Bridge.SendCommand("diag", {msg = (string.gsub(tostring(_sMessage), "[\"\\]", "'"))})
end

-- Mod history: the last 200 things created, destroyed, bound, sent and received. Kept in version.dll's memory and
-- printed only by a crash log or a bug report, so it costs no log space. A leading "~" folds repeats of routine work.
Bridge.Trace = function(_sMessage)
  Bridge.SendCommand("trace", {msg = (string.gsub(tostring(_sMessage), "[\"\\]", "'"))})
end

-- Sent every few seconds whatever happens: they would push the real events out of the history.
local c_tRoutineOps = {vspd = true, hostflags = true, hostsky = true, rep = true}

-- Packet type, kind, operation and count only: never names or text a player wrote.
local TracePacket = function(_sWay, _nType, _tData, _nSender)
  local d = type(_tData) == "table" and _tData or nil
  if d == nil or not (_nType >= 0x20 and _nType <= 0x23 or _nType == 0x12 and type(d.op) == "string" and not c_tRoutineOps[d.op]) then
    return
  end
  local Word = function(_v)
    return type(_v) == "string" and string.match(_v, "^[%w_]+$") ~= nil and #_v <= 24 and _v or "-"
  end
  Bridge.Trace(string.format("~%s 0x%02X%s k=%s op=%s q=%s", _sWay, _nType,
    _nSender ~= nil and " from=" .. tostring(_nSender) or "", Word(d.k), Word(d.op),
    math.type(d.q) == "integer" and tostring(d.q) or "-"))
end

-- Edits that change the zoo itself. Periodic host state (poses, rosters) is always replaced by a newer one.
local IsZooEdit = function(_nType, _tData)
  return _nType >= 0x20 and _nType ~= 0x31 and
    not (type(_tData) == "table" and (_tData.k == "roster" or _tData.k == "crowd" or _tData.k == "digest"))
end

-- Host, while its zoo is being saved for a joining guest: own edits wait and leave right after the save, so the guest
-- gets them after it starts loading that save. An edit the save already holds is skipped there (bReplay).
Bridge.HoldEdits = function()
  s.tHeldOut = s.tHeldOut or {}
end

-- Join fence (host). The DLL splits the guests' edits at one place: those before it are in the save, those after it wait
-- here, and at the guests the save is for, until the save is sent. Our own edits need no fence: until HoldEdits they are
-- in the save and the recipient drops them, after it they leave behind the save.
Bridge.StartFence = function(_nTo)
  s.nFence = (s.nFence or 0) + 1
  s.tFenceIn = nil
  if _nTo == 0 then
    s.tFenceIn = {} -- solo Test join: nobody to split from
  else
    Bridge.SendCommand("save_begin", {to = _nTo, n = s.nFence})
  end
end

-- Guest: the host's zoo replaces ours now. The host's DLL stops sending our own edits back to us.
Bridge.BeginLoad = function()
  if s.sRole == "client" and not s.bLoopback and s.tHeldIn ~= nil then
    Bridge.SendPacket(c_nSaveLoading, nil, {})
    s.bLoading = true
  end
end

Bridge.IsFenced = function()
  return s.tFenceIn ~= nil
end

Bridge.EndFence = function()
  local tHeld = s.tFenceIn
  s.tFenceIn = nil
  s.nFence = (s.nFence or 0) + 1 -- a fence still on its way is not ours any more
  if s.fnHandler ~= nil then
    for _, tMsg in ipairs(tHeld or {}) do
      Bridge.Dispatch(tMsg)
    end
  end
end

Bridge.ReleaseEdits = function()
  local tHeld = s.tHeldOut
  s.tHeldOut = nil
  for _, t in ipairs(tHeld or {}) do
    Bridge.SendPacket(t.nType, t.sFile, t.tData)
  end
end

-- ---- edit counts (ConflictSync) ---------------------------------------------------------------------------------
-- q: this player's n-th zoo edit of the session. b: for each slot (index slot + 1) the q of its newest edit this zoo
-- holds. The host finds edits made in ignorance of each other from these.
local IsCounted = function(_nType)
  return _nType >= 0x20 and _nType <= 0x23
end

local SelfSlot = function()
  return s.sRole == "host" and 0 or s.nSelfSlot
end

Bridge.GetBase = function()
  local nSelf = SelfSlot()
  if nSelf == nil or s.sRole == "none" or s.bLoopback then
    return nil
  end
  local nTop = nSelf
  for nSlot in pairs(s.tRx or {}) do
    nTop = math.max(nTop, nSlot)
  end
  local b = global.setmetatable({}, api.json.GetArrayMetatable and api.json.GetArrayMetatable() or nil)
  for nSlot = 0, nTop do
    local n = nSlot == nSelf and (s.nOwnQ or 0) or (s.tRx or {})[nSlot] or 0
    local nWaiting = nSlot ~= nSelf and s.fnWaiting ~= nil and s.fnWaiting(nSlot) or nil
    b[nSlot + 1] = nWaiting ~= nil and math.min(n, nWaiting - 1) or n
  end
  return b
end

-- fn(slot): the lowest q of that player's edits that wait or run here, or nil.
Bridge.SetWaitingQuery = function(_fn)
  s.fnWaiting = _fn
end

-- fn(slot, type, data): host, every counted edit in the order this host learns of it.
Bridge.SetEditListener = function(_fn)
  s.fnOnEdit = _fn
end

Bridge.SetForgetListener = function(_fn)
  s.fnOnForget = _fn
end

-- Guest: what the zoo it was just sent holds. Also prunes any already-covered edits out of s.tHeldIn (ANI-02).
Bridge.RaiseBase = function(_b)
  s.tRx = s.tRx or {}
  local tFloor = s.tHeldIn ~= nil and (s.tBaseFloor or {}) or nil
  for nSlot = 0, 15 do
    local n = type(_b) == "table" and _b[nSlot + 1] or nil
    if math.type(n) == "integer" and n >= 0 and n < 1 << 31 then
      if tFloor ~= nil and n > (tFloor[nSlot] or 0) then
        tFloor[nSlot] = n
      end
      if n > (s.tRx[nSlot] or 0) and nSlot ~= SelfSlot() then
        s.tRx[nSlot] = n
      end
    end
  end
  if tFloor ~= nil then
    s.tBaseFloor = tFloor
    if #s.tHeldIn > 0 then
      local tKeep, nDrop = {}, 0
      for _, tMsg in ipairs(s.tHeldIn) do
        local nSender = tMsg.nSender or 0
        local d = tMsg.tData
        local nFloor = tFloor[nSender] or 0
        if IsCounted(tMsg.nType) and type(d) == "table" and math.type(d.q) == "integer" and nFloor > 0 and d.q <= nFloor then
          nDrop = nDrop + 1
        else
          table.insert(tKeep, tMsg)
        end
      end
      if nDrop > 0 then
        Bridge.Log("resync: dropped " .. nDrop .. " pre-base held edit(s) already covered by snapshot")
      end
      s.tHeldIn = tKeep
    end
  end
end

local ResetCounts = function()
  s.nOwnQ, s.tRx, s.tBaseFloor = 0, {}, nil
end

local IsPreResyncHeld = function(_tMsg)
  if s.sRole ~= "client" or s.bLoopback or _tMsg.sKind ~= "packet" or not IsZooEdit(_tMsg.nType, _tMsg.tData) then
    return false
  end
  local nSender = _tMsg.nSender or 0
  if s.bGuestResyncPending and s.nSelfSlot ~= nil and nSender == s.nSelfSlot then
    return true
  end
  local d = _tMsg.tData
  if s.tBaseFloor ~= nil and IsCounted(_tMsg.nType) and type(d) == "table" and math.type(d.q) == "integer" then
    local nFloor = s.tBaseFloor[nSender] or 0
    if nFloor > 0 and d.q <= nFloor then
      return true
    end
  end
  return false
end

-- Hands a message to the park's manager and counts the edits of others.
local Dispatch = function(_tMsg)
  if _tMsg.sKind == "packet" then
    TracePacket("rx", _tMsg.nType, _tMsg.tData, _tMsg.nSender or 0)
  end
  s.fnHandler(_tMsg)
  local d = _tMsg.tData
  if _tMsg.sKind ~= "packet" or s.bLoopback or not IsCounted(_tMsg.nType) or type(d) ~= "table" or
      math.type(d.q) ~= "integer" or d.q < 1 or d.q >= 1 << 31 then
    return
  end
  local nSender = _tMsg.nSender or 0
  if nSender == SelfSlot() then
    return
  end
  s.tRx = s.tRx or {}
  s.tRx[nSender] = math.max(s.tRx[nSender] or 0, d.q)
  if s.fnOnEdit ~= nil then
    s.fnOnEdit(nSender, _tMsg.nType, d)
  end
end

Bridge.Dispatch = Dispatch

-- CLAUDE.md rule 2: player actions (type >= 0x20) are never sent while a remote action is replayed.
Bridge.SendPacket = function(_nType, _sFile, _tData)
  if s.sSid == nil then
    return false
  end
  if _nType >= 0x20 and s.bApplying then
    return false
  end
  if (s.bLoading or s.bGuestResyncPending) and not s.bLoopback and IsZooEdit(_nType, _tData) then
    return false -- made in the zoo that is being replaced or resynced
  end
  local bCounted = IsCounted(_nType) and not s.bLoopback and SelfSlot() ~= nil and s.sRole ~= "none"
  if bCounted then
    local tCopy = {}
    for k, v in pairs(_tData or {}) do
      tCopy[k] = v
    end
    tCopy.b = tCopy.b or Bridge.GetBase()
    _tData = tCopy
  end
  if s.tHeldOut ~= nil and IsZooEdit(_nType, _tData) then
    table.insert(s.tHeldOut, {nType = _nType, sFile = _sFile, tData = _tData})
    return true
  end
  if bCounted then
    s.nOwnQ = (s.nOwnQ or 0) + 1
    _tData.q = s.nOwnQ
  end
  TracePacket("tx", _nType, _tData)
  Queue(string.format("%d %s %s", _nType, _sFile or "-", Encode(_tData)))
  if bCounted and s.sRole == "host" and s.fnOnEdit ~= nil then
    s.fnOnEdit(0, _nType, _tData)
  elseif bCounted and s.sRole == "client" and s.tPlayers ~= nil and s.tPlayers[s.nSelfSlot] ~= nil and
      s.tPlayers[s.nSelfSlot].sRole == "viewer" and not s.bViewerTold then
    -- The host refuses it, and no verified engine call stops a player from building: it is told once.
    s.bViewerTold = true
    Bridge.SendPacket(c_nPresenceAvatar, nil, {k = "session", op = "viewer_edit"})
    if s.fnHandler ~= nil then
      s.fnHandler({sKind = "event", tData = {event = "viewer_edit"}})
    end
  end
  -- Solo test mode: the packet also comes back as if a friend sent it, so the receive path runs without a
  -- second player. Builds are shifted c_nLoopOffsetCm east; the ledger comes back as is; a baseline save
  -- (0x02) comes back as the load commit (0x03) the DLL would hand a joining client.
  if s.bLoopback and _nType == c_nCursor then
    -- Presence comes back as a "friend" standing 50 m east (metres here); ~10 per second, so no cap and no log.
    local tMirror = {}
    for k, v in pairs(_tData or {}) do
      tMirror[k] = v
    end
    tMirror.cx = (tMirror.cx or 0) + c_nLoopOffsetCm / 100
    tMirror.px = (tMirror.px or 0) + c_nLoopOffsetCm / 100
    table.insert(s.tLoopIn, {sKind = "packet", nType = _nType, sFile = nil, tData = tMirror})
  elseif s.bLoopback and (_nType == c_nPresenceAvatar or _nType == c_nVehiclePose) then
    -- Round-trip through JSON when Parse is available so loopback exercises the real wire format.
    local tMirror = api.json and api.json.Parse and Decode(Encode(_tData)) or _tData or {}
    table.insert(s.tLoopIn, {sKind = "packet", nType = _nType, sFile = nil, tData = tMirror})
  elseif s.bLoopback and (_nType == c_nLedgerSync or _nType == c_nSaveChunkData) then
    if _nType == c_nSaveChunkData then
      table.insert(s.tLoopIn, {sKind = "packet", nType = c_nSaveLoadCommit,
        sFile = _sFile and (c_sEnginePrefix .. _sFile) or nil, tData = {}})
      Bridge.Log("loopback: baseline " .. tostring(_sFile) .. " returned as a join load")
    else
      table.insert(s.tLoopIn, {sKind = "packet", nType = _nType, sFile = nil, tData = _tData or {}})
    end
  elseif s.bLoopback and _nType >= 0x20 and s.nLoopCount < c_nLoopLimit then
    s.nLoopCount = s.nLoopCount + 1
    local tMirror = {}
    for k, v in pairs(_tData or {}) do
      tMirror[k] = v
    end
    -- Area, water & terrain packets: the receiver applies the shift itself from ox, so x is left alone
    -- (shifting both put mirrored aquarium water 100 m away, where it was refused).
    if _nType == 0x22 or _nType == 0x23 then
      tMirror.ox = c_nLoopOffsetCm
    elseif type(tMirror.x) == "number" then
      -- p = 1: the packet is about the "friend's" copy, which sits on the other side of the mirror.
      local nShift = tMirror.p == 1 and -c_nLoopOffsetCm or c_nLoopOffsetCm
      tMirror.x = tMirror.x + nShift
      if type(tMirror.nx) == "number" then
        tMirror.nx = tMirror.nx + nShift -- k = "gmove": the destination moves with the copy
      end
    end
    tMirror.p = nil
    if tMirror.k == "pb" and type(tMirror.parts) == "table" then
      -- Batched loose parts carry their own positions; each is shifted like a single part (copied, not changed).
      local tParts = {}
      for i, tItem in ipairs(tMirror.parts) do
        local tCopy = {}
        for k, v in pairs(type(tItem) == "table" and tItem or {}) do
          tCopy[k] = v
        end
        if type(tCopy.x) == "number" then
          tCopy.x = tCopy.x + (tCopy.p == 1 and -c_nLoopOffsetCm or c_nLoopOffsetCm)
        end
        tCopy.p = nil
        tParts[i] = tCopy
      end
      tMirror.parts = tParts
    end
    table.insert(s.tLoopIn, {sKind = "packet", nType = _nType,
      sFile = _sFile and (c_sEnginePrefix .. _sFile) or nil, tData = tMirror})
    Bridge.Log("loopback: mirrored packet type " .. _nType .. " (" .. s.nLoopCount .. "/" .. c_nLoopLimit .. ")")
  elseif s.bLoopback and _nType >= 0x20 then
    Bridge.Log("loopback: limit reached, packet not mirrored (possible echo loop)")
  end
  return true
end

Bridge.SetLoopback = function(_bOn)
  s.bLoopback = _bOn == true
  s.nLoopCount = 0
  s.tLoopIn = {}
  Bridge.Log("loopback " .. (s.bLoopback and "on" or "off"))
end

Bridge.IsLoopback = function()
  return s.bLoopback == true
end

-- Autotest: delay loopback delivery by _nMs (0 = off), as a friend's round trip would. Survives SetLoopback.
Bridge.SetLoopLagMs = function(_nMs)
  s.nLoopLagMs = (type(_nMs) == "number" and _nMs > 0) and math.min(_nMs, 5000) or 0
  Bridge.Log("loopback lag " .. s.nLoopLagMs .. " ms")
end

Bridge.GetLoopLagMs = function()
  return s.nLoopLagMs or 0
end

-- Co-op menu "Test join" (loopback only); the park manager takes the request on its next Advance.
Bridge.RequestTestJoin = function()
  s.bTestJoin = s.bLoopback == true
end

Bridge.TakeTestJoin = function()
  local bRequested = s.bTestJoin == true
  s.bTestJoin = false
  return bRequested
end

-- One guest by Steam ID (nil = all of them). Requests add up until the park manager takes them.
Bridge.RequestResync = function(_sId)
  if s.sRole ~= "host" or s.bPeerConnected ~= true then
    return
  end
  for nSlot, tPlayer in pairs(s.tPlayers or {}) do
    if nSlot > 0 and (_sId == nil or _sId == tPlayer.sId) then
      s.tResync = s.tResync or {}
      s.tResync[nSlot] = tPlayer.sId
    end
  end
end

Bridge.SetResyncRequestListener = function(_fn)
  s.fnOnResyncRequested = _fn
end

Bridge.IsGuestResyncPending = function()
  return s.bGuestResyncPending == true
end

Bridge.IsTransferring = function()
  return s.bTransfer == true
end

Bridge.IsLoading = function()
  return s.bLoading == true
end

-- Guest Co-op menu "Resync": asks the host for the join-time snapshot. Solo test: it loops back to this host.
-- Drops queued local pre-resync edits and suppresses outgoing zoo edits until the snapshot reloads (ANI-02).
Bridge.RequestHostResync = function()
  if (s.sRole == "client" and s.bPeerConnected == true) or s.bLoopback then
    if s.sRole == "client" and not s.bLoopback then
      s.bGuestResyncPending = true
      s.nGuestResyncAge = 0
      if s.fnOnResyncRequested ~= nil then
        pcall(s.fnOnResyncRequested)
      end
    end
    Bridge.SendPacket(c_nPresenceAvatar, nil, {k = "session", op = "resync_request"})
  end
end

-- Host: one guest's own Resync ask, at most one per c_nGuestResyncGap s per slot (the packet is the guest's to send).
Bridge.AllowGuestResync = function(_nSlot, _nNow)
  s.tGuestResyncAt = s.tGuestResyncAt or {}
  if _nNow - (s.tGuestResyncAt[_nSlot] or -1e9) < c_nGuestResyncGap then
    s.nGuestResyncRefused = (s.nGuestResyncRefused or 0) + 1
    return false
  end
  s.tGuestResyncAt[_nSlot] = _nNow
  s.nGuestResyncTaken = (s.nGuestResyncTaken or 0) + 1
  return true
end

-- Guest: the host's vehicle speed multiplier (percent) from its snapshot; nil = this player's own setting.
Bridge.SetHostVehSpeed = function(_nPct)
  s.nHostVehSpeed = _nPct
end

-- P2-2: true while the host hides every player's name tags (the host reads its own setting).
Bridge.GetHostHideTags = function()
  if s.sRole == "host" and not s.bLoopback then
    local p = Session().tPrefs
    return p ~= nil and p.host_hide_tags == true
  end
  if s.sRole == "client" or s.bLoopback then
    return s.bHostHideTags == true
  end
  return false
end

-- VEH-14: true while the host lets Guests (view-only role) take the driver seat (the host reads its own setting).
Bridge.GetGuestDrive = function()
  if s.sRole == "host" and not s.bLoopback then
    local p = Session().tPrefs
    return p ~= nil and p.guest_drive == true
  end
  return s.bHostGuestDrive == true
end

-- P2-3: the host's on-foot walk speed (percent); nil = this player's own setting (host, or not in a room).
Bridge.GetHostWalkSpeed = function()
  if s.sRole == "client" or s.bLoopback then
    return s.nHostWalkSpeed
  end
  return nil
end

-- FEAT-01: the host's on-foot step height (cm, 20..100); nil = this player's own setting.
Bridge.GetHostStepHeightCm = function()
  if s.sRole == "client" or s.bLoopback then
    return s.nHostStepHeight
  end
  return nil
end

-- FEAT-03: the host's jump gravity (percent, 25..200); nil = this player's own setting.
Bridge.GetHostJumpGravity = function()
  if s.sRole == "client" or s.bLoopback then
    return s.nHostJumpGravity
  end
  return nil
end

Bridge.GetHostVehSpeed = function()
  if s.sRole == "client" or s.bLoopback then
    return s.nHostVehSpeed
  end
  return nil
end

-- Players whose zoo misses an edit; a fresh save of the host's zoo ends that. nil = every guest.
Bridge.MarkRepair = function(_nSlot)
  s.tRepair = s.tRepair or {}
  for nSlot, tPlayer in pairs(s.tPlayers or {}) do
    if nSlot > 0 and (_nSlot == nil or _nSlot == nSlot) then
      s.tRepair[nSlot] = tPlayer.sId
    end
  end
end

Bridge.ClearRepair = function(_nSlot)
  if s.tRepair ~= nil then
    s.tRepair[_nSlot] = nil
  end
  if s.tViewerEdits ~= nil then
    s.tViewerEdits[_nSlot] = nil
  end
end

Bridge.NeedsRepair = function(_nSlot)
  local tPlayer = s.tPlayers and s.tPlayers[_nSlot]
  return s.tRepair ~= nil and tPlayer ~= nil and s.tRepair[_nSlot] == tPlayer.sId
end

-- Guests' edits this host could not apply: its zoo lacks them, so a Resync would remove them from the guests.
Bridge.NoteHostMissing = function(_nSlot, _sWhat)
  s.tHostMissing = s.tHostMissing or {}
  if #s.tHostMissing < 50 then
    table.insert(s.tHostMissing, {sName = Bridge.GetPlayerName(_nSlot) or "A friend", sWhat = _sWhat})
  end
end

Bridge.GetHostMissing = function()
  return s.tHostMissing or {}
end

Bridge.ClearHostMissing = function()
  s.tHostMissing = nil
end

-- Host: that guest's zoo holds builds of its own from when it was a viewer.
Bridge.NoteViewerEdit = function(_nSlot)
  local tPlayer = s.tPlayers and s.tPlayers[_nSlot]
  if tPlayer ~= nil and tPlayer.sRole == "viewer" then
    s.tViewerEdits = s.tViewerEdits or {}
    s.tViewerEdits[_nSlot] = tPlayer.sId
  end
end

-- Those of them who are builders now, once.
Bridge.TakePromotedEditors = function()
  local tOut = nil
  for nSlot, sId in pairs(s.tViewerEdits or {}) do
    local tPlayer = s.tPlayers and s.tPlayers[nSlot]
    if tPlayer == nil or tPlayer.sId ~= sId then
      s.tViewerEdits[nSlot] = nil
    elseif tPlayer.sRole == "builder" then
      s.tViewerEdits[nSlot] = nil
      tOut = tOut or {}
      tOut[nSlot] = true
    end
  end
  return tOut
end

-- The requested players still in their slots: {[slot] = player}, or nil.
Bridge.TakeResync = function()
  local tOut = nil
  for nSlot, sId in pairs(s.tResync or {}) do
    local tPlayer = s.tPlayers and s.tPlayers[nSlot]
    if s.sRole == "host" and tPlayer ~= nil and tPlayer.sId == sId then
      tOut = tOut or {}
      tOut[nSlot] = tPlayer
    end
  end
  s.tResync = nil
  return tOut
end

-- version.dll reports the Explore hotkey (` key); presence.lua takes it on its next frame.
Bridge.TakeExploreHotkey = function()
  local nBeat = s.nExploreHotkeyBeat
  s.nExploreHotkeyBeat = nil
  return nBeat ~= nil and s.t ~= nil and s.t[c_nSlotBeat] - nBeat <= 10
end

Bridge.GetModVersion = function()
  return c_sModVersion
end

-- Runs fn with debug.traceback (when available) and records any Lua error in version.dll's crash context.
Bridge.Xpcall = function(_sTag, _fn, ...)
  if type(_fn) ~= "function" then
    return false, "not a function"
  end
  local sTag = tostring(_sTag or "lua")
  local fnErr = function(_err)
    local sErr = tostring(_err)
    if type(debug) == "table" and type(debug.traceback) == "function" then
      return debug.traceback(sErr, 2)
    end
    return sErr
  end
  local bOk, r1, r2, r3
  if type(xpcall) == "function" then
    local tArgs = {...}
    bOk, r1, r2, r3 = xpcall(function()
      return _fn(table.unpack(tArgs))
    end, fnErr)
  else
    bOk, r1, r2, r3 = pcall(_fn, ...)
  end
  if not bOk then
    local sMsg = string.gsub(tostring(r1), "[\r\n]+", " | ")
    if #sMsg > 460 then
      sMsg = string.sub(sMsg, 1, 460)
    end
    Bridge.Log("ERROR [" .. sTag .. "]: " .. sMsg)
    Bridge.SendCommand("lua_error", {msg = sTag .. ": " .. sMsg})
    return false, r1
  end
  return true, r1, r2, r3
end

-- Keeps version.dll's SEH crash handler informed of active mode, scenario, tool, and mod version (deduplicated).
Bridge.SetCrashContext = function(_tCtx)
  if type(_tCtx) ~= "table" then
    return
  end
  s.tLastCrashCtx = s.tLastCrashCtx or {}
  local tSend = {}
  local bChanged = false
  for _, k in ipairs({"ver", "mode", "scenario", "tool"}) do
    local v = _tCtx[k]
    if type(v) == "string" and s.tLastCrashCtx[k] ~= v then
      s.tLastCrashCtx[k] = v
      tSend[k] = v
      bChanged = true
    end
  end
  if bChanged then
    Bridge.SendCommand("crash_ctx", tSend)
  end
end

-- Tells version.dll's crash report what work is in flight ("in_flight: building friend avatar (set 0.3 s before the
-- crash)"). Not cleared: the report prints its age, so a stale entry reads as "not what killed it". Same text again
-- is only re-sent after 30 calls, so a per-frame call stays cheap.
Bridge.SetBusy = function(_sWhat)
  if type(_sWhat) ~= "string" then
    return
  end
  s.nBusyCalls = (s.nBusyCalls or 0) + 1
  if s.sLastBusy == _sWhat and s.nBusyCalls < 30 then
    return
  end
  s.sLastBusy = _sWhat
  s.nBusyCalls = 0
  Bridge.SendCommand("crash_busy", {what = _sWhat})
end

-- version.dll runtime UI overlay build status (slot 8): 0 = building / no DLL, 1 = ready, -1 = failed.
Bridge.GetUiOverlayStatus = function()
  return s.t ~= nil and (s.t[c_nSlotUiOverlay] or 0) or 0
end

Bridge.IsAllowedGameMode = function(_sMode)
  return type(_sMode) == "string" and c_tAllowedModes[_sMode] == true
end

Bridge.GetHostGameMode = function()
  return (type(s.sHostMode) == "string" and c_tAllowedModes[s.sHostMode]) and s.sHostMode or "Sandbox"
end

Bridge.GetHostScenarioCode = function()
  return s.sHostScenario
end

Bridge.GetHostDifficulty = function()
  return s.sHostDifficulty
end

Bridge.GetHostIsWildArea = function()
  return s.bHostWildArea == true
end

Bridge.SetGuestWorld = function(_bGuest)
  s.bGuestWorld = (_bGuest == true and not s.bLoopback)
end

Bridge.HasHostZoo = function()
  return s.bGuestWorld == true
end

Bridge.IsGuestWorld = function()
  return s.sRole == "client" or s.bGuestWorld == true
end

Bridge.GetVersionMismatch = function()
  local _, sMismatch = next(s.tVersionMismatch or {})
  return sMismatch
end

-- Newest avatar packet of each remote player: slot -> table (unvalidated).
Bridge.GetCachedPeerAvatars = function()
  return s.tPeerAvatars or {}
end

Bridge.ClearCachedPeerAvatar = function()
  s.tPeerAvatars = nil
end

Bridge.IsApplying = function()
  return s.bApplying
end

-- Mirrors g_IsApplyingRemoteAction in the DLL (lines are processed in order, so the guard brackets
-- exactly the messages written while applying). Reference-counted so nested applies (e.g. a 1 Hz ledger
-- or 10 Hz physics packet arriving while a multi-frame remote build is committing) never clear the outer guard.
Bridge.BeginApply = function()
  s.nApplyDepth = (s.nApplyDepth or 0) + 1
  if s.nApplyDepth == 1 then
    s.bApplying = true
    Bridge.SendCommand("apply_begin")
  end
end

Bridge.EndApply = function()
  local n = (s.nApplyDepth or (s.bApplying and 1 or 0)) - 1
  if n < 0 then
    n = 0
  end
  s.nApplyDepth = n
  if n == 0 then
    if s.bApplying then
      s.bApplying = false
      Bridge.SendCommand("apply_end")
    end
    local tOut = s.tApplyOut
    s.tApplyOut = nil
    for _, t in ipairs(tOut or {}) do
      Bridge.SendPacket(t.nType, t.sFile, t.tData)
    end
  end
end

-- An edit that can only be the player's own (a vanilla tool told us about it): made during a remote apply, it is sent
-- when that apply ends.
Bridge.SendOwnEdit = function(_nType, _sFile, _tData)
  if not s.bApplying then
    return Bridge.SendPacket(_nType, _sFile, _tData)
  end
  s.tApplyOut = s.tApplyOut or {}
  if IsCounted(_nType) then
    _tData.b = _tData.b or Bridge.GetBase()
  end
  table.insert(s.tApplyOut, {nType = _nType, sFile = _sFile, tData = _tData})
  return true
end

-- Writes queued lines into the Lua -> DLL ring. What does not fit stays in s.sTx and goes out first next time: a
-- batch larger than the whole ring used to wait for room that could never exist. The DLL joins split lines.
Bridge.Flush = function(_bForce)
  local t = s.t
  if t == nil or s.sSid == nil or t[c_nSlotClaim] == 0 then
    return
  end
  if s.bNeedHello then
    s.bNeedHello = false
    table.insert(s.tOutLines, 1, Encode({cmd = "hello", sid = s.sSid}))
    table.insert(s.tOutLines, 2, Encode({cmd = "status"}))
    table.insert(s.tOutLines, 3, Encode({cmd = "prefs"}))
  end
  if s.nDropped ~= nil and #s.tOutLines < c_nMaxPendingLines then
    local nDropped = s.nDropped
    s.nDropped = nil
    Bridge.Log("bridge: " .. nDropped .. " outgoing line(s) dropped, the DLL was not reading")
  end
  local sTx = s.sTx or ""
  if #s.tOutLines == 0 and sTx == "" then
    if s.nSinceWrite < c_nHeartbeat and not _bForce then
      return
    end
    table.insert(s.tOutLines, Encode({cmd = "ack", n = "0"})) -- keep-alive for the DLL's liveness check
  end
  local nFree = c_nRing - (s.nOutHead - t[c_nSlotOutTail])
  if nFree <= 0 then
    return -- DLL is behind; retry next flush
  end
  -- Lines stay queued (and counted against c_nMaxPendingLines) while an earlier batch is still going out.
  if sTx == "" then
    sTx = table.concat(s.tOutLines, "\n") .. "\n"
    s.tOutLines = {}
  end
  local sText = string.sub(sTx, 1, nFree * 8)
  s.sTx = string.sub(sTx, nFree * 8 + 1)
  sText = sText .. string.rep("\n", (8 - #sText % 8) % 8)
  local nSlots = #sText // 8
  for i = 0, nSlots - 1 do
    t[c_nOutData + (s.nOutHead + i) % c_nRing] = Pack8(sText, i * 8 + 1)
  end
  s.nOutHead = s.nOutHead + nSlots
  t[c_nSlotOutHead] = s.nOutHead -- published after the data
  s.nSinceWrite = 0
end

-- Returns new messages: {sKind = "event", tData = {...}} or
-- {sKind = "packet", nType = n, sFile = <path or nil>, tData = {...}}.
Bridge.Receive = function()
  local tOut = {}
  local t = s.t
  if t == nil or s.sSid == nil then
    return tOut
  end
  local nHead = t[c_nSlotInHead]
  if nHead == s.nInTail then
    return tOut
  end
  local tChunks = {s.sRx}
  while s.nInTail < nHead do
    table.insert(tChunks, Unpack8(t[c_nInData + s.nInTail % c_nRing]))
    s.nInTail = s.nInTail + 1
  end
  t[c_nSlotInTail] = s.nInTail
  local sData = table.concat(tChunks)
  local nLast = 0
  for sLine, nEnd in string.gmatch(sData, "([^\n]*)\n()") do
    nLast = nEnd
    if string.sub(sLine, 1, 1) == "{" then
      local tData = Decode(sLine)
      if tData ~= nil then
        table.insert(tOut, {sKind = "event", tData = tData})
      end
    elseif sLine ~= "" then
      -- "<type>@<slot>": the guest it came from, as stamped by the host; a plain type is the host's own.
      local sType, sSender, sFile, sJson = string.match(sLine, "^(%d+)@?(%d*) (%S+) (.*)$")
      local tData = sJson and Decode(sJson)
      if tData ~= nil then
        table.insert(tOut, {
          sKind = "packet",
          nType = tonumber(sType),
          nSender = tonumber(sSender) or 0,
          sFile = sFile ~= "-" and (c_sEnginePrefix .. sFile) or nil,
          tData = tData,
        })
      end
    end
  end
  s.sRx = nLast > 0 and string.sub(sData, nLast) or sData
  return tOut
end

-- Per-frame pump: heartbeat, receive, throttled flush. Returns received messages.
Bridge.Update = function(_nDeltaTime)
  local t = s.t
  if t == nil then
    return {}
  end
  t[c_nSlotBeat] = t[c_nSlotBeat] + 1
  if s.sSid == nil or t[c_nSlotClaim] == 0 then
    return {}
  end
  s.nSinceWrite = s.nSinceWrite + _nDeltaTime
  s.nFlushTimer = s.nFlushTimer + _nDeltaTime
  local tMessages = Bridge.Receive()
  if s.nFlushTimer >= c_nFlushInterval then
    s.nFlushTimer = 0
    Bridge.Flush(false)
  end
  return tMessages
end

-- ---- session state + dispatch (lives for the whole process, across park loads) -------------------

Bridge.GetRole = function()
  return s.sRole
end

Bridge.IsPeerConnected = function()
  return s.bPeerConnected
end

-- Live environments by prototype name (fed by the Environment.Init/Shutdown hook in the database module).
-- The main menu shows a real Sandbox park behind the start screen, AND in-zoo hub screens (Trade Center /
-- Animal Market / Research / Conservation Map) also activate StartScreenEnvironment while DarwinEnvironment
-- stays alive (Deactivate without Shutdown, NET-06). Only genuine returns to the main menu (no live park
-- environment, or explicit SetupHUDForReturnToStartScreen / ReturnToMainMenu -> MODE_HOME) leave the world.
local HasLiveParkEnvironment = function()
  for _, tEnv in pairs(s.tLiveEnvironments or {}) do
    if tEnv.sPrototype == "Environments.DarwinEnvironment" then
      return true
    end
  end
  return false
end

local IsBackgroundReturningHome = function()
  local bOk, sMode = pcall(function()
    local env = api.game and api.game.GetEnvironment and api.game.GetEnvironment()
    if env == nil or env.RequestInterface == nil then
      return nil
    end
    local bg = env:RequestInterface("Interfaces.IBackgroundWorldDataManager")
    if bg ~= nil and bg.GetInitialFrontendMode ~= nil then
      return bg:GetInitialFrontendMode()
    end
    return nil
  end)
  return bOk and sMode == "home"
end

local NotifyHostLeftWorld = function(_sReason)
  s.bGuestWorld = false
  if s.sRole == "host" and s.bPeerConnected and not s.bLoopback then
    Bridge.Log((_sReason or "host left world") .. ": telling friend to return to main menu")
    Bridge.SendPacket(c_nPresenceAvatar, nil, {k = "session", op = "host_left_world"})
  end
end

Bridge.IsInZooHub = function()
  return s.bInZooHub == true
end

Bridge.WasLastResumeFromHub = function()
  return s.bLastResumeFromHub == true
end

-- Called by SaveGuard when the player explicitly triggers a return to the main menu (Pause Menu, Career
-- fanfare, Save error, or Return to Main Menu from inside the Hub / Trade Center).
Bridge.NoteReturningToMainMenu = function()
  s.bReturningToMainMenu = true
  if Bridge.IsStartScreenActive() and s.bInZooHub == true then
    s.bInZooHub = false
    s.bReturningToMainMenu = false
    NotifyHostLeftWorld("host left world from hub")
  end
end

-- _sEvent: "Init" | "Activate" | "Deactivate" | "Shutdown". An environment counts as active from Init or
-- Activate until Deactivate or Shutdown.
Bridge.NoteEnvironment = function(_tEnvironment, _sPrototypeModule, _sEvent)
  s.tLiveEnvironments = s.tLiveEnvironments or {}
  if _sEvent == "Shutdown" then
    s.tLiveEnvironments[_tEnvironment] = nil
    if _sPrototypeModule == "Environments.DarwinEnvironment" then
      s.bInZooHub = false
    elseif _sPrototypeModule == "Environments.StartScreenEnvironment" then
      Bridge.Detach()
    end
  else
    s.tLiveEnvironments[_tEnvironment] = {sPrototype = _sPrototypeModule, bActive = _sEvent ~= "Deactivate"}
  end
  if _sPrototypeModule == "Environments.DarwinEnvironment" and (_sEvent == "Init" or _sEvent == "Activate") then
    s.bLastResumeFromHub = (_sEvent == "Activate") and (s.bInZooHub == true) or false
    s.bInZooHub = false
    s.bReturningToMainMenu = false
    return
  end
  -- Returning to the main menu unloads/leaves the host's world, restoring normal saving/autosaving for solo play.
  -- Entering an in-zoo hub screen (Trade Center / Animal Market / Research / Conservation Map) activates
  -- StartScreenEnvironment while DarwinEnvironment stays alive and MODE_HOME was NOT requested: keep the session!
  if _sPrototypeModule == "Environments.StartScreenEnvironment" and _sEvent == "Activate" then
    local bParkAlive = HasLiveParkEnvironment()
    local bReturningHome = (s.bReturningToMainMenu == true) or IsBackgroundReturningHome()
    local bInZooHub = bParkAlive and not bReturningHome
    s.bInZooHub = bInZooHub
    if bInZooHub then
      Bridge.Log("in-zoo hub opened (DarwinEnvironment still alive): keeping session and guest world intact")
      return
    end
    s.bReturningToMainMenu = false
    -- At the main menu we are never inside a host's park (resets stale bGuestWorld across rejoins, NET-03).
    NotifyHostLeftWorld("host left world")
  end
end

-- The live start-screen environment (main menu), or nil while a park is up.
Bridge.GetStartScreenEnvironment = function()
  for tEnvironment, tEnv in pairs(s.tLiveEnvironments or {}) do
    if tEnv.sPrototype == "Environments.StartScreenEnvironment" and tEnv.bActive then
      return tEnvironment
    end
  end
  return nil
end

Bridge.IsStartScreenActive = function()
  return Bridge.GetStartScreenEnvironment() ~= nil
end

-- A guest who joined from the main menu has no park manager to load the host's zoo; pz2coop.ui.lua
-- takes the received file from here and loads it through the start screen.
Bridge.TakeMenuLoad = function()
  local sFile = s.sMenuLoad
  s.sMenuLoad = nil
  return sFile
end

Bridge.TakeAutotestPlan = function()
  local sPlan = s.sAutotestPlan
  s.sAutotestPlan = nil
  return sPlan
end

Bridge.TakeAutotestEvalHex = function()
  local sHex = s.sAutotestEvalHex
  s.sAutotestEvalHex = nil
  return sHex
end

-- The park manager registers while a park is loaded; nil = messages are only logged.
Bridge.SetHandler = function(_fnHandler)
  s.fnHandler = _fnHandler
  if _fnHandler ~= nil then
    s.bLoading = false
    s.bHeldInReady = s.tHeldIn ~= nil -- the host's zoo is up; Pump hands the waiting edits over
    if s.tHeldIn == nil then
      s.bGuestResyncPending = false
      s.nGuestResyncAge = 0
      s.tBaseFloor = nil
    end
  end
end

local DropHeldIn = function(_sWhy)
  if s.tHeldIn ~= nil and #s.tHeldIn > 0 then
    Bridge.Log("join: " .. #s.tHeldIn .. " waiting edit(s) dropped (" .. _sWhy .. ")")
  end
  s.tHeldIn = nil
  s.bHeldInReady = false
  s.bTransfer = false
  s.bLoading = false
  s.bGuestResyncPending = false
  s.nGuestResyncAge = 0
  s.tBaseFloor = nil
end

-- Details for the co-op screen (pz2coop.ui.lua); role/connected stay in s.sRole / s.bPeerConnected.
-- ponytail: lives in the bridge state so it survives module reloads like the rest of the session.
local DefaultPrefs = function()
  return {
    veh_speed = 100,
    veh_free_roam = true,
    veh_auto_gates = true,
    walk_speed = 100,
    step_height = 32,
    jump_gravity = 100,
    cam_view = "last",
    cam_shoulder = "right",
    sprint_fov = true,
    name_tags = "always",
    hud_ping = "off",
    notifications = "all",
    visitor_cap = 200,
    mob_sync = true,
    host_hide_tags = false,
    guest_drive = false,
    default_privacy = "friends",
    default_role = "friends_builder",
    speed_control = "builders",
    sky_control = "builders",
  }
end

Session = function()
  s.tSession = s.tSession or {sPrivacy = "friends", tFriends = {}, bFriendsAvailable = false, tInvited = {},
    tAvatars = {}, tPrefs = DefaultPrefs()}
  if s.tSession.tPrefs == nil then
    s.tSession.tPrefs = DefaultPrefs()
  end
  return s.tSession
end

local c_tQuietEvents = {status = true, friends = true, prefs = true, invited = true, avatar = true, save_progress = true,
  send_progress = true, hotkey_explore = true}

local c_nJoiningTimeout = 25.0       -- lobby joined, waiting for P2P peer_connected
local c_nWaitZooTimeout = 45.0       -- connected, waiting for SAVE_BEGIN / first save chunk
local c_nDownloadStallTimeout = 30.0 -- downloading save with zero chunk progress

local SetHostJoinStage = function(_nMaskOrSlot, _sStage, _bIsMask, _nPct, _nBytes)
  if _nMaskOrSlot == nil then
    if _sStage == nil then
      s.tHostJoin = nil
    end
    return
  end
  s.tHostJoin = s.tHostJoin or {}
  local ApplySlot = function(_nSlot)
    if _sStage == nil then
      s.tHostJoin[_nSlot] = nil
    else
      local tCur = s.tHostJoin[_nSlot]
      local nAge = (tCur ~= nil and tCur.sStage == _sStage) and (tCur.nAge or 0) or 0
      s.tHostJoin[_nSlot] = {
        sStage = _sStage,
        nPct = _nPct or (tCur and tCur.nPct) or 0,
        nBytes = _nBytes or (tCur and tCur.nBytes) or 0,
        nAge = nAge,
      }
    end
  end
  if _bIsMask then
    for nSlot = 1, 31 do
      if (_nMaskOrSlot & (1 << nSlot)) ~= 0 then
        ApplySlot(nSlot)
      end
    end
  else
    ApplySlot(_nMaskOrSlot)
  end
end

local SetPlayers = function(_tData)
  local tPlayers = {}
  for _, t in ipairs(type(_tData.list) == "table" and _tData.list or {}) do
    if type(t) == "table" and type(t.slot) == "number" and type(t.role) == "string" then
      tPlayers[t.slot] = {nSlot = t.slot, sRole = t.role, sId = tostring(t.id), sName = tostring(t.name)}
      Session().tInvited[tostring(t.id)] = nil -- the invite was used: offer Invite again after they leave
    end
  end
  for nSlot in pairs(s.tPeerAvatars or {}) do
    local tOld = s.tPlayers and s.tPlayers[nSlot]
    if nSlot ~= 0 and (tPlayers[nSlot] == nil or (tOld ~= nil and tOld.sId ~= tPlayers[nSlot].sId)) then
      s.tPeerAvatars[nSlot] = nil -- left, or the slot has a new owner
    end
  end
  for nSlot in pairs(s.tRx or {}) do
    local tOld = s.tPlayers and s.tPlayers[nSlot]
    if nSlot ~= 0 and (tPlayers[nSlot] == nil or (tOld ~= nil and tOld.sId ~= tPlayers[nSlot].sId)) then
      s.tRx[nSlot] = nil -- its count starts again
      if s.fnOnForget ~= nil then
        s.fnOnForget(nSlot)
      end
    end
  end
  local tOldSelf = s.tPlayers and s.tPlayers[s.nSelfSlot or -1]
  s.tPlayers = tPlayers
  s.nSelfSlot = tonumber(_tData.self)
  local tSelf = tPlayers[s.nSelfSlot or -1]
  if tOldSelf ~= nil and tSelf ~= nil and tOldSelf.nSlot == tSelf.nSlot and tOldSelf.sRole ~= tSelf.sRole and s.fnHandler ~= nil then
    s.fnHandler({sKind = "event", tData = {event = "role_changed", role = tSelf.sRole}})
  end
end

local TrackSession = function(_tEvent)
  local sEvent = _tEvent.event
  local tSession = Session()
  if sEvent == "room_code" then
    s.sRole = "host"
    s.tHostMissing, s.tRepair, s.tHostJoin = nil, nil, nil
    ResetCounts()
    tSession.sCode = "PZ-" .. tostring(_tEvent.code)
    tSession.sError = nil
    tSession.sDisconnectReason = nil
  elseif sEvent == "lobby_joined" then
    s.sRole = "client"
    s.nClientPhaseAge, s.sClientWaitPhase = 0, nil
    ResetCounts()
    tSession.sError = nil
    tSession.sDisconnectReason = nil
    tSession.tZoo = nil
  elseif sEvent == "players" then
    SetPlayers(_tEvent)
  elseif sEvent == "peer_connected" then
    s.bPeerConnected = true
    s.nClientPhaseAge, s.sClientWaitPhase = 0, nil
  elseif sEvent == "peer_disconnected" and _tEvent.connected == true then
    -- Host: one guest left, the others are still here.
    local nSlot = tonumber(_tEvent.slot)
    if nSlot ~= nil then
      (s.tPeerAvatars or {})[nSlot] = nil;
      (s.tVersionMismatch or {})[nSlot] = nil
      if s.tHostJoin ~= nil then
        s.tHostJoin[nSlot] = nil
      end
    end
    if tSession.sPartnerId == _tEvent.id then
      tSession.sPartner = nil -- the next status names another guest
      tSession.nPing = nil
    end
  elseif sEvent == "peer_disconnected" then
    DropHeldIn("peer disconnected")
    s.bPeerConnected = false
    s.tPeerAvatars = nil
    s.tVersionMismatch = nil
    s.tHostJoin = nil
    s.sHostMode = nil
    s.sHostScenario = nil
    s.sHostDifficulty = nil
    s.bHostWildArea = false
    s.nHostVehSpeed = nil
    s.bHostHideTags = nil
    s.bHostGuestDrive = nil
    s.nHostWalkSpeed = nil
    s.nHostStepHeight = nil
    s.nHostJumpGravity = nil
    tSession.sPartner = nil
    tSession.nPing = nil
    tSession.tZoo = nil
  elseif sEvent == "left" then
    DropHeldIn("left the session")
    s.sMenuLoad = nil
    s.nClientPhaseAge, s.sClientWaitPhase = 0, nil
    s.tPlayers, s.nSelfSlot = nil, nil
    s.bLoopback = false
    s.bPeerConnected = false
    s.tPeerAvatars = nil
    s.tHostJoin = nil
    s.nHostVehSpeed = nil
    s.bHostHideTags = nil
    s.bHostGuestDrive = nil
    s.nHostWalkSpeed = nil
    s.nHostStepHeight = nil
    s.nHostJumpGravity = nil
    s.sRole = "none"
    s.tVersionMismatch = nil
    s.sHostMode = nil
    s.sHostScenario = nil
    s.sHostDifficulty = nil
    s.bHostWildArea = false
    tSession.sCode = nil
    tSession.sPartner = nil
    tSession.nPing = nil
    tSession.tInvited = {}
    tSession.tZoo = nil
  elseif sEvent == "status" then
    s.sRole = _tEvent.role or "none"
    s.bPeerConnected = _tEvent.connected == true
    tSession.sCode = _tEvent.room_code and ("PZ-" .. _tEvent.room_code) or nil
    tSession.sPrivacy = _tEvent.privacy or tSession.sPrivacy
    tSession.sSelf = _tEvent.self_name
    tSession.sPartner = _tEvent.partner_name
    tSession.sSelfId = _tEvent.self_id
    tSession.sPartnerId = _tEvent.partner_id
    tSession.nPing = _tEvent.ping
    tSession.bWeakLink = _tEvent.weak == true
    tSession.bPending = _tEvent.pending == true
    tSession.nMaxPlayers = tonumber(_tEvent.max_players)
    tSession.nMaxBuilders = tonumber(_tEvent.max_builders)
    tSession.sRecentCrash = type(_tEvent.recent_crash) == "string" and _tEvent.recent_crash ~= "" and _tEvent.recent_crash or nil
    tSession.sRecentCrashSummary = type(_tEvent.recent_crash_summary) == "string" and _tEvent.recent_crash_summary or nil
  elseif sEvent == "prefs" then
    tSession.bStreamer = _tEvent.streamer == true
    tSession.bHudCode = _tEvent.hud_code == true
    tSession.tBans = type(_tEvent.bans) == "table" and _tEvent.bans or {}
    local p = tSession.tPrefs or DefaultPrefs()
    tSession.tPrefs = p
    if type(_tEvent.veh_speed) == "number" then p.veh_speed = _tEvent.veh_speed end
    if _tEvent.veh_free_roam ~= nil then p.veh_free_roam = _tEvent.veh_free_roam == true end
    if _tEvent.veh_auto_gates ~= nil then p.veh_auto_gates = _tEvent.veh_auto_gates == true end
    if type(_tEvent.walk_speed) == "number" then p.walk_speed = _tEvent.walk_speed end
    if type(_tEvent.step_height) == "number" and _tEvent.step_height == _tEvent.step_height and
        _tEvent.step_height ~= math.huge and _tEvent.step_height ~= -math.huge then
      p.step_height = math.max(20, math.min(100, math.floor(_tEvent.step_height + 0.5)))
    end
    if type(_tEvent.jump_gravity) == "number" and _tEvent.jump_gravity == _tEvent.jump_gravity and
        _tEvent.jump_gravity ~= math.huge and _tEvent.jump_gravity ~= -math.huge then
      p.jump_gravity = math.max(25, math.min(200, math.floor(_tEvent.jump_gravity + 0.5)))
    end
    if type(_tEvent.cam_view) == "string" then p.cam_view = _tEvent.cam_view end
    if type(_tEvent.cam_shoulder) == "string" then p.cam_shoulder = _tEvent.cam_shoulder end
    if _tEvent.sprint_fov ~= nil then p.sprint_fov = _tEvent.sprint_fov == true end
    if type(_tEvent.name_tags) == "string" then p.name_tags = _tEvent.name_tags end
    if type(_tEvent.hud_ping) == "string" then p.hud_ping = _tEvent.hud_ping end
    if type(_tEvent.notifications) == "string" then p.notifications = _tEvent.notifications end
    if type(_tEvent.visitor_cap) == "number" then p.visitor_cap = _tEvent.visitor_cap end
    if _tEvent.mob_sync ~= nil then p.mob_sync = _tEvent.mob_sync == true end
    if _tEvent.host_hide_tags ~= nil then p.host_hide_tags = _tEvent.host_hide_tags == true end
    if _tEvent.guest_drive ~= nil then p.guest_drive = _tEvent.guest_drive == true end
    if type(_tEvent.default_privacy) == "string" then p.default_privacy = _tEvent.default_privacy end
    if type(_tEvent.default_role) == "string" then p.default_role = _tEvent.default_role end
    if type(_tEvent.speed_control) == "string" then p.speed_control = _tEvent.speed_control end
    if type(_tEvent.sky_control) == "string" then p.sky_control = _tEvent.sky_control end
  elseif sEvent == "update" then
    -- Newest released version from latest.json (version.dll update_check.cpp); "" = check failed.
    tSession.sLatestVersion = type(_tEvent.latest) == "string" and _tEvent.latest or ""
  elseif sEvent == "report_info" then
    -- Issue Reporter data (version.dll bug_report.cpp): log size, newest crash log, recent screenshots + thumbnails.
    tSession.tReportInfo = {
      logsKb = tonumber(_tEvent.logs_kb) or 0,
      crash = type(_tEvent.crash) == "string" and _tEvent.crash or "",
      shots = type(_tEvent.shots) == "table" and _tEvent.shots or {},
    }
  elseif sEvent == "report_clip" then
    -- Windows clipboard for the Issue Reporter's Ctrl+V (UI-05), percent-encoded UTF-8; seq tells the UI it is new.
    local sText = type(_tEvent.text) == "string" and _tEvent.text or ""
    if string.find(sText, "[^%w%%%-%._~]") ~= nil then
      sText = ""
    end
    local nSeq = ((tSession.tReportClip or {}).seq or 0) + 1
    tSession.tReportClip = {seq = nSeq, text = sText}
    Bridge.Log("reporter: clipboard paste " .. #sText .. " bytes")
  elseif sEvent == "report_result" then
    tSession.tReportResult = {
      ok = _tEvent.ok == true,
      url = type(_tEvent.url) == "string" and _tEvent.url or "",
      error = type(_tEvent.error) == "string" and _tEvent.error or "",
    }
  elseif sEvent == "friends" then
    tSession.bFriendsAvailable = _tEvent.available == true
    tSession.tFriends = type(_tEvent.list) == "table" and _tEvent.list or {}
  elseif sEvent == "avatar" then
    -- 32x32 Steam picture as base64 RGB; pz2coop.ui.lua hands each to the UI once.
    if type(_tEvent.rgb) == "string" and type(_tEvent.size) == "number" then
      tSession.tAvatars[tostring(_tEvent.id)] = {nSize = _tEvent.size, sRgb = _tEvent.rgb}
    end
  elseif sEvent == "save_fence" then
    if tonumber(_tEvent.n) == s.nFence and s.tFenceIn == nil then
      s.tFenceIn = {}
    end
  elseif sEvent == "save_progress" then
    s.nHeldInAge = 0 -- still arriving
    s.nClientPhaseAge = 0
    -- Guest: the host's park arriving chunk by chunk (version.dll file_bridge.cpp).
    tSession.tZoo = {nGot = tonumber(_tEvent.got) or 0, nTotal = tonumber(_tEvent.total) or 0,
      nBytes = tonumber(_tEvent.bytes) or 0, bReceived = false}
  elseif sEvent == "send_progress" then
    local nTo = tonumber(_tEvent.to) or 0
    local nSent = tonumber(_tEvent.sent) or 0
    local nTotal = tonumber(_tEvent.total) or 1
    local nBytes = tonumber(_tEvent.bytes) or 0
    local nPct = nTotal > 0 and math.floor(100 * nSent / nTotal) or 0
    SetHostJoinStage(nTo, "sending", true, nPct, nBytes)
  elseif sEvent == "save_send_failed" then
    SetHostJoinStage(tonumber(_tEvent.to) or 0, nil, true)
    tSession.sError = "save_send_failed"
  elseif sEvent == "guest_loading" then
    local nSlot = tonumber(_tEvent.slot)
    if nSlot ~= nil and nSlot > 0 then
      SetHostJoinStage(nSlot, "loading", false, 100)
    end
  elseif sEvent == "invite_join" then
    if type(_tEvent.lobby) == "string" and _tEvent.lobby ~= "" then
      s.sPendingInviteLobby = _tEvent.lobby
    end
  elseif sEvent == "invited" then
    tSession.tInvited[tostring(_tEvent.id)] = true
  elseif sEvent == "hotkey_explore" then
    -- Stamped with the frame heartbeat so a press during a loading screen does not fire once the park opens.
    s.nExploreHotkeyBeat = s.t and s.t[c_nSlotBeat]
  elseif sEvent == "autotest" then
    s.sAutotestPlan = tostring(_tEvent.plan or "full")
    s.sAutotestEvalHex = type(_tEvent.code_hex) == "string" and _tEvent.code_hex or nil
  elseif sEvent == "error" then
    tSession.sError = tostring(_tEvent.code)
  end
  tSession.nVersion = (tSession.nVersion or 0) + 1
  if not c_tQuietEvents[sEvent] then
    Bridge.Log("event " .. tostring(sEvent) .. " -> role=" .. s.sRole .. " connected=" .. tostring(s.bPeerConnected))
  end
end

Bridge.GetSession = function()
  return Session()
end

Bridge.GetPrefs = function()
  return Session().tPrefs
end

Bridge.ResetPrefsLocal = function()
  local tSession = Session()
  tSession.bStreamer = false
  tSession.bHudCode = false
  tSession.tPrefs = DefaultPrefs()
  return tSession.tPrefs
end

-- True while a Sandbox/Challenge park runs its sync manager (co-op is offered only then).
Bridge.SetSyncedPark = function(_bSynced)
  s.bSyncedPark = _bSynced == true
end

Bridge.IsSyncedPark = function()
  return s.bSyncedPark == true
end

Bridge.SetHostJoinStage = function(_nMaskOrSlot, _sStage, _bIsMask, _nPct, _nBytes)
  SetHostJoinStage(_nMaskOrSlot, _sStage, _bIsMask == true, _nPct, _nBytes)
end

Bridge.GetHostJoinStage = function(_nSlot)
  return s.tHostJoin and s.tHostJoin[_nSlot] or nil
end

Bridge.GetActiveHostJoin = function()
  if s.tHostJoin == nil then
    return nil
  end
  for nSlot = 1, 31 do
    local t = s.tHostJoin[nSlot]
    if t ~= nil then
      return {
        slot = nSlot,
        name = Bridge.GetPlayerName(nSlot) or "A friend",
        stage = t.sStage,
        pct = t.nPct or 0,
        bytes = t.nBytes or 0,
        secs = math.floor(t.nAge or 0),
      }
    end
  end
  return nil
end

Bridge.SetDisconnectReason = function(_sReason)
  local tSession = Session()
  tSession.sDisconnectReason = type(_sReason) == "string" and _sReason ~= "" and _sReason or nil
  tSession.nVersion = (tSession.nVersion or 0) + 1
end

Bridge.ClearDisconnectReason = function()
  local tSession = Session()
  if tSession.sDisconnectReason ~= nil then
    tSession.sDisconnectReason = nil
    tSession.nVersion = (tSession.nVersion or 0) + 1
  end
end

Bridge.TakePendingInviteLobby = function()
  local sLobby = s.sPendingInviteLobby
  s.sPendingInviteLobby = nil
  return sLobby
end

Bridge.InjectMsgForTest = function(_tMsg)
  s.tLoopIn = s.tLoopIn or {}
  table.insert(s.tLoopIn, _tMsg)
end

-- ---- players and roles (the host's DLL checks packet types; kinds inside the JSON are checked here) ------------
Bridge.GetPlayers = function()
  return s.tPlayers or {}, s.nSelfSlot
end

-- False once the player list no longer has this slot, or gives it to another Steam ID.
Bridge.IsPlayerHere = function(_nSlot, _sId)
  local tPlayers = s.tPlayers or {}
  if _nSlot == 0 or s.bLoopback or next(tPlayers) == nil then
    return true
  end
  local t = tPlayers[_nSlot]
  return t ~= nil and (_sId == nil or t.sId == _sId)
end

Bridge.GetPlayerName = function(_nSlot)
  local t = s.tPlayers and s.tPlayers[_nSlot]
  if t ~= nil and t.sName ~= "" and t.sName ~= "nil" then
    return t.sName
  end
  local sPartner = Bridge.GetSession().sPartner
  if sPartner == nil or sPartner == "" then
    return nil
  end
  -- Only fall back to the single-partner status name when no other slot already claims it.
  if s.tPlayers ~= nil then
    for nOther, tOther in pairs(s.tPlayers) do
      if nOther ~= _nSlot and tOther.sName == sPartner then
        return nil
      end
    end
  end
  return sPartner
end

local c_tHostTypes = {[c_nSaveChunkData] = true, [c_nSaveLoadCommit] = true, [c_nPlayerList] = true, [c_nSaveBegin] = true,
  [c_nLedgerSync] = true, [0x31] = true}
local c_tHostKinds = {roster = true, crowd = true, mobs = true, ground = true, digest = true, phys_roster = true}
local c_tHostSessionOps = {rep = true, host_left_world = true, host_missing = true, base = true, relocate = true,
  hostflags = true, hostsky = true}
local c_tViewerKinds = {action = true, vehicle = true, avatar_req = true, phys_claim = true, phys_pose = true}

-- True when connected as a client whose assigned room role is "viewer" (Guest).
-- Strict Guests stay in Explore mode, cannot build or free-cam, and can ride vehicles only as passengers.
Bridge.SetStrictGuestOverride = function(_bVal)
  s.bStrictGuestOverride = _bVal
end

Bridge.IsStrictGuest = function()
  if s.bStrictGuestOverride ~= nil then
    return s.bStrictGuestOverride == true
  end
  if s.sRole ~= "client" then
    return false
  end
  local nSelf = s.nSelfSlot
  local tSelf = nSelf ~= nil and s.tPlayers and s.tPlayers[nSelf] or nil
  return tSelf ~= nil and tSelf.sRole == "viewer"
end

-- A Guest who may only ride as a passenger (VEH-14: the host can let Guests drive).
Bridge.MustRide = function()
  return Bridge.IsStrictGuest() and not Bridge.GetGuestDrive()
end

-- A guest's packet that only the host may send, or that its role does not allow, is dropped.
local IsAllowedFromSender = function(_tMsg)
  local nSender = _tMsg.nSender
  if nSender == nil or nSender == 0 then
    return true -- the host, or a solo-test loopback
  end
  local d = type(_tMsg.tData) == "table" and _tMsg.tData or {}
  if c_tHostTypes[_tMsg.nType] or c_tHostKinds[d.k] or (d.k == "session" and c_tHostSessionOps[d.op]) then
    return false
  end
  local tPlayer = s.tPlayers and s.tPlayers[nSender]
  if tPlayer ~= nil and tPlayer.sRole == "viewer" then
    local tPrefs = Session().tPrefs or {}
    local bAllowViewerSpeed = tPrefs.speed_control == "everyone"
    local bAllowViewerSky = tPrefs.sky_control == "everyone"
    return _tMsg.nType == c_nHandshakeHello or _tMsg.nType == c_nCursor or
      (_tMsg.nType == 0x13 and d.k == "vpose" and Bridge.GetGuestDrive()) or
      (_tMsg.nType == c_nPresenceAvatar and (d.k == nil or c_tViewerKinds[d.k] == true or
        (d.k == "session" and (d.op == "repair" or d.op == "unsent" or d.op == "drift" or d.op == "viewer_edit" or
          d.op == "guest_ready" or d.op == "resync_request" or (bAllowViewerSpeed and d.op == "speed") or
          (bAllowViewerSky and (d.op == "tod" or d.op == "sky"))))))
  end
  return true
end

Bridge.IsMessageAllowedFromSender = IsAllowedFromSender
local FailJoin = function(_sWhy, _sCode)
  DropHeldIn(_sWhy)
  s.sMenuLoad = nil
  s.nClientPhaseAge, s.sClientWaitPhase = 0, nil
  local sCode = type(_sCode) == "string" and _sCode ~= "" and _sCode or "zoo_transfer_failed"
  Bridge.Log("join failed (" .. sCode .. "): " .. _sWhy)
  local tError = {event = "error", code = sCode}
  TrackSession(tError)
  if s.fnHandler ~= nil then
    s.fnHandler({sKind = "event", tData = tError})
  end
  Bridge.SendCommand("leave")
end

-- Guest: SAVE_BEGIN from the host. A save for us follows, or was given up.
local OnSaveBegin = function(_tData)
  if s.sRole ~= "client" then
    return
  end
  if type(_tData) ~= "table" or _tData.op ~= "fail" then
    s.tHeldIn = s.tHeldIn or {}
    s.nHeldMark = #s.tHeldIn -- what waits for an earlier save stays until this one is complete
    s.nHeldInAge = 0
    s.tBaseFloor = nil
    s.bTransfer = true
  elseif s.bTransfer then
    s.bTransfer = false
    s.bGuestResyncPending = false
    s.nGuestResyncAge = 0
    s.tBaseFloor = nil
    if not (s.bGuestWorld or s.bLoading) then
      FailJoin("the host could not send its zoo")
      return
    end
    for i = #s.tHeldIn, s.nHeldMark + 1, -1 do
      if s.tHeldIn[i].nSender == s.nSelfSlot then
        table.remove(s.tHeldIn, i) -- our own edits came back, but the zoo they stand in stays
      end
    end
    s.bHeldInReady = not s.bLoading
  end
end

-- Guest: a complete save arrived. Held edits it contains are dropped: those from before its fence, the host's own
-- (the host holds its edits from the save on, so whatever came from it before the save is in it), and any pre-resync
-- own edits from a guest-initiated resync (ANI-02).
local OnSaveArrived = function()
  s.bViewerTold = false
  local tKeep, nDropPreResync = {}, 0
  for i = (s.bTransfer and s.nHeldMark or #(s.tHeldIn or {})) + 1, #(s.tHeldIn or {}) do
    local tMsg = s.tHeldIn[i]
    if (tMsg.nSender or 0) == 0 then
      -- host pre-save edit: already in the save
    elseif IsPreResyncHeld(tMsg) then
      nDropPreResync = nDropPreResync + 1
    else
      table.insert(tKeep, tMsg)
    end
  end
  if nDropPreResync > 0 then
    Bridge.Log("resync: dropped " .. nDropPreResync .. " pre-resync edit(s) on snapshot arrival")
  end
  s.tHeldIn = tKeep
  s.nHeldInAge = 0
  s.bHeldInReady = false
  s.bTransfer = false
  if s.fnHandler == nil or Bridge.IsStartScreenActive() then
    Bridge.BeginLoad() -- at the main menu, or still loading an earlier save; a park's manager does it itself
  end
end

-- Called every frame by the background task spawned in database.pz2coopluadatabase.lua.
Bridge.Pump = function(_nDeltaTime)
  local tMessages = Bridge.Update(_nDeltaTime)
  s.nLoopClock = (s.nLoopClock or 0) + (_nDeltaTime or 0)
  if s.tLoopIn ~= nil and #s.tLoopIn > 0 then
    -- Simulated one-way latency (Bridge.SetLoopLagMs, autotest only): each message waits nLoopLagMs after the
    -- first pump that saw it; order is kept, so a later message never overtakes an earlier one.
    local nLag = (s.nLoopLagMs or 0) / 1000
    local tKeep = {}
    for _, tMsg in ipairs(s.tLoopIn) do
      tMsg.nLoopDue = tMsg.nLoopDue or (s.nLoopClock + nLag)
      if #tKeep == 0 and tMsg.nLoopDue <= s.nLoopClock then
        table.insert(tMessages, tMsg)
      else
        table.insert(tKeep, tMsg)
      end
    end
    s.tLoopIn = tKeep
  end
  if not s.bAnnounced and Bridge.IsConnected() then
    s.bAnnounced = true
    Bridge.Log("Lua bridge connected (codec ok, table claimed)")
  end
  if s.sRole == "host" and s.tHostJoin ~= nil then
    for _, tJoin in pairs(s.tHostJoin) do
      tJoin.nAge = (tJoin.nAge or 0) + _nDeltaTime
    end
  end
  if s.sRole == "client" and not s.bGuestWorld and not s.bLoading and not s.bLoopback then
    local tZoo = Session().tZoo
    local sWait, nLimit, sCode, sWhy = nil, nil, nil, nil
    if not s.bPeerConnected then
      sWait, nLimit, sCode, sWhy = "joining", c_nJoiningTimeout, "connect_timeout",
        "could not connect to host within " .. c_nJoiningTimeout .. " s"
    elseif tZoo == nil and not s.bTransfer then
      sWait, nLimit, sCode, sWhy = "waitzoo", c_nWaitZooTimeout, "host_save_timeout",
        "host did not start sending its zoo within " .. c_nWaitZooTimeout .. " s"
    elseif tZoo ~= nil and not tZoo.bReceived then
      sWait, nLimit, sCode, sWhy = "download", c_nDownloadStallTimeout, "download_stalled",
        "zoo download stalled for " .. c_nDownloadStallTimeout .. " s"
    end
    if sWait == nil then
      s.sClientWaitPhase, s.nClientPhaseAge = nil, 0
    elseif sWait ~= s.sClientWaitPhase then
      s.sClientWaitPhase, s.nClientPhaseAge = sWait, 0
    else
      s.nClientPhaseAge = (s.nClientPhaseAge or 0) + _nDeltaTime
      if s.nClientPhaseAge > nLimit then
        FailJoin(sWhy, sCode)
      end
    end
  else
    s.sClientWaitPhase, s.nClientPhaseAge = nil, 0
  end
  if s.bGuestResyncPending and not s.bTransfer and not s.bLoading then
    s.nGuestResyncAge = (s.nGuestResyncAge or 0) + (_nDeltaTime or 0)
    if s.nGuestResyncAge > 8.0 then
      s.bGuestResyncPending = false
      s.nGuestResyncAge = 0
      Bridge.Log("resync: guest resync request timed out waiting for host snapshot")
    end
  end
  if s.tHeldIn ~= nil then
    s.nHeldInAge = s.nHeldInAge + _nDeltaTime
    if s.bHeldInReady and s.fnHandler ~= nil and not s.bTransfer then
      local tHeld = s.tHeldIn
      local tReplay, nDropPreResync = {}, 0
      for _, tMsg in ipairs(tHeld) do
        if IsPreResyncHeld(tMsg) then
          nDropPreResync = nDropPreResync + 1
        else
          table.insert(tReplay, tMsg)
        end
      end
      s.tHeldIn = nil
      s.bHeldInReady = false
      s.bGuestResyncPending = false
      s.nGuestResyncAge = 0
      s.tBaseFloor = nil
      if nDropPreResync > 0 then
        Bridge.Log("resync: dropped " .. nDropPreResync .. " stale pre-resync held edit(s) before first frame")
      end
      if #tReplay > 0 then
        Bridge.Log("join: zoo is up, applying " .. #tReplay .. " edit(s) received while it loaded")
      end
      for _, tMsg in ipairs(tReplay) do
        tMsg.bReplay = true
        Dispatch(tMsg)
      end
    elseif s.nHeldInAge > c_nJoinHoldTimeout then
      FailJoin("the zoo did not load in " .. c_nJoinHoldTimeout .. " s")
    end
  end
  for _, tMsg in ipairs(tMessages) do
    local bRefused = tMsg.sKind == "packet" and not IsAllowedFromSender(tMsg)
    local tHold = s.tHeldIn
    if s.sRole == "host" and not s.bLoopback then
      tHold = s.tFenceIn
    end
    local bHold = not bRefused and tHold ~= nil and tMsg.sKind == "packet" and IsZooEdit(tMsg.nType, tMsg.tData)
    if bRefused then
      s.nRefused = (s.nRefused or 0) + 1
      if s.nRefused <= 20 then
        Bridge.Log("refused packet type " .. tostring(tMsg.nType) .. " from player " .. tostring(tMsg.nSender))
      end
    elseif bHold then
      if tHold == s.tHeldIn and IsPreResyncHeld(tMsg) then
        Bridge.Log("resync: dropped stale pre-resync edit while snapshot loading")
      else
        table.insert(tHold, tMsg)
      end
    elseif tMsg.sKind == "event" then
      TrackSession(tMsg.tData)
      if tMsg.tData.event == "error" and tMsg.tData.code == "zoo_transfer_failed" and s.sRole == "client" then
        DropHeldIn("incomplete save")
        Bridge.SendCommand("leave")
      end
    elseif tMsg.nType == c_nPlayerList then
      SetPlayers(tMsg.tData)
    elseif tMsg.nType == c_nSaveBegin then
      OnSaveBegin(tMsg.tData)
    elseif tMsg.nType == c_nHandshakeHello and type(tMsg.tData) == "table" then
      if type(tMsg.tData.mode) == "string" and c_tAllowedModes[tMsg.tData.mode] then
        s.sHostMode = tMsg.tData.mode
      end
      if type(tMsg.tData.scenario) == "string" and #tMsg.tData.scenario > 0 and #tMsg.tData.scenario <= 64 and
          string.match(tMsg.tData.scenario, "^[%w_%-]+$") ~= nil then
        s.sHostScenario = tMsg.tData.scenario
      elseif tMsg.tData.mode ~= nil then
        s.sHostScenario = nil
      end
      if type(tMsg.tData.diff) == "string" and c_tAllowedDiffs[tMsg.tData.diff] then
        s.sHostDifficulty = tMsg.tData.diff
      elseif tMsg.tData.mode ~= nil then
        s.sHostDifficulty = nil
      end
      if tMsg.tData.wild ~= nil then
        s.bHostWildArea = tMsg.tData.wild == true
      elseif tMsg.tData.mode ~= nil then
        s.bHostWildArea = false
      end
      if type(tMsg.tData.ver) == "string" and tMsg.tData.ver ~= "" and tMsg.tData.ver ~= c_sModVersion then
        local sMismatch = "peer " .. string.sub(tMsg.tData.ver, 1, 16) .. " vs local " .. c_sModVersion
        s.tVersionMismatch = s.tVersionMismatch or {}
        s.tVersionMismatch[tMsg.nSender or 0] = sMismatch
        Bridge.Log("WARNING: mod version mismatch (" .. sMismatch .. ")")
      elseif s.tVersionMismatch ~= nil then
        s.tVersionMismatch[tMsg.nSender or 0] = nil
      end
      -- AVA-04 / AVA-05 / FEAT-01: accept initial host room flags straight from HandshakeHello.
      if ((s.sRole == "client" and (tMsg.nSender == nil or tMsg.nSender == 0)) or s.bLoopback) then
        local nHw = type(tMsg.tData.wspd) == "number" and tMsg.tData.wspd == tMsg.tData.wspd and
          tMsg.tData.wspd ~= math.huge and tMsg.tData.wspd ~= -math.huge and math.floor(tMsg.tData.wspd + 0.5) or nil
        if nHw ~= nil and nHw >= 50 and nHw <= 250 then
          s.nHostWalkSpeed = nHw
        end
        if type(tMsg.tData.htags) == "boolean" then
          s.bHostHideTags = tMsg.tData.htags
        end
        local nHs = type(tMsg.tData.sth) == "number" and tMsg.tData.sth == tMsg.tData.sth and
          tMsg.tData.sth ~= math.huge and tMsg.tData.sth ~= -math.huge and math.floor(tMsg.tData.sth + 0.5) or nil
        if nHs ~= nil then
          s.nHostStepHeight = math.max(20, math.min(100, nHs))
        end
      end
    elseif tMsg.nType == c_nPresenceAvatar and type(tMsg.tData) == "table" and tMsg.tData.k == nil and type(tMsg.tData.group) == "string" then
      -- Cache the peer's avatar look across environment transitions (main menu join, park load, resync)
      -- so the host's player model is never lost while the guest is loading the zoo.
      s.tPeerAvatars = s.tPeerAvatars or {}
      s.tPeerAvatars[tMsg.nSender or 0] = tMsg.tData
    elseif tMsg.nType == c_nPresenceAvatar and type(tMsg.tData) == "table" and tMsg.tData.k == "session" and
        tMsg.tData.op == "base" then
      if s.sRole == "client" and tMsg.tData.slot == s.nSelfSlot then
        Bridge.RaiseBase(tMsg.tData.b)
      end
      -- AVA-04: room-wide host flags apply to clients even if "base" arrives before s.nSelfSlot is populated.
      local bApplyRoomFlags = (s.sRole == "client" and (tMsg.nSender == nil or tMsg.nSender == 0) and
        (s.nSelfSlot == nil or tMsg.tData.slot == nil or tMsg.tData.slot == s.nSelfSlot)) or s.bLoopback
      -- The host's vehicle speed multiplier travels with its snapshot (join and Resync).
      local nVspd = type(tMsg.tData.vspd) == "number" and tMsg.tData.vspd == tMsg.tData.vspd and
        tMsg.tData.vspd ~= math.huge and tMsg.tData.vspd ~= -math.huge and math.floor(tMsg.tData.vspd + 0.5) or nil
      if nVspd ~= nil and nVspd >= 50 and nVspd <= 250 and bApplyRoomFlags then
        s.nHostVehSpeed = nVspd
      end
      -- Host room flags (name tags hidden, walk speed, step height): unified with "hostflags" from frame 1.
      local nWspd = type(tMsg.tData.wspd) == "number" and tMsg.tData.wspd == tMsg.tData.wspd and
        tMsg.tData.wspd ~= math.huge and tMsg.tData.wspd ~= -math.huge and math.floor(tMsg.tData.wspd + 0.5) or nil
      local nSth = type(tMsg.tData.sth) == "number" and tMsg.tData.sth == tMsg.tData.sth and
        tMsg.tData.sth ~= math.huge and tMsg.tData.sth ~= -math.huge and math.floor(tMsg.tData.sth + 0.5) or nil
      if bApplyRoomFlags then
        local bAppliedAny = false
        if nWspd ~= nil and nWspd >= 50 and nWspd <= 250 then
          s.nHostWalkSpeed = nWspd
          bAppliedAny = true
        end
        if type(tMsg.tData.htags) == "boolean" then
          s.bHostHideTags = tMsg.tData.htags
          bAppliedAny = true
        end
        if nSth ~= nil then
          s.nHostStepHeight = math.max(20, math.min(100, nSth))
          bAppliedAny = true
        end
        if bAppliedAny then
          s.nBaseFlags = (s.nBaseFlags or 0) + 1
        end
      end
    elseif tMsg.nType == c_nPresenceAvatar and type(tMsg.tData) == "table" and tMsg.tData.k == "session" and
        tMsg.tData.op == "hostflags" then
      -- P2-2 / AVA-04 / AVA-05 / FEAT-01: the host's room-wide switches (only host sends them; unified htags key).
      if s.sRole == "client" or s.bLoopback then
        local bPrevTags, nPrevWspd, nPrevSth = s.bHostHideTags, s.nHostWalkSpeed, s.nHostStepHeight
        s.bHostHideTags = tMsg.tData.htags == true
        s.bHostGuestDrive = tMsg.tData.gdrv == true
        local n = type(tMsg.tData.wspd) == "number" and tMsg.tData.wspd == tMsg.tData.wspd and
          tMsg.tData.wspd ~= math.huge and tMsg.tData.wspd ~= -math.huge and math.floor(tMsg.tData.wspd + 0.5) or nil
        s.nHostWalkSpeed = n ~= nil and n >= 50 and n <= 250 and n or nil
        local nSth = type(tMsg.tData.sth) == "number" and tMsg.tData.sth == tMsg.tData.sth and
          tMsg.tData.sth ~= math.huge and tMsg.tData.sth ~= -math.huge and math.floor(tMsg.tData.sth + 0.5) or nil
        if nSth ~= nil then
          s.nHostStepHeight = math.max(20, math.min(100, nSth))
        end
        local nJg = tMsg.tData.jgrv
        if type(nJg) == "number" and nJg == nJg and nJg ~= math.huge and nJg ~= -math.huge then
          s.nHostJumpGravity = math.max(25, math.min(200, math.floor(nJg + 0.5)))
        end
        if s.bHostHideTags ~= bPrevTags or s.nHostWalkSpeed ~= nPrevWspd or s.nHostStepHeight ~= nPrevSth then
          Bridge.Log("hostflags applied: htags=" .. tostring(s.bHostHideTags) ..
            " wspd=" .. tostring(s.nHostWalkSpeed) .. " sth=" .. tostring(s.nHostStepHeight))
        end
      end
    elseif tMsg.nType == c_nSaveLoadCommit and (s.sRole == "client" or s.bLoopback) then
      OnSaveArrived()
      local tZoo = Session().tZoo or {nGot = 0, nTotal = 0, nBytes = 0}
      tZoo.bReceived = true
      Session().tZoo = tZoo
      if (s.fnHandler == nil or Bridge.IsStartScreenActive()) and tMsg.sFile ~= nil and s.sRole == "client" then
        s.sMenuLoad = tMsg.sFile
      end
    end
    if s.fnHandler ~= nil and not Bridge.IsStartScreenActive() and not bHold and not bRefused and tMsg.nType ~= c_nPlayerList then
      Dispatch(tMsg)
    end
  end
end
