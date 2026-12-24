-- Dynamic physics object sync (IMP-01): smooth 3D pose streaming & concurrent interaction leases.
-- Phase 0 live probe confirmed Case B: Havok overwrites root transforms each physics tick on dynamic
-- enrichment toys (Flag_Enrichment entities with EntityIDToPlacementID == nil, e.g. en_large_ball_Game).
-- Architecture mirrors MobSync / VisitorSync:
--   roster  host -> guest, reliable 0x30 {k="phys_roster", n=serial, p=part, c=parts, a=rows};
--           row = {handle, prefabKey, x_cm, y_cm, z_cm, ownerSlot, leaseSeq}.
--           Zero-ID spatial addressing: guests bind handles to nearest unmatched local entity of prefabKey.
--   poses   host -> guest, unreliable 0x31 piggybacked on MobSync's packet as field `p` (so version.dll's
--           50 ms 0x31 coalescer never drops MobSync/VisitorSync/PhysicsSync);
--           row = {handle, x_cm, y_cm, z_cm, fx, fy, fz, ux, uy, uz (x1000), ownerSlot, leaseSeq}.
--   leases  client -> host, reliable 0x12 {k="phys_claim", h=handle, seq=nSeq} & {k="phys_pose", h=handle, r=row};
--           Host arbitrates deterministically (monotonic leaseSeq, minimum hold anti-oscillation, 0.5 s rolling
--           lease reverting to Host slot 0 when settled). Non-owners interpolate smoothly every frame inside
--           Bridge.BeginApply() / EndApply().
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local next = global.next
local setmetatable = global.setmetatable
local require = global.require

local bHasVec, Vector3 = pcall(require, "Vector3")
if not bHasVec then Vector3 = nil end
local bHasQuat, Quaternion = pcall(require, "Quaternion")
if not bHasQuat then Quaternion = nil end
local bHasTr, TransformQ = pcall(require, "TransformQ")
if not bHasTr then TransformQ = nil end
local bHasBridge, Bridge = pcall(require, "PZ2Coop.Bridge")
if not bHasBridge then Bridge = nil end
local bHasPresence, Presence = pcall(require, "PZ2Coop.Presence")
if not bHasPresence then Presence = nil end

local PhysicsSync = module(...)

local c_nEventPacket = 0x30
local c_nPresencePacket = 0x12

local c_nScanInterval = 5.0
local c_nRosterInterval = 5.0
local c_nRosterPartInterval = 0.2
local c_nRosterRowsPerPart = 40
local c_nMaxParts = 32
local c_nMaxRowsPerTick = 16
local c_nIdleResend = 2.0
local c_nTierNearM = 40.0
local c_nTierNearSq = c_nTierNearM * c_nTierNearM

local c_nWakeDur = 0.2
local c_nMinInterpDur = 0.05
local c_nMaxInterpDur = 0.25
local c_nDeadbandM = 0.005     -- 0.5 cm micro-jitter deadband
local c_nDeadbandDot = 0.9998  -- ~1.1 deg orientation deadband
local c_nSnapM = 6.0
local c_nAntipodalSq = 0.05

local c_nBindRadiusM = 25.0
local c_nBindFallbackM = 100.0

local c_nLeaseDur = 0.5        -- rolling lease duration while active
local c_nMinLeaseHold = 0.25   -- anti-oscillation minimum hold before transfer
local c_nClaimRangeM = 3.5     -- local avatar/camera proximity required to claim
local c_nClientPoseInterval = 0.1
local c_nLogLimit = 400

local c_nReseatM = 0.5         -- guest body further than this from the settled synced pose is re-seated there
local c_nReseatSettle = 1.0    -- s after the last interpolation ends before re-seating (a short pause mid-roll is not rest)
local c_nSettleM = 0.1         -- streamed pose moves under this count as settled (a ball creeping on a slope)
local c_nReseatGap = 1.0       -- s between re-seat attempts of one object
local c_nClaimPending = 0.6    -- s after a local claim during which host poses never overwrite the kicked body
local c_nPusherClearM = 2.0    -- a re-seat destroys the old body only when the FirstPersonCollider is this far off
local c_nAnimalClearM = 2.5    -- never destroy an enrichment toy while a habitat animal is interacting near it (CAR-01)
local c_nJoinReseatHold = 15.0 -- s after the zoo loads before the guest re-seats anything (CAR-02: Career join crash)
local c_nReseatMinAge = 10.0   -- s a re-seated body lives before it may be destroyed again (CAR-02: re-seat churn)
local c_nReseatStartGap = 60.0 -- s between re-seat STARTS of one object (reports #16-#19: one ball re-seated every ~10 s, then crash)
local c_nReseatMaxN = 2          -- re-seats per object per session; then it is left where it is (host stays authoritative)
local c_nBuildHold = 10.0        -- s with no re-seat after a local build commit (every crash came right after one)
local c_nReseatWaitMax = 3.0   -- s a loaded re-seat waits for the walker/animal; then the new body is dropped (no double body)
local c_nRefusedGlide = 0.35   -- s glide from the locally kicked pose back to the host pose when a claim lapses
local c_nClaimSpeed = 1.0      -- m/s of local Havok motion near our walker that claims the toy (frame-rate independent)

local s = {
  bInstalled = false,
  bTestGuest = false,
  nClock = 0,
  nReseatHoldUntil = 0,
  nLogs = 0,
  nScanTimer = 0,
  nRosterTimer = 0,
  nPartTimer = 0,
  nClientPoseTimer = 0,
  nSerial = 0,
  nNextHandle = 0,
  nLocalClaimSeq = 0,
  nCursor = 0,
  -- Host state:
  tEntToHandle = {}, -- local entity ID -> handle
  tHostObjs = {},    -- handle -> {nEnt, sPrefab, nOwner, nLeaseSeq, nExpiresAt, nGrantedAt, tRemoteRow, nRemoteAt}
  tSent = {},        -- handle -> {x, y, z, fx, fy, fz, ux, uy, uz, owner, seq, nTime}
  tParts = {},       -- queued roster chunks
  -- Client state:
  tRx = nil,         -- {n, c, nGot, tSeen, tRows}
  tClientObjs = {},  -- handle -> {nHandle, sPrefab, nEnt, tFrom, tTo, tCur, nAt, nDur, nLastRx, nOwner, nLeaseSeq, tPrevSim, nLastClaimAt}
  tBound = {},       -- local entity ID -> handle
  tLocalPool = {},   -- cached {nEnt, sPrefab, x, y, z}
  tReseating = {},   -- entity IDs of re-seated bodies still loading
  vPusher = nil,     -- this frame's FirstPersonCollider position (nil when not walking)
  tTestOut = {},     -- test guest only: packets that would have been sent
}

-- ---- pure helpers (exported for offline unit tests) -------------------------------------------------------

local Round = function(_n)
  return math.floor(_n + 0.5)
end

local IsFinite = function(_n)
  return type(_n) == "number" and _n == _n and _n ~= math.huge and _n ~= -math.huge
end

local Clamp = function(_n, _lo, _hi)
  if _n < _lo then return _lo end
  if _n > _hi then return _hi end
  return _n
end

local Array = function()
  if api ~= nil and api.json ~= nil and api.json.GetArrayMetatable ~= nil then
    return setmetatable({}, api.json.GetArrayMetatable())
  end
  return {}
end

local Log = function(_s)
  if s.nLogs >= c_nLogLimit then
    return
  end
  s.nLogs = s.nLogs + 1
  if Bridge ~= nil and Bridge.Log ~= nil then
    Bridge.Log("[PhysicsSync] " .. tostring(_s))
  end
end

-- Normalize engine entity name "_Prefab en_large_ball_Game 49186" -> "en_large_ball_game".
PhysicsSync.NormalizePrefabKey = function(_sName)
  if type(_sName) ~= "string" or _sName == "" then
    return nil
  end
  local sKey = string.gsub(_sName, "^_Prefab%s+", "")
  sKey = string.gsub(sKey, "%s+%d+$", "")
  sKey = string.lower(sKey)
  if sKey == "" then
    return nil
  end
  return sKey
end

-- Quantize world pose (m + unit forward/up) into 9 integers: {x_cm, y_cm, z_cm, fx, fy, fz, ux, uy, uz}.
PhysicsSync.QuantizePose = function(_x, _y, _z, _fx, _fy, _fz, _ux, _uy, _uz)
  if not (IsFinite(_x) and IsFinite(_y) and IsFinite(_z) and IsFinite(_fx) and IsFinite(_fy) and IsFinite(_fz) and
      IsFinite(_ux) and IsFinite(_uy) and IsFinite(_uz)) then
    return nil
  end
  return {
    Round(_x * 100), Round(_y * 100), Round(_z * 100),
    Round(_fx * 1000), Round(_fy * 1000), Round(_fz * 1000),
    Round(_ux * 1000), Round(_uy * 1000), Round(_uz * 1000),
  }
end

-- Dequantize a 12-element wire row {handle, x_cm..uz_1000, ownerSlot, leaseSeq} -> pose table {9 floats}, owner, seq.
PhysicsSync.DequantizePose = function(_tRow)
  if type(_tRow) ~= "table" or #_tRow < 10 then
    return nil
  end
  for i = 2, 10 do
    if not IsFinite(_tRow[i]) then
      return nil
    end
  end
  local tPose = {
    _tRow[2] * 0.01, _tRow[3] * 0.01, _tRow[4] * 0.01,
    _tRow[5] * 0.001, _tRow[6] * 0.001, _tRow[7] * 0.001,
    _tRow[8] * 0.001, _tRow[9] * 0.001, _tRow[10] * 0.001,
  }
  local nOwner = IsFinite(_tRow[11]) and math.floor(_tRow[11]) or 0
  local nSeq = IsFinite(_tRow[12]) and math.floor(_tRow[12]) or 0
  return tPose, nOwner, nSeq
end

-- Smooth pose interpolation with antipodal basis guard (prevents 180-deg flip degeneracy) and snap threshold.
PhysicsSync.InterpolatePose = function(_tFrom, _tTo, _nAlpha)
  local k = Clamp(IsFinite(_nAlpha) and _nAlpha or 1, 0, 1)
  local dx = _tTo[1] - _tFrom[1]
  local dy = _tTo[2] - _tFrom[2]
  local dz = _tTo[3] - _tFrom[3]
  if dx * dx + dy * dy + dz * dz > c_nSnapM * c_nSnapM then
    local tSnap = {}
    for i = 1, 9 do tSnap[i] = _tTo[i] end
    return tSnap, true
  end
  local t = {}
  for i = 1, 9 do
    t[i] = _tFrom[i] + (_tTo[i] - _tFrom[i]) * k
  end
  -- Antipodal vector guard: if blended forward or up collapses near zero length, snap basis to target.
  local fSq = t[4] * t[4] + t[5] * t[5] + t[6] * t[6]
  local uSq = t[7] * t[7] + t[8] * t[8] + t[9] * t[9]
  if fSq < c_nAntipodalSq or uSq < c_nAntipodalSq then
    for i = 4, 9 do
      t[i] = _tTo[i]
    end
  end
  return t, false
end

-- Micro-jitter deadband check between two float poses.
PhysicsSync.WithinDeadband = function(_tA, _tB)
  if _tA == nil or _tB == nil then
    return false
  end
  local dx, dy, dz = _tA[1] - _tB[1], _tA[2] - _tB[2], _tA[3] - _tB[3]
  if dx * dx + dy * dy + dz * dz > c_nDeadbandM * c_nDeadbandM then
    return false
  end
  local dotF = _tA[4] * _tB[4] + _tA[5] * _tB[5] + _tA[6] * _tB[6]
  local dotU = _tA[7] * _tB[7] + _tA[8] * _tB[8] + _tA[9] * _tB[9]
  return dotF >= c_nDeadbandDot and dotU >= c_nDeadbandDot
end

-- Deterministic lease arbitration (pure function for unit & live tests).
-- tCur: {nOwner, nLeaseSeq, nExpiresAt, nGrantedAt} (may be nil)
-- Returns: bGranted, tNextLease
PhysicsSync.ArbitrateLease = function(_tCur, _nClaimant, _nClaimSeq, _nNow)
  local nNow = IsFinite(_nNow) and _nNow or 0
  local nSlot = IsFinite(_nClaimant) and math.floor(_nClaimant) or 0
  local nSeqIn = IsFinite(_nClaimSeq) and math.floor(_nClaimSeq) or 0
  local tCur = _tCur or {nOwner = 0, nLeaseSeq = 0, nExpiresAt = 0, nGrantedAt = 0}

  local nCurOwner = tCur.nOwner or 0
  local nCurSeq = tCur.nLeaseSeq or 0
  local nExpires = tCur.nExpiresAt or 0
  local nGranted = tCur.nGrantedAt or 0

  -- Expired lease reverts to Host (0) before arbitration.
  if nCurOwner ~= 0 and nNow >= nExpires then
    nCurOwner = 0
  end

  -- Host reclaim or same owner renewal or unowned object: grant immediately.
  if nCurOwner == 0 or nCurOwner == nSlot then
    local nNextSeq = math.max(nCurSeq + 1, nSeqIn)
    return true, {
      nOwner = nSlot,
      nLeaseSeq = nNextSeq,
      nExpiresAt = nSlot == 0 and 0 or (nNow + c_nLeaseDur),
      nGrantedAt = nCurOwner == nSlot and nGranted or nNow,
    }
  end

  -- Another non-host peer holds an active unexpired lease:
  -- Enforce minimum hold window (c_nMinLeaseHold) to prevent ping-pong oscillation.
  if nNow - nGranted < c_nMinLeaseHold then
    return false, {
      nOwner = nCurOwner,
      nLeaseSeq = nCurSeq,
      nExpiresAt = nExpires,
      nGrantedAt = nGranted,
    }
  end

  -- Past minimum hold: deterministic tie-break (strictly newer sequence, or lower slot on equal sequence).
  if nSeqIn > nCurSeq or (nSeqIn == nCurSeq and nSlot < nCurOwner) then
    local nNextSeq = math.max(nCurSeq + 1, nSeqIn)
    return true, {
      nOwner = nSlot,
      nLeaseSeq = nNextSeq,
      nExpiresAt = nSlot == 0 and 0 or (nNow + c_nLeaseDur),
      nGrantedAt = nNow,
    }
  end

  return false, {
    nOwner = nCurOwner,
    nLeaseSeq = nCurSeq,
    nExpiresAt = nExpires,
    nGrantedAt = nGranted,
  }
end

-- ---- world helpers ----------------------------------------------------------------------------------------

local World = function()
  if api == nil or api.world == nil then
    return nil
  end
  local bOk, tW = pcall(api.world.GetWorldAPIs)
  return bOk and tW or nil
end

local VecXYZ = function(_v)
  return _v:GetX(), _v:GetY(), _v:GetZ()
end

local IsHost = function()
  if s.bTestGuest then
    return false
  end
  return Bridge ~= nil and Bridge.GetRole() == "host"
end

local IsGuest = function()
  if s.bTestGuest then
    return true
  end
  return Bridge ~= nil and Bridge.GetRole() == "client"
end

-- The bridge's players event sets the slot; Bridge.GetPlayers() returns it second (Session() has no slot field).
-- Slot 0 is the host's: a guest never has it (the solo test guest runs on a hosting bridge), so 0 falls through.
local SelfSlot = function()
  if Bridge ~= nil and Bridge.GetPlayers ~= nil then
    local _, nSelf = Bridge.GetPlayers()
    if IsFinite(nSelf) and nSelf >= 1 then
      return math.floor(nSelf)
    end
  end
  return IsHost() and 0 or 1
end

-- Sends, or in test guest mode keeps what would have been sent (the autotest reads s.tTestOut).
local SendGuest = function(_tData)
  if s.bTestGuest then
    if #s.tTestOut < 64 then
      s.tTestOut[#s.tTestOut + 1] = _tData
    end
  elseif Bridge ~= nil then
    Bridge.SendPacket(c_nPresencePacket, nil, _tData)
  end
end

-- Our walker moves this toy: we own it, or our claim is still on its way to the host. Host poses must not be
-- written onto the body then, or Havok fights the overwrite against the walker and flings the toy.
local ClaimHeld = function(_m, _nSelf)
  return _m.nOwner == _nSelf or s.nClock - (_m.nLastClaimAt or -10) < c_nClaimPending
end

local PusherPos = function(_tWorld)
  local bP, nPusher = pcall(api.entity.FindEntityByName, "FirstPersonCollider")
  if not bP or nPusher == nil then
    return nil
  end
  local bT, tr = pcall(_tWorld.transform.CalculateWorldTransform, _tWorld.transform, nPusher)
  return (bT and tr ~= nil) and tr:GetPos() or nil
end

-- Discover all dynamic physics-simulated enrichment entities in the world.
-- Phase 0 verified: Flag_Enrichment + EntityIDToPlacementID(e) == nil + HasTransform(e).
local ScanDynamicEntities = function(_tWorld)
  local tOut = {}
  if _tWorld == nil or _tWorld.spatial == nil or _tWorld.transform == nil or Vector3 == nil then
    return tOut
  end
  local sp, trApi, puppets = _tWorld.spatial, _tWorld.transform, _tWorld.scenery_puppets
  local nFlag = sp.Flag_Enrichment
  if type(nFlag) ~= "number" or nFlag == 0 then
    return tOut
  end
  local bOk, tHits = pcall(sp.CylinderQuery, sp, Vector3:new(0, -100, 0), Vector3:new(0, 500, 0), 2000, nFlag, 0, 512)
  if not bOk or type(tHits) ~= "table" then
    return tOut
  end
  local tSeen = {}
  for _, nEnt in ipairs(tHits) do
    if nEnt ~= nil and not tSeen[nEnt] then
      tSeen[nEnt] = true
      local bHasTr, bTr = pcall(trApi.HasTransform, trApi, nEnt)
      if bHasTr and bTr == true then
        local bPid, nPid = false, nil
        if puppets ~= nil and puppets.EntityIDToPlacementID ~= nil then
          bPid, nPid = pcall(puppets.EntityIDToPlacementID, puppets, nEnt)
        end
        -- Dynamic physics objects spawned by *_Spawner have no static placement ID.
        if not bPid or nPid == nil then
          local bName, sRaw = pcall(api.entity.GetEntityName, nEnt)
          local sKey = bName and PhysicsSync.NormalizePrefabKey(sRaw) or nil
          if sKey ~= nil then
            local bW, trW = pcall(trApi.CalculateWorldTransform, trApi, nEnt)
            if bW and trW ~= nil then
              local x, y, z = VecXYZ(trW:GetPos())
              if IsFinite(x) and IsFinite(y) and IsFinite(z) and not (x == 0 and y == 0 and z == 0) then
                tOut[#tOut + 1] = {nEnt = nEnt, sPrefab = sKey, x = x, y = y, z = z}
              end
            end
          end
        end
      end
    end
  end
  return tOut
end

local PresencePoints = function(_tWorld)
  local tPts = {}
  if Presence ~= nil and Presence.GetPeerPositions ~= nil then
    local bOk, tPeers = pcall(Presence.GetPeerPositions)
    if bOk and type(tPeers) == "table" then
      for _, p in pairs(tPeers) do
        if type(p) == "table" and IsFinite(p.x) and IsFinite(p.z) then
          tPts[#tPts + 1] = {p.x, p.z}
        end
      end
    end
  end
  if _tWorld ~= nil and _tWorld.CameraModeManager ~= nil then
    local bOk, vCam = pcall(_tWorld.CameraModeManager.GetPosYPRZoom, _tWorld.CameraModeManager)
    if bOk and vCam ~= nil then
      tPts[#tPts + 1] = {vCam:GetX(), vCam:GetZ()}
    end
  end
  return tPts
end

local ReadEntityRow = function(_tWorld, _nHandle, _nEnt, _nOwner, _nSeq)
  local bOk, tRow = pcall(function()
    local tr = _tWorld.transform:CalculateWorldTransform(_nEnt)
    local x, y, z = VecXYZ(tr:GetPos())
    local fx, fy, fz = VecXYZ(tr:GetF())
    local ux, uy, uz = VecXYZ(tr:GetU())
    local tQ = PhysicsSync.QuantizePose(x, y, z, fx, fy, fz, ux, uy, uz)
    if tQ == nil then
      return nil
    end
    local a = Array()
    a[1] = _nHandle
    for i = 1, 9 do a[i + 1] = tQ[i] end
    a[11] = _nOwner or 0
    a[12] = _nSeq or 0
    return a
  end)
  return bOk and tRow or nil
end

local RowMoved = function(_tLast, _r)
  if _tLast == nil then
    return true
  end
  if _tLast[11] ~= _r[11] or _tLast[12] ~= _r[12] then
    return true
  end
  -- Position delta >= 1 cm (quantized integer cm)
  if math.abs(_tLast[2] - _r[2]) >= 1 or math.abs(_tLast[3] - _r[3]) >= 1 or math.abs(_tLast[4] - _r[4]) >= 1 then
    return true
  end
  -- Orientation delta >= 18 milliscale (~1 degree)
  for i = 5, 10 do
    if math.abs(_tLast[i] - _r[i]) >= 18 then
      return true
    end
  end
  return false
end

local PoseQ = function(_t)
  if Vector3 == nil or Quaternion == nil then
    return nil
  end
  local fSq = _t[4] * _t[4] + _t[5] * _t[5] + _t[6] * _t[6]
  local uSq = _t[7] * _t[7] + _t[8] * _t[8] + _t[9] * _t[9]
  if fSq < 0.01 or uSq < 0.01 then
    return nil
  end
  return Quaternion.FromFU(Vector3:new(_t[4], _t[5], _t[6]), Vector3:new(_t[7], _t[8], _t[9]))
end

-- Mod history for crash logs and bug reports (Bridge.Trace).
local Trace = function(...)
  if Bridge ~= nil and Bridge.Trace ~= nil then
    Bridge.Trace(string.format(...))
  end
end

-- Case B (live 2026-12-04): SetTransform moves only the rendered pose; a peer's own Havok body stays where it last
-- rolled. After a host hit the guest therefore kept a second, solid ball at the old spot (the duplicate), and after a
-- guest kick the host kept its body where it was. A fresh instance of the same prefab replaces the local body at the
-- pose the toy should have (DestroyEntity + InstantiatePrefab, live-verified; the spawner does not respawn).
-- Identity stays the handle, never the position, so the swap keeps the binding (_tMap: entity -> handle).
local StartReseat = function(_nHandle, _m, _tPose, _nDist)
  _m.nReseatAt = s.nClock
  _m.nReseatStartAt = s.nClock
  _m.nReseatN = (_m.nReseatN or 0) + 1
  local q = PoseQ(_tPose)
  if q == nil or TransformQ == nil or Vector3 == nil then
    return
  end
  if _m.sRawPrefab == nil then
    local bName, sRaw = pcall(api.entity.GetEntityName, _m.nEnt)
    _m.sRawPrefab = bName and type(sRaw) == "string" and string.match(sRaw, "^_Prefab%s+(.-)%s+%d+$") or nil
    if _m.sRawPrefab == nil then
      return
    end
  end
  local oToken = api.entity.CreateRequestCompletionToken()
  -- Name keeps the "_Prefab <name> <digits>" form NormalizePrefabKey expects.
  if Bridge ~= nil and Bridge.SetBusy ~= nil then
    Bridge.SetBusy("physics re-seat " .. tostring(_m.sRawPrefab))
  end
  local bNew, nNew = pcall(api.entity.InstantiatePrefab, _m.sRawPrefab,
    string.format("_Prefab %s %d", _m.sRawPrefab, 900000 + _nHandle), oToken,
    TransformQ.FromOrPos(q, Vector3:new(_tPose[1], _tPose[2] + 0.02, _tPose[3])))
  if bNew and nNew ~= nil then
    _m.tReseat = {nEnt = nNew, oToken = oToken}
    Trace("toy h=%s new body ent=%s for ent=%s", tostring(_nHandle), tostring(nNew), tostring(_m.nEnt))
    s.tReseating[nNew] = true -- neither discovered as a new toy nor bound while it loads
    Log(string.format("re-seat h=%s %s -> %s (%s, off %.2f m, n=%d)", tostring(_nHandle), tostring(_m.nEnt), tostring(nNew),
      tostring(_m.sRawPrefab), _nDist or -1, (_m.nReseats or 0) + 1))
  end
end

-- Swaps in the re-seated body once it has loaded; the old one stays drawn until then.
-- Destroying a Havok body the kinematic FirstPersonCollider overlaps in the same tick risks a crash, so the swap
-- waits until the walker is c_nPusherClearM away (the new body stays loaded meanwhile).
local PusherNear = function(_tWorld, _nEnt)
  local v = s.vPusher
  if v == nil or _tWorld == nil then
    return false
  end
  local bW, tr = pcall(_tWorld.transform.CalculateWorldTransform, _tWorld.transform, _nEnt)
  if not bW or tr == nil then
    return false
  end
  local x, y, z = VecXYZ(tr:GetPos())
  return (x - v:GetX()) ^ 2 + (y - v:GetY()) ^ 2 + (z - v:GetZ()) ^ 2 < c_nPusherClearM * c_nPusherClearM
end

-- PHY-03: in all five guest crashes at PlanetZoo2.exe+0x13A77A5E (reports #16, #17, #19, #22, #23) the last toy event
-- is a re-seat, in four of them the load of the new body. Caps, holds and waiting for animals near the toy did not stop
-- it. So a guest swaps no toy body while the zoo has any habitat animal (or the list call fails): the toy is still drawn
-- at the host's pose by the overlay.
-- shortcut: the toy's collision can stay up to c_nReseatM or more away from where it is drawn until it is moved again;
-- upgrade when a way to move a Havok body without a new entity is found.
local ZooHasAnimals = function(_tWorld)
  local dh = _tWorld ~= nil and _tWorld.animalsDataHelpers or nil
  if dh == nil then
    return false
  end
  local bList, tIds = pcall(dh.GetAllAnimalEntities, dh, dh.AnimalListType_Habitat)
  return not bList or type(tIds) ~= "table" or next(tIds) ~= nil
end

-- Checks whether any habitat animal is within c_nAnimalClearM of an enrichment toy (cached 0.5 s).
-- Destroying a toy entity while an animal AI/physics job holds it risks a native crash in populated Career zoos (CAR-01).
local AnimalNear = function(_tWorld, _nEnt)
  if _tWorld == nil or _tWorld.animalsDataHelpers == nil or _tWorld.transform == nil then
    return false
  end
  local bW, tr = pcall(_tWorld.transform.CalculateWorldTransform, _tWorld.transform, _nEnt)
  if not bW or tr == nil then
    return false
  end
  local x, y, z = VecXYZ(tr:GetPos())
  if s.tAnimalPosCache == nil or s.nClock - (s.nAnimalCacheAt or -99) >= 0.5 then
    s.nAnimalCacheAt = s.nClock
    local tPos = {}
    local bList, tIds = pcall(function()
      local dh = _tWorld.animalsDataHelpers
      return dh:GetAllAnimalEntities(dh.AnimalListType_Habitat)
    end)
    if bList and type(tIds) == "table" then
      for _, nAnim in ipairs(tIds) do
        local bA, trA = pcall(_tWorld.transform.CalculateWorldTransform, _tWorld.transform, nAnim)
        if bA and trA ~= nil then
          local ax, ay, az = VecXYZ(trA:GetPos())
          tPos[#tPos + 1] = {ax, ay, az}
        end
      end
    end
    s.tAnimalPosCache = tPos
  end
  local nR2 = c_nAnimalClearM * c_nAnimalClearM
  for _, p in ipairs(s.tAnimalPosCache) do
    local dx, dy, dz = x - p[1], y - p[2], z - p[3]
    if dx * dx + dy * dy + dz * dz < nR2 then
      return true
    end
  end
  return false
end

-- Pure decision for a loaded re-seat: "swap" (destroy old), "wait" or "abort" (destroy the new body, keep the old).
-- Waiting keeps two solid bodies, so it is capped: after c_nReseatWaitMax the new body goes unless the walker is on
-- it too (then neither body can be destroyed safely; the walker moving 2 m off either ends the wait).
PhysicsSync.ReseatAction = function(_bOldNear, _bNewNear, _nWaited)
  if not _bOldNear then
    return "swap"
  end
  if _nWaited >= c_nReseatWaitMax and not _bNewNear then
    return "abort"
  end
  return "wait"
end

local FinishReseat = function(_nHandle, _m, _tMap, _tWorld)
  local bDone, bReady = pcall(api.entity.HaveRequestsCompleted, _m.tReseat.oToken)
  if not bDone or bReady ~= true then
    return false
  end
  local tR = _m.tReseat
  local bOldWalker = PusherNear(_tWorld, _m.nEnt)
  local bOldNear = bOldWalker or AnimalNear(_tWorld, _m.nEnt)
  tR.nWaitAt = tR.nWaitAt or s.nClock
  local sAct = PhysicsSync.ReseatAction(bOldNear, bOldNear and (PusherNear(_tWorld, tR.nEnt) or AnimalNear(_tWorld, tR.nEnt)), s.nClock - tR.nWaitAt)
  if sAct == "wait" then
    if not tR.bWaitLogged then
      tR.bWaitLogged = true
      Log(string.format("re-seat h=%s waits: %s on old body %s", tostring(_nHandle), bOldWalker and "walker" or "animal",
        tostring(_m.nEnt)))
    end
    return false
  elseif sAct == "abort" then
    -- The old body stays authoritative where the walker holds it; the normal re-seat path retries after the gap.
    Trace("toy h=%s destroy new body ent=%s", tostring(_nHandle), tostring(tR.nEnt))
    pcall(api.entity.DestroyEntity, tR.nEnt)
    s.tReseating[tR.nEnt] = nil
    _m.tReseat = nil
    _m.nReseatAt = s.nClock
    Log(string.format("re-seat h=%s aborted after %.1fs: walker stays on %s, dropped %s", tostring(_nHandle),
      c_nReseatWaitMax, tostring(_m.nEnt), tostring(tR.nEnt)))
    return false
  end
  -- Logged before the destroy so a crash report's last line names the body being destroyed.
  Log(string.format("re-seat h=%s destroy %s (age %.1f s)", tostring(_nHandle), tostring(_m.nEnt),
    s.nClock - (_m.nSeatedAt or 0)))
  Trace("toy h=%s destroy old body ent=%s", tostring(_nHandle), tostring(_m.nEnt))
  pcall(api.entity.DestroyEntity, _m.nEnt)
  Log(string.format("re-seat h=%s done %s -> %s", tostring(_nHandle), tostring(_m.nEnt), tostring(_m.tReseat.nEnt)))
  _tMap[_m.nEnt] = nil
  s.tReseating[_m.tReseat.nEnt] = nil
  _m.nEnt = _m.tReseat.nEnt
  _tMap[_m.nEnt] = _nHandle
  _m.tReseat = nil
  _m.bReseated = true
  _m.nSeatedAt = s.nClock
  _m.nReseats = (_m.nReseats or 0) + 1
  _m.tPrevSim = nil
  return true
end

-- A peer's lease ended: the host takes the toy back where that peer left it (its own body never followed).
-- CRS-01 (report #30): the host crashed 2.6 s after such a body swap. With habitat animals in the zoo (PHY-03) the body
-- stays, and the toy is drawn and sent where the peer left it ("parked") until the host's own body moves.
local c_nParkSeenM = 0.05 -- the engine left our drawn pose in place (body asleep)
local c_nParkMovedM = 0.3
local ExpireLease = function(_nHandle, _o, _tWorld)
  Log(string.format("lease expire h=%s slot=%s seq=%s", tostring(_nHandle), tostring(_o.nOwner), tostring(_o.nLeaseSeq)))
  if _o.tRemoteRow ~= nil and _o.tReseat == nil then
    local tPose = PhysicsSync.DequantizePose(_o.tRemoteRow)
    if tPose ~= nil then
      if ZooHasAnimals(_tWorld) then
        _o.tParked = {tRow = _o.tRemoteRow, tPose = tPose}
        _o.tParked.tRow[11] = 0
      else
        StartReseat(_nHandle, _o, tPose)
      end
      s.tSent[_nHandle] = nil
    end
  end
  _o.nOwner = 0
  _o.tRemoteRow = nil
end

-- ---- host: discovery, roster & pose streaming -------------------------------------------------------------

-- Draws a parked toy, or lets go of it once the host's own body moved.
local StepParked = function(_nHandle, _o, _tWorld)
  local tP = _o.tParked
  local bOk, tr = pcall(_tWorld.transform.CalculateWorldTransform, _tWorld.transform, _o.nEnt)
  if not bOk or tr == nil then
    return
  end
  local x, y, z = VecXYZ(tr:GetPos())
  local DistSq = function(_t)
    return (x - _t[1]) ^ 2 + (y - _t[2]) ^ 2 + (z - _t[3]) ^ 2
  end
  if DistSq(tP.tPose) > c_nParkSeenM * c_nParkSeenM then
    tP.tBody = tP.tBody or {x, y, z}
    if DistSq(tP.tBody) > c_nParkMovedM * c_nParkMovedM then
      _o.tParked = nil
      Log(string.format("h=%s: own body moved, no longer parked", tostring(_nHandle)))
      return
    end
  end
  local q = PoseQ(tP.tPose)
  if q ~= nil and TransformQ ~= nil and Vector3 ~= nil then
    pcall(_tWorld.transform.SetTransform, _tWorld.transform, _o.nEnt,
      TransformQ.FromOrPos(q, Vector3:new(tP.tPose[1], tP.tPose[2], tP.tPose[3])))
  end
end

local RefreshHostObjects = function(_tWorld)
  local tScanned = ScanDynamicEntities(_tWorld)
  local tAliveEnt = {}
  local bChanged = false

  for _, item in ipairs(tScanned) do
    tAliveEnt[item.nEnt] = true
    local nHandle = s.tEntToHandle[item.nEnt]
    if nHandle == nil and not s.tReseating[item.nEnt] then
      s.nNextHandle = s.nNextHandle + 1
      nHandle = s.nNextHandle
      s.tEntToHandle[item.nEnt] = nHandle
      s.tHostObjs[nHandle] = {
        nHandle = nHandle,
        nEnt = item.nEnt,
        sPrefab = item.sPrefab,
        nOwner = 0,
        nLeaseSeq = 0,
        nExpiresAt = 0,
        nGrantedAt = 0,
        tRemoteRow = nil,
        nRemoteAt = 0,
      }
      bChanged = true
    end
  end

  -- Prune deleted/destroyed physics entities immediately.
  for nEnt, nHandle in pairs(s.tEntToHandle) do
    local o = s.tHostObjs[nHandle]
    if not tAliveEnt[nEnt] and not (o ~= nil and o.tReseat ~= nil) then
      s.tEntToHandle[nEnt] = nil
      s.tHostObjs[nHandle] = nil
      s.tSent[nHandle] = nil
      bChanged = true
    end
  end

  return bChanged
end

PhysicsSync.BuildRoster = function()
  local tWorld = World()
  if tWorld == nil then
    return {}
  end
  RefreshHostObjects(tWorld)
  local tRows = {}
  for nHandle, o in pairs(s.tHostObjs) do
    local bOk, tr = pcall(tWorld.transform.CalculateWorldTransform, tWorld.transform, o.nEnt)
    if bOk and tr ~= nil then
      local x, y, z = VecXYZ(tr:GetPos())
      if o.tParked ~= nil and o.nOwner == 0 then
        x, y, z = o.tParked.tPose[1], o.tParked.tPose[2], o.tParked.tPose[3]
      end
      if IsFinite(x) and IsFinite(y) and IsFinite(z) then
        local a = Array()
        a[1] = nHandle
        a[2] = o.sPrefab
        a[3] = Round(x * 100)
        a[4] = Round(y * 100)
        a[5] = Round(z * 100)
        a[6] = o.nOwner or 0
        a[7] = o.nLeaseSeq or 0
        tRows[#tRows + 1] = a
      end
    end
  end
  table.sort(tRows, function(a, b) return a[1] < b[1] end)

  s.nSerial = s.nSerial + 1
  local nParts = math.max(1, math.ceil(#tRows / c_nRosterRowsPerPart))
  local tOut = {}
  for p = 1, nParts do
    local a = Array()
    local nStart = (p - 1) * c_nRosterRowsPerPart + 1
    local nEnd = math.min(#tRows, p * c_nRosterRowsPerPart)
    for i = nStart, nEnd do
      a[#a + 1] = tRows[i]
    end
    tOut[#tOut + 1] = {k = "phys_roster", n = s.nSerial, p = p, c = nParts, a = a}
  end
  return tOut
end

-- Called by MobSync at 10 Hz when building the unreliable 0x31 packet (field `p`).
-- Returns an array of up to c_nMaxRowsPerTick quantized rows, or nil if none need sending.
PhysicsSync.TakeRows = function()
  if not IsHost() then
    return nil
  end
  local tWorld = World()
  if tWorld == nil then
    return nil
  end

  -- Collect handles sorted by proximity (objects within 40 m of any player first).
  local tPts = PresencePoints(tWorld)
  local tNear, tFar = {}, {}
  for nHandle, o in pairs(s.tHostObjs) do
    -- Expire stale non-host leases automatically.
    if o.nOwner ~= 0 and s.nClock >= o.nExpiresAt then
      ExpireLease(nHandle, o, tWorld)
    end
    local bHasTr, bTr = pcall(tWorld.transform.HasTransform, tWorld.transform, o.nEnt)
    if not (bHasTr and bTr == true) then
      s.tEntToHandle[o.nEnt] = nil
      s.tHostObjs[nHandle] = nil
      s.tSent[nHandle] = nil
    else
      local bNear = #tPts == 0
      if not bNear then
        local bW, tr = pcall(tWorld.transform.CalculateWorldTransform, tWorld.transform, o.nEnt)
        if bW and tr ~= nil then
          local x, _, z = VecXYZ(tr:GetPos())
          for _, pt in ipairs(tPts) do
            local dx, dz = x - pt[1], z - pt[2]
            if dx * dx + dz * dz <= c_nTierNearSq then
              bNear = true
              break
            end
          end
        end
      end
      if bNear then
        tNear[#tNear + 1] = o
      else
        tFar[#tFar + 1] = o
      end
    end
  end

  local tOrdered = {}
  for _, o in ipairs(tNear) do tOrdered[#tOrdered + 1] = o end
  for _, o in ipairs(tFar) do tOrdered[#tOrdered + 1] = o end
  if #tOrdered == 0 then
    return nil
  end

  local tRows = Array()
  local nCount = #tOrdered
  for step = 1, nCount do
    if #tRows >= c_nMaxRowsPerTick then
      break
    end
    local idx = ((s.nCursor + step - 1) % nCount) + 1
    local o = tOrdered[idx]
    local tRow = nil
    if o.nOwner ~= 0 and o.tRemoteRow ~= nil and (s.nClock - o.nRemoteAt) < c_nLeaseDur then
      tRow = o.tRemoteRow
    elseif o.tParked ~= nil and o.nOwner == 0 then
      tRow = o.tParked.tRow
      tRow[12] = o.nLeaseSeq
    else
      tRow = ReadEntityRow(tWorld, o.nHandle, o.nEnt, o.nOwner, o.nLeaseSeq)
    end
    if tRow ~= nil then
      local tLast = s.tSent[o.nHandle]
      local bMoved = RowMoved(tLast, tRow)
      local bHeartbeat = tLast == nil or (s.nClock - (tLast.nTime or 0)) >= c_nIdleResend
      if bMoved or bHeartbeat then
        tRows[#tRows + 1] = tRow
        local tSnap = {nTime = s.nClock}
        for i = 1, 12 do tSnap[i] = tRow[i] end
        s.tSent[o.nHandle] = tSnap
      end
    end
  end
  s.nCursor = (s.nCursor + math.min(nCount, c_nMaxRowsPerTick)) % nCount
  return #tRows > 0 and tRows or nil
end

local HostUpdate = function(_nDt, _tWorld)
  s.nScanTimer = s.nScanTimer - _nDt
  if s.nScanTimer <= 0 then
    s.nScanTimer = c_nScanInterval
    if RefreshHostObjects(_tWorld) then
      s.nRosterTimer = 0
    end
  end

  -- Apply active client-owned poses on Host so Host renders the client's push smoothly too.
  -- PERF-01: skip BeginApply/EndApply and pusher queries when no dynamic toys exist.
  if next(s.tHostObjs) ~= nil then
    local bAnyReseat = false
    for _, o in pairs(s.tHostObjs) do
      if o.tReseat ~= nil then
        bAnyReseat = true
        break
      end
    end
    if bAnyReseat then
      s.vPusher = PusherPos(_tWorld)
    end
    if Bridge ~= nil then
      Bridge.BeginApply()
    end
    for nHandle, o in pairs(s.tHostObjs) do
      if o.tReseat ~= nil then
        FinishReseat(nHandle, o, s.tEntToHandle, _tWorld)
      end
      if o.nOwner ~= 0 and s.nClock >= o.nExpiresAt then
        ExpireLease(nHandle, o, _tWorld)
      end
      if o.nOwner ~= 0 and o.tRemoteRow ~= nil and s.nClock < o.nExpiresAt then
        local tPose = PhysicsSync.DequantizePose(o.tRemoteRow)
        local q = tPose and PoseQ(tPose) or nil
        if q ~= nil and TransformQ ~= nil and Vector3 ~= nil then
          pcall(_tWorld.transform.SetTransform, _tWorld.transform, o.nEnt,
            TransformQ.FromOrPos(q, Vector3:new(tPose[1], tPose[2], tPose[3])))
        end
      elseif o.tParked ~= nil and o.nOwner == 0 then
        StepParked(nHandle, o, _tWorld)
      end
    end
    if Bridge ~= nil then
      Bridge.EndApply()
    end
  end

  if #s.tParts > 0 then
    s.nPartTimer = s.nPartTimer - _nDt
    if s.nPartTimer <= 0 then
      s.nPartTimer = c_nRosterPartInterval
      local tPart = table.remove(s.tParts, 1)
      if tPart ~= nil and Bridge ~= nil and Bridge.IsPeerConnected() then
        Bridge.SendPacket(c_nEventPacket, nil, tPart)
      end
    end
    return
  end

  s.nRosterTimer = s.nRosterTimer - _nDt
  if s.nRosterTimer <= 0 then
    s.nRosterTimer = c_nRosterInterval
    if Bridge ~= nil and Bridge.IsPeerConnected() then
      s.tParts = PhysicsSync.BuildRoster()
      s.nPartTimer = 0
    end
  end
end

-- ---- guest: roster binding, smooth interpolation & local interaction claim --------------------------------

local BindRosterRow = function(_tRow, _tLocal)
  local nHandle = _tRow[1]
  local sPrefab = _tRow[2]
  local rx, ry, rz = _tRow[3] * 0.01, _tRow[4] * 0.01, _tRow[5] * 0.01
  local nOwner = IsFinite(_tRow[6]) and math.floor(_tRow[6]) or 0
  local nSeq = IsFinite(_tRow[7]) and math.floor(_tRow[7]) or 0

  local m = s.tClientObjs[nHandle]
  if m ~= nil and m.nEnt ~= nil then
    -- Keep existing valid binding if entity still exists.
    local tWorld = World()
    local bOk, bHas = tWorld ~= nil and pcall(tWorld.transform.HasTransform, tWorld.transform, m.nEnt) or false
    if bOk and bHas == true then
      m.nOwner = nOwner
      m.nLeaseSeq = nSeq
      return m
    end
    s.tBound[m.nEnt] = nil
    m.nEnt = nil
  end

  -- Zero-ID spatial matching: nearest unmatched local entity of same sPrefab.
  local nBestIdx, nBestDistSq = nil, c_nBindFallbackM * c_nBindFallbackM
  for idx, item in ipairs(_tLocal) do
    if item.sPrefab == sPrefab and s.tBound[item.nEnt] == nil and not s.tReseating[item.nEnt] then
      local dx, dy, dz = item.x - rx, item.y - ry, item.z - rz
      local dSq = dx * dx + dy * dy + dz * dz
      if dSq < nBestDistSq then
        nBestDistSq = dSq
        nBestIdx = idx
      end
    end
  end

  if nBestIdx == nil then
    return nil
  end
  local item = _tLocal[nBestIdx]
  s.tBound[item.nEnt] = nHandle
  m = m or {
    nHandle = nHandle,
    sPrefab = sPrefab,
    nEnt = item.nEnt,
    nOwner = nOwner,
    nLeaseSeq = nSeq,
    nAt = s.nClock,
    nDur = c_nWakeDur,
    nLastRx = 0,
    tFrom = nil,
    tTo = nil,
    tCur = nil,
    tPrevSim = nil,
    nLastClaimAt = -10,
  }
  m.nEnt = item.nEnt
  m.nOwner = nOwner
  m.nLeaseSeq = nSeq
  s.tClientObjs[nHandle] = m
  return m
end

local ApplyRoster = function(_tRows)
  local tWorld = World()
  if tWorld == nil then
    return
  end
  local tLocal = ScanDynamicEntities(tWorld)
  s.tLocalPool = tLocal

  local tSeenHandles = {}
  for _, r in ipairs(_tRows) do
    if type(r) == "table" and IsFinite(r[1]) and type(r[2]) == "string" and IsFinite(r[3]) and IsFinite(r[4]) and IsFinite(r[5]) then
      tSeenHandles[r[1]] = true
      BindRosterRow(r, tLocal)
    end
  end

  -- Prune deleted objects no longer in Host's roster.
  for nHandle, m in pairs(s.tClientObjs) do
    if not tSeenHandles[nHandle] then
      -- Bodies we instantiated (re-seats) belong to no spawner, so nothing else would remove them.
      if m.tReseat ~= nil then
        Trace("toy destroy loading body ent=%s", tostring(m.tReseat.nEnt))
        pcall(api.entity.DestroyEntity, m.tReseat.nEnt)
      end
      if m.bReseated and m.nEnt ~= nil then
        Trace("toy h=%s gone on host, destroy ent=%s", tostring(nHandle), tostring(m.nEnt))
        pcall(api.entity.DestroyEntity, m.nEnt)
      end
      if m.nEnt ~= nil then
        s.tBound[m.nEnt] = nil
      end
      s.tClientObjs[nHandle] = nil
    end
  end
end

local OnRoster = function(_d)
  if not IsGuest() then
    return
  end
  if not (IsFinite(_d.n) and IsFinite(_d.p) and IsFinite(_d.c) and type(_d.a) == "table") then
    return
  end
  if _d.c < 1 or _d.c > c_nMaxParts or _d.p < 1 or _d.p > _d.c then
    return
  end
  if s.tRx == nil or s.tRx.n ~= _d.n then
    s.tRx = {n = _d.n, c = _d.c, nGot = 0, tSeen = {}, tRows = {}}
  end
  if not s.tRx.tSeen[_d.p] then
    s.tRx.tSeen[_d.p] = true
    s.tRx.nGot = s.tRx.nGot + 1
    for _, r in ipairs(_d.a) do
      s.tRx.tRows[#s.tRx.tRows + 1] = r
    end
  end
  if s.tRx.nGot >= s.tRx.c then
    local tRows = s.tRx.tRows
    s.tRx = nil
    ApplyRoster(tRows)
  end
end

-- Called by MobSync when 0x31 arrives with field `p`.
PhysicsSync.OnRows = function(_tRows)
  if not IsGuest() or type(_tRows) ~= "table" then
    return
  end
  local nSelf = SelfSlot()
  for _, r in ipairs(_tRows) do
    if type(r) == "table" and IsFinite(r[1]) then
      local m = s.tClientObjs[r[1]]
      if m ~= nil then
        local tPose, nOwner, nSeq = PhysicsSync.DequantizePose(r)
        if tPose ~= nil then
          if (nOwner == nSelf) ~= (m.nOwner == nSelf) then
            Log(string.format("lease %s h=%s slot=%s seq=%s", nOwner == nSelf and "granted" or "released",
              tostring(r[1]), tostring(nOwner), tostring(nSeq)))
            m.tCur = nil -- after holding it, glide from the host's newest pose, not the pose from before the kick
          end
          m.nOwner = nOwner
          if nSeq >= (m.nLeaseSeq or 0) then
            m.nLeaseSeq = nSeq
          end
          -- Do not overwrite our own pose while we hold the active lease.
          if m.nOwner ~= nSelf then
            if s.nClock - (m.nLastClaimAt or -10) < c_nClaimPending then
              m.tCur = nil -- claim pending: if refused, resume at the host's newest pose
            end
            if m.tCur == nil then
              m.tFrom = tPose
              m.tTo = tPose
              m.tCur = tPose
              m.nAt = s.nClock
              m.nDur = c_nWakeDur
              m.bSettledOverlay = false
            elseif not PhysicsSync.WithinDeadband(m.tTo, tPose) then
              local nDt = s.nClock - (m.nLastRx or 0)
              m.tFrom = m.tCur
              m.tTo = tPose
              m.nAt = s.nClock
              m.nDur = (m.nLastRx == 0 or nDt > 0.5) and c_nWakeDur or Clamp(nDt, c_nMinInterpDur, c_nMaxInterpDur)
              m.bSettledOverlay = false
            end
            m.nLastRx = s.nClock
            local a = m.tMovedFrom
            if a == nil or (tPose[1] - a[1]) ^ 2 + (tPose[2] - a[2]) ^ 2 + (tPose[3] - a[3]) ^ 2 > c_nSettleM * c_nSettleM then
              m.tMovedFrom, m.nMovedAt = tPose, s.nClock
            end
          end
        end
      end
    end
  end
end

local GuestUpdate = function(_nDt, _tWorld)
  -- PERF-01: zero per-frame work when no dynamic toys are bound.
  if next(s.tClientObjs) == nil then
    return
  end
  local nSelf = SelfSlot()
  s.vPusher = PusherPos(_tWorld)
  -- The walking camera's kinematic FirstPersonCollider is what kicks toys (vanilla walkingcamera.lua names it so);
  -- the camera stands in when there is none.
  local vNear = s.vPusher
  if vNear == nil and _tWorld.CameraModeManager ~= nil then
    local bOk, v = pcall(_tWorld.CameraModeManager.GetPosYPRZoom, _tWorld.CameraModeManager)
    if bOk then vNear = v end
  end

  s.nClientPoseTimer = s.nClientPoseTimer - _nDt
  local bSendPoseTick = s.nClientPoseTimer <= 0
  if bSendPoseTick then
    s.nClientPoseTimer = c_nClientPoseInterval
  end

  if Bridge ~= nil then
    Bridge.BeginApply()
  end

  for nHandle, m in pairs(s.tClientObjs) do
    if m.tReseat ~= nil then
      FinishReseat(nHandle, m, s.tBound, _tWorld)
    end
    if m.nEnt ~= nil then
      local bHas, bTr = pcall(_tWorld.transform.HasTransform, _tWorld.transform, m.nEnt)
      if not (bHas and bTr == true) then
        s.tBound[m.nEnt] = nil
        m.nEnt = nil
      else
        -- Read Havok's local simulated position BEFORE applying our overlay (Case B).
        local sx, sy, sz = nil, nil, nil
        local bW, trSim = pcall(_tWorld.transform.CalculateWorldTransform, _tWorld.transform, m.nEnt)
        if bW and trSim ~= nil then
          sx, sy, sz = VecXYZ(trSim:GetPos())
          if m.tPrevSim ~= nil and vNear ~= nil and m.nOwner ~= nSelf and (s.nClock - m.nLastClaimAt) >= 0.25 then
            local dSimSq = (sx - m.tPrevSim[1]) ^ 2 + (sy - m.tPrevSim[2]) ^ 2 + (sz - m.tPrevSim[3]) ^ 2
            local dNearSq = (sx - vNear:GetX()) ^ 2 + (sz - vNear:GetZ()) ^ 2
            local nMinMove = math.max(c_nClaimSpeed * _nDt, 0.005)
            if dSimSq >= nMinMove * nMinMove and dNearSq <= c_nClaimRangeM * c_nClaimRangeM then
              m.nLastClaimAt = s.nClock
              local _, nSlot, nSeq = PhysicsSync.RequestLease(nHandle, nSelf)
              m.nClaimSlot, m.nClaimSeq = nSlot, nSeq
            end
          end
          if m.tPrevSim == nil then
            m.tPrevSim = {sx, sy, sz}
          else
            m.tPrevSim[1], m.tPrevSim[2], m.tPrevSim[3] = sx, sy, sz
          end
          -- Not right after our own kick: the host's grant is still on its way (a refused claim is re-seated later).
          -- CAR-02 (v0.6.3): the guest crashed after destroying a 2 s old re-seated toy body right after a Career join.
          if m.nOwner ~= nSelf and m.tTo ~= nil and m.tReseat == nil and s.nClock - (m.nMovedAt or m.nAt) >= c_nReseatSettle and
            s.nClock >= s.nReseatHoldUntil and s.nClock - (m.nSeatedAt or -99) >= c_nReseatMinAge and
            (m.nReseatN or 0) < c_nReseatMaxN and s.nClock - (m.nReseatStartAt or -999) >= c_nReseatStartGap and
            s.nClock - (m.nReseatAt or -10) >= c_nReseatGap and s.nClock - m.nLastClaimAt >= c_nReseatGap + c_nReseatSettle and
            (sx - m.tTo[1]) ^ 2 + (sy - m.tTo[2]) ^ 2 + (sz - m.tTo[3]) ^ 2 > c_nReseatM * c_nReseatM then
            -- Checked again after c_nReseatGap.
            if ZooHasAnimals(_tWorld) then
              m.nReseatAt = s.nClock
            else
              StartReseat(nHandle, m, m.tTo, math.sqrt((sx - m.tTo[1]) ^ 2 + (sy - m.tTo[2]) ^ 2 + (sz - m.tTo[3]) ^ 2))
            end
          end
        end

        local bHeldNow = ClaimHeld(m, nSelf)
        if m.nOwner == nSelf then
          m.bSettledOverlay = false
          -- We hold the active lease: stream our local Havok pose to Host at 10 Hz.
          if bSendPoseTick then
            local tRow = ReadEntityRow(_tWorld, nHandle, m.nEnt, nSelf, m.nLeaseSeq)
            if tRow ~= nil then
              SendGuest({k = "phys_pose", h = nHandle, r = tRow})
            end
          end
        elseif m.tFrom ~= nil and m.tTo ~= nil and not bHeldNow then
          if m.bHeld then
            m.bSettledOverlay = false
            -- A claim lapsed unanswered or refused (or the lease ended): glide from where the kick left the body
            -- instead of snapping it to the host pose in one frame.
            local tSim = PhysicsSync.DequantizePose(ReadEntityRow(_tWorld, nHandle, m.nEnt, 0, 0))
            if tSim ~= nil then
              m.tFrom, m.nAt, m.nDur = tSim, s.nClock, c_nRefusedGlide
            end
          end
          -- Smoothly interpolate and overlay authoritative pose; skip redundant SetTransform once settled at m.tTo (PERF-01).
          local nAlpha = m.nDur > 0 and ((s.nClock - m.nAt) / m.nDur) or 1
          local bSkipIdle = m.bSettledOverlay == true and nAlpha >= 1 and sx ~= nil and
            ((sx - m.tTo[1]) ^ 2 + (sy - m.tTo[2]) ^ 2 + (sz - m.tTo[3]) ^ 2) <= (c_nDeadbandM * c_nDeadbandM)
          if not bSkipIdle then
            local tCur = PhysicsSync.InterpolatePose(m.tFrom, m.tTo, nAlpha)
            m.tCur = tCur
            local q = PoseQ(tCur)
            if q ~= nil and TransformQ ~= nil and Vector3 ~= nil then
              pcall(_tWorld.transform.SetTransform, _tWorld.transform, m.nEnt,
                TransformQ.FromOrPos(q, Vector3:new(tCur[1], tCur[2], tCur[3])))
            end
            m.bSettledOverlay = nAlpha >= 1
          end
        end
        m.bHeld = bHeldNow
      end
    end
  end

  if Bridge ~= nil then
    Bridge.EndApply()
  end
end

-- ---- lease & packet dispatch ------------------------------------------------------------------------------

PhysicsSync.RequestLease = function(_nHandle, _nSlot)
  if not IsFinite(_nHandle) then
    return false
  end
  s.nLocalClaimSeq = s.nLocalClaimSeq + 1
  local nSlot = IsFinite(_nSlot) and math.floor(_nSlot) or SelfSlot()
  if IsHost() then
    local o = s.tHostObjs[_nHandle]
    if o == nil then return false end
    local bGranted, tNext = PhysicsSync.ArbitrateLease(o, nSlot, s.nLocalClaimSeq, s.nClock)
    o.nOwner = tNext.nOwner
    o.nLeaseSeq = tNext.nLeaseSeq
    o.nExpiresAt = tNext.nExpiresAt
    o.nGrantedAt = tNext.nGrantedAt
    return bGranted, o.nOwner, o.nLeaseSeq
  end
  SendGuest({k = "phys_claim", h = _nHandle, seq = s.nLocalClaimSeq})
  Log(string.format("claim sent h=%s slot=%s seq=%s", tostring(_nHandle), tostring(nSlot), tostring(s.nLocalClaimSeq)))
  return true, nSlot, s.nLocalClaimSeq
end

local OnLeaseClaim = function(_tMsg)
  if not IsHost() then
    return
  end
  local d = _tMsg.tData
  if not IsFinite(d.h) then
    return
  end
  local o = s.tHostObjs[d.h]
  if o == nil then
    return
  end
  local nClaimant = IsFinite(_tMsg.nSender) and math.floor(_tMsg.nSender) or 0
  local nSeq = IsFinite(d.seq) and math.floor(d.seq) or 0
  local nPrev = o.nOwner
  local bGranted, tNext = PhysicsSync.ArbitrateLease(o, nClaimant, nSeq, s.nClock)
  if not bGranted or nPrev ~= tNext.nOwner then
    Log(string.format("lease %s h=%s slot=%s seq=%s (owner %s -> %s)", bGranted and "grant" or "refuse",
      tostring(d.h), tostring(nClaimant), tostring(nSeq), tostring(nPrev), tostring(tNext.nOwner)))
  end
  o.nOwner = tNext.nOwner
  o.nLeaseSeq = tNext.nLeaseSeq
  o.nExpiresAt = tNext.nExpiresAt
  o.nGrantedAt = tNext.nGrantedAt
  if bGranted then
    -- Force next 0x31 tick to broadcast the new ownerSlot/leaseSeq.
    s.tSent[d.h] = nil
  end
end

local OnClientPose = function(_tMsg)
  if not IsHost() then
    return
  end
  local d = _tMsg.tData
  if not (IsFinite(d.h) and type(d.r) == "table" and #d.r >= 10) then
    return
  end
  local o = s.tHostObjs[d.h]
  if o == nil then
    return
  end
  local nSender = IsFinite(_tMsg.nSender) and math.floor(_tMsg.nSender) or 0
  if o.nOwner ~= nSender or s.nClock >= o.nExpiresAt then
    return -- drop poses from non-owners or expired leases
  end
  local tPose = PhysicsSync.DequantizePose(d.r)
  if tPose == nil then
    return
  end
  local a = Array()
  a[1] = d.h
  for i = 2, 10 do a[i] = d.r[i] end
  a[11] = o.nOwner
  a[12] = o.nLeaseSeq
  o.tRemoteRow = a
  o.nRemoteAt = s.nClock
  -- Renew rolling lease while active owner streams poses.
  o.nExpiresAt = s.nClock + c_nLeaseDur
end

-- ---- lifecycle --------------------------------------------------------------------------------------------

PhysicsSync.ResetSnapshot = function()
  -- A re-seat still loading would otherwise be left in the zoo beside the body it was meant to replace.
  for _, tObjs in ipairs({s.tClientObjs, s.tHostObjs}) do
    for _, m in pairs(tObjs) do
      if m.tReseat ~= nil then
        Trace("toy destroy loading body ent=%s", tostring(m.tReseat.nEnt))
        pcall(api.entity.DestroyEntity, m.tReseat.nEnt)
      end
    end
  end
  s.tReseating = {}
  s.nClock = 0
  s.nReseatHoldUntil = s.bTestGuest and 0 or c_nJoinReseatHold
  s.nScanTimer = 0
  s.nRosterTimer = 0
  s.nPartTimer = 0
  s.nClientPoseTimer = 0
  s.nCursor = 0
  s.tEntToHandle = {}
  s.tHostObjs = {}
  s.tSent = {}
  s.tParts = {}
  s.tRx = nil
  s.tClientObjs = {}
  s.tBound = {}
  s.tLocalPool = {}
  s.tAnimalPosCache = nil
  s.nAnimalCacheAt = nil
  s.tTestOut = {}
end

PhysicsSync.Install = function()
  if s.bInstalled then
    return
  end
  s.bInstalled = true
  PhysicsSync.ResetSnapshot()
  Log("installed")
end

PhysicsSync.Uninstall = function()
  s.bInstalled = false
  s.bTestGuest = false
  PhysicsSync.ResetSnapshot()
end

PhysicsSync.SetTestGuest = function(_bOn)
  s.bTestGuest = _bOn == true
  s.nReseatHoldUntil = 0 -- the test guest plays in its own zoo: no join, so no join hold
  if not s.bTestGuest then
    PhysicsSync.ResetSnapshot()
  end
end

PhysicsSync.Update = function(_nDt)
  if not s.bInstalled then
    return
  end
  local nDt = (IsFinite(_nDt) and _nDt > 0 and _nDt < 1.0) and _nDt or 0.016
  s.nClock = s.nClock + nDt
  local bHost = IsHost()
  local bGuest = not bHost and IsGuest()
  if not bHost and not bGuest then
    return
  end
  local tWorld = World()
  if tWorld == nil then
    return
  end
  if bHost then
    HostUpdate(nDt, tWorld)
  else
    GuestUpdate(nDt, tWorld)
  end
end

PhysicsSync.OnPacket = function(_tMsg)
  if not s.bInstalled or type(_tMsg) ~= "table" or type(_tMsg.tData) ~= "table" then
    return false
  end
  local d = _tMsg.tData
  if _tMsg.nType == c_nEventPacket and d.k == "phys_roster" then
    OnRoster(d)
    return true
  end
  if _tMsg.nType == c_nPresencePacket and d.k == "phys_claim" then
    OnLeaseClaim(_tMsg)
    return true
  end
  if _tMsg.nType == c_nPresencePacket and d.k == "phys_pose" then
    OnClientPose(_tMsg)
    return true
  end
  return false
end

-- A local build commit (e.g. food enrichment) just happened: no re-seat (body destroy) for c_nBuildHold s.
PhysicsSync.NoteLocalBuild = function()
  s.nReseatHoldUntil = math.max(s.nReseatHoldUntil or 0, s.nClock + c_nBuildHold)
end

PhysicsSync.GetStateForTest = function()
  return s
end

return PhysicsSync
