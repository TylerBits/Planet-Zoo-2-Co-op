"""Offline test for src/ovl_mod/pz2coop.physicssync.lua (run: python tools/test_physicssync.py).

Tests:
  1) Pure helpers: NormalizePrefabKey, QuantizePose/DequantizePose, InterpolatePose (antipodal + snap),
     WithinDeadband, and deterministic concurrent ArbitrateLease (anti-oscillation + expiry).
  2) Two independent Lua VMs (Host + Guest with disjoint entity IDs) joined by JSON packets:
     - Dynamic discovery (Flag_Enrichment with pid==nil; static pid~=nil ignored)
     - Zero-ID spatial roster binding and pruning on entity deletion
     - Quantized 10 Hz pose streaming via TakeRows / OnRows + 16-row per-tick cap
     - Smooth per-frame client interpolation inside Bridge.BeginApply() / EndApply()
     - Concurrent client lease claim (0x12 phys_claim) and pose relay (0x12 phys_pose)
"""
import json
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.physicssync.lua").read_text(encoding="utf-8")

HARNESS = r"""
log, packets, shownAt = {}, {}, {}
role, connected, selfSlot = "host", true, 0
applying, applyCount = false, 0
nextId, destroyed = 50000, {}
entities = {} -- id -> {name, pid, x, y, z, fx, fy, fz, ux, uy, uz, alive}
camPos = {0, 10, 0}

local function vec(x, y, z)
  return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}
end

local w = {
  spatial = {
    Flag_Enrichment = 274877906944,
    CylinderQuery = function(_, _b, _t, _r, _f, _o, _m)
      local out = {}
      for id, e in pairs(entities) do
        if e.alive ~= false then out[#out + 1] = id end
      end
      table.sort(out)
      return out
    end,
  },
  scenery_puppets = {
    EntityIDToPlacementID = function(_, id)
      local e = entities[id]
      return e and e.pid or nil
    end,
  },
  transform = {
    HasTransform = function(_, id)
      local e = entities[id]
      return e ~= nil and e.alive ~= false
    end,
    CalculateWorldTransform = function(_, id)
      local e = entities[id]
      assert(e ~= nil and e.alive ~= false, "dead entity " .. tostring(id))
      return {
        GetPos = function() return vec(e.x, e.y, e.z) end,
        GetF = function() return vec(e.fx, e.fy, e.fz) end,
        GetU = function() return vec(e.ux, e.uy, e.uz) end,
      }
    end,
    SetTransform = function(_, id, tr)
      assert(applying == true, "SetTransform called outside Bridge.BeginApply!")
      shownAt[id] = tr
    end,
  },
  CameraModeManager = {
    GetPosYPRZoom = function() return vec(camPos[1], camPos[2], camPos[3]) end,
  },
}

api = {
  world = { GetWorldAPIs = function() return w end },
  entity = {
    GetEntityName = function(id)
      local e = entities[id]
      return e and e.name or nil
    end,
    FindEntityByName = function(n)
      for id, e in pairs(entities) do
        if e.name == n and e.alive ~= false then return id end
      end
      return nil
    end,
    CreateRequestCompletionToken = function() return {} end,
    HaveRequestsCompleted = function() return true end,
    InstantiatePrefab = function(_sPrefab, sName, _tok, tr)
      nextId = nextId + 1
      entities[nextId] = {name = sName, pid = nil, x = tr.x, y = tr.y, z = tr.z,
        fx = tr.q.fx, fy = tr.q.fy, fz = tr.q.fz, ux = tr.q.ux, uy = tr.q.uy, uz = tr.q.uz}
      return nextId
    end,
    DestroyEntity = function(id)
      destroyed[#destroyed + 1] = id
      if entities[id] then entities[id].alive = false end
    end,
  },
  json = { GetArrayMetatable = function() return {} end },
}

local mods = {
  Vector3 = { new = function(_, x, y, z) return vec(x, y, z) end },
  Quaternion = {
    FromFU = function(f, u)
      return {fx = f:GetX(), fy = f:GetY(), fz = f:GetZ(), ux = u:GetX(), uy = u:GetY(), uz = u:GetZ()}
    end,
  },
  TransformQ = {
    FromOrPos = function(q, v)
      return {q = q, x = v:GetX(), y = v:GetY(), z = v:GetZ()}
    end,
  },
  ["PZ2Coop.Bridge"] = {
    Log = function(s) log[#log + 1] = s end,
    GetRole = function() return role end,
    IsPeerConnected = function() return connected end,
    GetSession = function() return {sPrivacy = "friends", tPrefs = {}} end,
    GetPlayers = function() return {}, selfSlot end,
    BeginApply = function() applying = true; applyCount = applyCount + 1 end,
    EndApply = function() applying = false end,
    IsApplying = function() return applying end,
    SendPacket = function(nType, sFile, tData)
      packets[#packets + 1] = {nType = nType, tData = tData}
    end,
  },
  ["PZ2Coop.Presence"] = {
    GetPeerPositions = function() return {} end,
  },
}

function require(name)
  if mods[name] then return mods[name] end
  error("unexpected require: " .. tostring(name))
end

function module(...)
  local m = {}
  return m
end
"""


def make_vm(role: str, self_slot: int):
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    lua.execute(HARNESS)
    lua.globals().role = role
    lua.globals().selfSlot = self_slot
    mod = lua.execute(SOURCE)
    lua.globals().PhysicsSync = mod
    mod.Install()
    mod.GetStateForTest().nReseatHoldUntil = 0  # the CAR-02 join hold has its own test
    return lua, mod


def to_py(val):
    if lupa.lua_type(val) != "table":
        return val
    keys = list(val.keys())
    if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
        return [to_py(val[i]) for i in range(1, len(keys) + 1)]
    return {k: to_py(val[k]) for k in keys}


def to_lua(lua, val):
    if isinstance(val, list):
        t = lua.table()
        for i, v in enumerate(val, 1):
            t[i] = to_lua(lua, v)
        return t
    if isinstance(val, dict):
        t = lua.table()
        for k, v in val.items():
            t[k] = to_lua(lua, v)
        return t
    return val


def wire_roundtrip(lua_dst, obj):
    raw = json.dumps(to_py(obj))
    return to_lua(lua_dst, json.loads(raw))


def test_pure_helpers():
    lua, M = make_vm("host", 0)

    # 1. NormalizePrefabKey
    assert M.NormalizePrefabKey("_Prefab en_large_ball_Game 49186") == "en_large_ball_game"
    assert M.NormalizePrefabKey("EN_Small_Ball 12") == "en_small_ball"
    assert M.NormalizePrefabKey("") is None

    # 2. QuantizePose & DequantizePose
    q = M.QuantizePose(12.346, -0.504, 99.999, 0.7071, 0.0, 0.7071, 0.0, 1.0, 0.0)
    q_py = to_py(q)
    assert q_py == [1235, -50, 10000, 707, 0, 707, 0, 1000, 0], f"bad quant: {q_py}"
    assert M.QuantizePose(float("nan"), 0, 0, 0, 0, 1, 0, 1, 0) is None

    row = to_lua(lua, [7, *q_py, 2, 15])
    pose, owner, seq = M.DequantizePose(row)
    p_py = to_py(pose)
    assert abs(p_py[0] - 12.35) < 1e-6 and abs(p_py[3] - 0.707) < 1e-6
    assert owner == 2 and seq == 15

    # 3. InterpolatePose: normal blend, antipodal guard, snap threshold
    p_from = to_lua(lua, [0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0])
    p_to = to_lua(lua, [2.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0])
    mid, snapped = M.InterpolatePose(p_from, p_to, 0.5)
    m_py = to_py(mid)
    assert not snapped and abs(m_py[0] - 1.0) < 1e-6 and abs(m_py[1] - 0.5) < 1e-6

    # Antipodal 180-deg flip (forward (0,0,1) -> (0,0,-1)): at alpha=0.5 blended length is 0 -> must snap basis
    p_flip = to_lua(lua, [1.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0])
    mid_flip, snapped_flip = M.InterpolatePose(p_from, p_flip, 0.5)
    mf_py = to_py(mid_flip)
    assert not snapped_flip
    assert abs(mf_py[0] - 0.5) < 1e-6
    assert abs(mf_py[5] - (-1.0)) < 1e-6, f"antipodal guard failed: {mf_py}"

    # Snap threshold (> 6.0 m)
    p_far = to_lua(lua, [10.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0])
    far_res, snapped_far = M.InterpolatePose(p_from, p_far, 0.1)
    assert snapped_far and abs(to_py(far_res)[0] - 10.0) < 1e-6

    # 4. Deadband
    p_micro = to_lua(lua, [0.002, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0])
    p_move = to_lua(lua, [0.02, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0])
    assert M.WithinDeadband(p_from, p_micro) is True
    assert M.WithinDeadband(p_from, p_move) is False

    # 5. Deterministic concurrent ArbitrateLease
    ok, lease = M.ArbitrateLease(None, 1, 1, 10.0)
    assert ok and lease.nOwner == 1 and lease.nLeaseSeq == 1

    # Peer 2 claims 0.10 s later (inside 0.25 s min hold) -> rejected, no ping-pong!
    ok2, lease2 = M.ArbitrateLease(lease, 2, 5, 10.10)
    assert (not ok2) and lease2.nOwner == 1 and lease2.nLeaseSeq == 1

    # Peer 2 claims 0.30 s later (past min hold, higher seq) -> granted deterministically
    ok3, lease3 = M.ArbitrateLease(lease2, 2, 5, 10.30)
    assert ok3 and lease3.nOwner == 2 and lease3.nLeaseSeq == 5

    # Lease expires after 0.5 s (at 10.85) -> Peer 3 can claim cleanly
    ok4, lease4 = M.ArbitrateLease(lease3, 3, 1, 10.85)
    assert ok4 and lease4.nOwner == 3 and lease4.nLeaseSeq == 6

    print("[test_physicssync] pure helpers PASS")


def test_two_vm_sync():
    h_lua, H = make_vm("host", 0)
    g_lua, G = make_vm("client", 1)

    # Host has 1 dynamic ball (id=1001, pid=nil) + 1 static melon (id=1002, pid=89)
    h_lua.execute("""
      entities[1001] = {name="_Prefab en_large_ball_Game 49186", pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}
      entities[1002] = {name="_Prefab EN_Melon_Game 46390", pid=89, x=12.0, y=0.0, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}
    """)
    # Guest has completely different entity ID (id=9001) slightly offset (0.3 m)
    g_lua.execute("""
      entities[9001] = {name="_Prefab en_large_ball_Game 77777", pid=nil, x=10.3, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}
      entities[9002] = {name="_Prefab EN_Melon_Game 88888", pid=12, x=12.0, y=0.0, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}
    """)

    # Roster sync over JSON wire
    roster_parts = H.BuildRoster()
    assert len(roster_parts) == 1
    assert len(roster_parts[1].a) == 1, "static melon with pid!=nil must not be in physics roster"
    handle = roster_parts[1].a[1][1]

    msg = g_lua.table(nType=0x30, tData=wire_roundtrip(g_lua, roster_parts[1]))
    assert G.OnPacket(msg) is True
    g_state = G.GetStateForTest()
    assert g_state.tClientObjs[handle] is not None
    assert g_state.tClientObjs[handle].nEnt == 9001

    # Host moves ball to x=11.0 and rotates 90 deg -> TakeRows -> OnRows -> smooth interpolation
    h_lua.execute("entities[1001].x = 11.0; entities[1001].fx = 1; entities[1001].fz = 0")
    rows = H.TakeRows()
    assert rows is not None and len(rows) == 1
    G.OnRows(wire_roundtrip(g_lua, rows))
    G.Update(0.05)
    assert g_lua.globals().applyCount >= 1
    tr_first = g_lua.globals().shownAt[9001]
    assert tr_first is not None and abs(tr_first.x - 11.0) < 0.02

    # Second move to x=12.0: verify intermediate interpolation (not instant teleport)
    h_lua.execute("entities[1001].x = 12.0")
    rows2 = H.TakeRows()
    G.OnRows(wire_roundtrip(g_lua, rows2))
    G.Update(0.05)  # half of 0.1s..0.2s window -> should be between 11.0 and 12.0
    tr_mid = g_lua.globals().shownAt[9001]
    assert 11.05 < tr_mid.x < 11.95, f"expected smooth mid pose, got x={tr_mid.x}"
    G.Update(0.25)  # finish interpolation
    tr_end = g_lua.globals().shownAt[9001]
    assert abs(tr_end.x - 12.0) < 0.02

    # Concurrent interaction: Guest (slot 1) claims lease & sends pose -> Host accepts and relays
    claim_msg = h_lua.table(nType=0x12, nSender=1, tData=to_lua(h_lua, {"k": "phys_claim", "h": handle, "seq": 1}))
    assert H.OnPacket(claim_msg) is True
    # Non-owner (slot 2) pose is dropped; owner (slot 1) pose is accepted
    bad_pose = h_lua.table(nType=0x12, nSender=2, tData=to_lua(h_lua, {
        "k": "phys_pose", "h": handle, "r": [handle, 9900, 50, 2000, 0, 0, 1000, 0, 1000, 0]
    }))
    H.OnPacket(bad_pose)
    good_pose = h_lua.table(nType=0x12, nSender=1, tData=to_lua(h_lua, {
        "k": "phys_pose", "h": handle, "r": [handle, 1350, 50, 2000, 0, 0, 1000, 0, 1000, 0]
    }))
    H.OnPacket(good_pose)
    H.Update(0.016)
    tr_host = h_lua.globals().shownAt[1001]
    assert tr_host is not None and abs(tr_host.x - 13.50) < 0.02, f"Host should apply owner pose, got {tr_host}"
    relayed = H.TakeRows()
    assert relayed is not None and relayed[1][2] == 1350 and relayed[1][11] == 1

    # Deletion pruning: destroy ball on Host -> next roster removes it on Guest
    h_lua.execute("entities[1001].alive = false")
    roster2 = H.BuildRoster()
    assert len(roster2[1].a) == 0
    G.OnPacket(g_lua.table(nType=0x30, tData=wire_roundtrip(g_lua, roster2[1])))
    assert G.GetStateForTest().tClientObjs[handle] is None

    print("[test_physicssync] two-VM sync PASS")


def test_row_cap():
    h_lua, H = make_vm("host", 0)
    # Spawn 30 dynamic balls -> TakeRows must cap at 16 per tick
    h_lua.execute("""
      for i = 1, 30 do
        entities[2000 + i] = {name="_Prefab en_small_ball_Game " .. i, pid=nil, x=i, y=0.5, z=0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}
      end
    """)
    H.BuildRoster()
    rows = H.TakeRows()
    assert rows is not None and len(rows) == 16, f"expected cap 16, got {len(rows) if rows else 0}"
    print("[test_physicssync] 16-row cap PASS")


def test_guest_slot2_claim_stream_reseat():
    """G4 P0: a guest in slot 2 kicks a toy. It must claim, keep its kicked Havok body (no host-pose fight while the
    claim is pending or held), stream phys_pose as slot 2 to the host, and the host's re-seat must not destroy the
    old body while the walker's FirstPersonCollider is on it."""
    h_lua, H = make_vm("host", 0)
    g_lua, G = make_vm("client", 2)
    ball = "entities[%d] = {name='_Prefab en_large_ball_Game %d', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}"
    pusher = "entities[%d] = {name='FirstPersonCollider', pid=1, x=%f, y=0.9, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}"
    h_lua.execute(ball % (1001, 1))
    g_lua.execute(ball % (9001, 2))
    g_lua.execute(pusher % (9500, 8.5))
    hs, gs = H.GetStateForTest(), G.GetStateForTest()

    parts = H.BuildRoster()
    handle = parts[1].a[1][1]
    G.OnPacket(g_lua.table(nType=0x30, tData=wire_roundtrip(g_lua, parts[1])))
    assert gs.tClientObjs[handle].nEnt == 9001
    G.OnRows(wire_roundtrip(g_lua, H.TakeRows()))
    G.Update(0.05)
    G.Update(0.3)

    def guest_out(kind):
        return [p.tData for p in to_list(g_lua.globals().packets) if p.tData.k == kind]

    def stale_row(owner, seq):
        return wire_roundtrip(g_lua, [[handle, 1000, 50, 2000, 0, 0, 1000, 0, 1000, 0, owner, seq]])

    # The walker kicks the guest's ball: Havok moves it 0.2 m in one frame next to the pusher.
    g_lua.execute("packets = {}; shownAt = {}; entities[9001].x = 10.2")
    G.Update(0.05)
    claims = guest_out("phys_claim")
    assert claims, "guest never sent phys_claim for the kicked toy"
    # A host row sent before the grant (owner 0, old spot) arrives while the claim is pending.
    G.OnRows(stale_row(0, 0))
    g_lua.execute("entities[9001].x = 10.4")
    G.Update(0.05)
    assert g_lua.globals().shownAt[9001] is None, "pending claim: host pose overwrote the kicked body (Havok pose fight)"

    # Host grants the claim to the sender's slot (2) and broadcasts the new owner.
    H.OnPacket(h_lua.table(nType=0x12, nSender=2, tData=to_lua(h_lua, {"k": "phys_claim", "h": handle, "seq": claims[-1].seq})))
    assert hs.tHostObjs[handle].nOwner == 2
    grant = H.TakeRows()
    assert grant is not None and grant[1][11] == 2
    G.OnRows(wire_roundtrip(g_lua, grant))
    assert gs.tClientObjs[handle].nOwner == 2

    g_lua.execute("packets = {}; entities[9001].x = 10.9")
    G.Update(0.11)
    poses = guest_out("phys_pose")
    assert poses, "guest slot 2 holds the lease but never streamed phys_pose (SelfSlot mismatch)"
    assert poses[-1].r[11] == 2 and poses[-1].r[2] == 1090, f"bad streamed row {to_py(poses[-1].r)}"
    assert g_lua.globals().shownAt[9001] is None, "owned toy was overwritten by the host pose"

    # Host receives the slot-2 pose and renews the lease.
    H.OnPacket(h_lua.table(nType=0x12, nSender=2, tData=wire_roundtrip(h_lua, poses[-1])))
    o = hs.tHostObjs[handle]
    assert o.tRemoteRow is not None and o.tRemoteRow[2] == 1090, "host dropped the slot-2 pose"

    # Lease expires with the host's walker standing on its old body: re-seat must wait until it is clear.
    h_lua.execute(pusher % (1500, 10.0))
    H.Update(0.6)
    assert o.tReseat is not None, "lease expiry did not start the re-seat"
    H.Update(0.05)
    H.Update(0.05)
    assert 1001 not in to_list(h_lua.globals().destroyed), "re-seat destroyed the body under the FirstPersonCollider"
    assert o.nEnt == 1001 and o.tReseat is not None
    h_lua.execute("entities[1500].x = 30.0")
    H.Update(0.05)
    assert 1001 in to_list(h_lua.globals().destroyed) and o.tReseat is None and o.nEnt != 1001
    assert hs.tEntToHandle[o.nEnt] == handle
    # A guest never holds slot 0: the solo test guest on a hosting bridge (self=0) still claims as a guest slot.
    _, G0 = make_vm("client", 0)
    ok0, slot0, _seq0 = G0.RequestLease(handle)
    assert ok0 and slot0 == 1, f"guest on a self=0 bridge claimed as slot {slot0}"
    glog = " | ".join(to_list(g_lua.globals().log))
    hlog = " | ".join(to_list(h_lua.globals().log))
    assert "claim sent h=%d slot=2" % handle in glog and "lease granted h=%d slot=2" % handle in glog, glog
    assert "lease grant h=%d slot=2" % handle in hlog and "lease expire h=%d slot=2" % handle in hlog, hlog
    assert "waits: walker on old body 1001" in hlog and "re-seat h=%d done 1001" % handle in hlog, hlog
    print("[test_physicssync] guest slot 2 claim/stream/reseat PASS")


def test_guest_reseats_creeping_toy():
    """G4: a host ball still creeping (under 10 cm, but past the 0.5 cm deadband every row) must still get the guest's
    body re-seated at the synced pose; a stream that never goes fully quiet used to block the re-seat forever."""
    h_lua, H = make_vm("host", 0)
    g_lua, G = make_vm("client", 1)
    h_lua.execute("entities[1001] = {name='_Prefab en_large_ball_Game 1', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    g_lua.execute("entities[9001] = {name='_Prefab en_large_ball_Game 2', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    parts = H.BuildRoster()
    handle = parts[1].a[1][1]
    G.OnPacket(g_lua.table(nType=0x30, tData=wire_roundtrip(g_lua, parts[1])))
    m = G.GetStateForTest().tClientObjs[handle]
    h_lua.execute("entities[1001].x = 22.0")  # host hit it 12 m away; the guest body stays at 10.0
    for i in range(40):  # 4 s of rows, creeping 0.8 cm per row
        h_lua.execute("entities[1001].x = entities[1001].x + 0.008")
        G.OnRows(wire_roundtrip(g_lua, H.TakeRows()))
        G.Update(0.1)
        if m.tReseat is not None or m.bReseated:
            break
    assert m.tReseat is not None or m.bReseated, "creeping host pose blocked the guest re-seat (ghost body stays)"
    print("[test_physicssync] creeping toy re-seat PASS")


def test_reseat_wait_is_bounded():
    """A walker parked on the old body must not keep two solid bodies loaded forever: after the wait cap the new
    body is dropped (never the one under the FirstPersonCollider), and a walker on both bodies keeps waiting."""
    lua, M = make_vm("client", 1)
    assert M.ReseatAction(False, False, 0.0) == "swap"
    assert M.ReseatAction(True, False, 1.0) == "wait"
    assert M.ReseatAction(True, False, 3.0) == "abort"
    assert M.ReseatAction(True, True, 30.0) == "wait"

    h_lua, H = make_vm("host", 0)
    g_lua, G = make_vm("client", 1)
    h_lua.execute("entities[1001] = {name='_Prefab en_large_ball_Game 1', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    g_lua.execute("entities[9001] = {name='_Prefab en_large_ball_Game 2', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    parts = H.BuildRoster()
    handle = parts[1].a[1][1]
    G.OnPacket(g_lua.table(nType=0x30, tData=wire_roundtrip(g_lua, parts[1])))
    m = G.GetStateForTest().tClientObjs[handle]
    h_lua.execute("entities[1001].x = 22.0")  # host ball 12 m off; the guest's walker parks on its old body
    g_lua.execute("entities[9500] = {name='FirstPersonCollider', pid=1, x=10.0, y=0.9, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    new_ent = None
    for _ in range(80):
        G.OnRows(wire_roundtrip(g_lua, H.TakeRows()))
        G.Update(0.1)
        if m.tReseat is not None:
            new_ent = new_ent or m.tReseat.nEnt
    assert new_ent is not None, "re-seat never started"
    destroyed = to_list(g_lua.globals().destroyed)
    assert 9001 not in destroyed, "destroyed the body under the FirstPersonCollider"
    assert new_ent in destroyed and m.nEnt == 9001, f"double body kept: destroyed={destroyed} nEnt={m.nEnt}"
    assert "aborted after" in " | ".join(to_list(g_lua.globals().log))
    print("[test_physicssync] bounded re-seat wait PASS")


def _drifted_guest(hold):
    """Host ball hit 12 m away; the guest body stays put. Returns (g_lua, G, m)."""
    h_lua, H = make_vm("host", 0)
    g_lua, G = make_vm("client", 1)
    if hold:
        G.GetStateForTest().nReseatHoldUntil = 15.0
    h_lua.execute("entities[1001] = {name='_Prefab en_large_ball_Game 1', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    g_lua.execute("entities[9001] = {name='_Prefab en_large_ball_Game 2', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    parts = H.BuildRoster()
    G.OnPacket(g_lua.table(nType=0x30, tData=wire_roundtrip(g_lua, parts[1])))
    m = G.GetStateForTest().tClientObjs[parts[1].a[1][1]]
    h_lua.execute("entities[1001].x = 22.0")
    G.OnRows(wire_roundtrip(g_lua, H.TakeRows()))
    return g_lua, G, m


def test_no_reseat_right_after_join():
    """CAR-02: the guest crashed after re-seating toys in the first seconds of a Career join. No re-seat may start
    before the join hold ends; it still starts after."""
    g_lua, G, m = _drifted_guest(hold=True)
    for _ in range(140):  # 14 s
        G.Update(0.1)
    assert m.tReseat is None and not m.bReseated, "re-seat started inside the join hold"
    for _ in range(30):
        G.Update(0.1)
    assert m.tReseat is not None or m.bReseated, "re-seat never started after the join hold"
    print("[test_physicssync] join re-seat hold PASS")


def test_reseat_capped_and_held_after_build():
    """Reports #16-#19: one toy re-seated every ~10 s, then a crash right after a local enrichment commit.
    A local build holds re-seats; one object is re-seated at most c_nReseatMaxN times."""
    g_lua, G, m = _drifted_guest(hold=False)
    G.NoteLocalBuild()
    for _ in range(90):  # 9 s inside the build hold
        G.Update(0.1)
    assert m.tReseat is None and not m.bReseated, "re-seat started right after a local build"
    for _ in range(40):
        G.Update(0.1)
    assert m.tReseat is not None or m.bReseated, "re-seat never started after the build hold"
    m.nReseatN = 2  # cap reached: never again, however far it drifts
    m.tReseat, m.bReseated = None, False
    g_lua.execute("for _, e in pairs(entities) do e.x = e.x + 40 end")
    for _ in range(900):
        G.Update(0.1)
    assert m.tReseat is None and not m.bReseated, "re-seat beyond the per-object cap"
    print("[test_physicssync] re-seat cap + build hold PASS")


def test_fresh_reseat_body_not_destroyed_again():
    """CAR-02: the crash followed destroying a re-seated body only 2 s old. A body that drifts again right after its
    re-seat must keep living for the minimum age."""
    g_lua, G, m = _drifted_guest(hold=False)
    for _ in range(60):
        G.Update(0.1)
        if m.bReseated:
            break
    assert m.bReseated, "first re-seat never finished"
    young = m.nEnt
    g_lua.execute(f"entities[{young}].x = 30.0")  # the fresh body rolls off again
    for _ in range(90):  # 9 s
        G.Update(0.1)
    assert young not in to_list(g_lua.globals().destroyed) and m.tReseat is None, "young re-seated body was replaced"
    for _ in range(40):
        G.Update(0.1)
    assert m.tReseat is None and young not in to_list(g_lua.globals().destroyed), "second re-seat inside the start gap"
    for _ in range(600):  # past c_nReseatStartGap
        G.Update(0.1)
    assert m.tReseat is not None or young in to_list(g_lua.globals().destroyed), "never re-seated after min age"
    assert "(age " in " | ".join(to_list(g_lua.globals().log)), "destroy line not logged"
    print("[test_physicssync] re-seat min body age PASS")


def test_no_reseat_while_animal_uses_toy():
    """PHY-03 (report #15): the guest crashed about a second after a second solid barrel feeder was loaded over the one
    an animal was using. No new body may be loaded while an animal is at the toy; it is replaced once the animal left."""
    g_lua, G, m = _drifted_guest(hold=False)
    g_lua.execute("""
      entities[7000] = {name='Animal', pid=1, x=10.5, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}
      api.world.GetWorldAPIs().animalsDataHelpers = {AnimalListType_Habitat = 1, GetAllAnimalEntities = function() return {7000} end}
    """)
    for _ in range(60):
        G.Update(0.1)
        assert m.tReseat is None and not m.bReseated, "second body loaded while an animal uses the toy"
    # Reports #16-#23: animals further off crashed too. Any animal in the zoo means no body swap at all.
    g_lua.execute("entities[7000].x = 400.0")
    for _ in range(900):
        G.Update(0.1)
        assert m.tReseat is None and not m.bReseated, "toy body swapped in a zoo that has animals"
    assert not to_list(g_lua.globals().destroyed), "toy body destroyed in a zoo that has animals"
    g_lua.execute("api.world.GetWorldAPIs().animalsDataHelpers.GetAllAnimalEntities = function() return {} end")
    for _ in range(30):
        G.Update(0.1)
    assert m.tReseat is not None or m.bReseated, "toy never re-seated in a zoo without animals"
    print("[test_physicssync] no re-seat at an animal PASS")


def test_host_never_swaps_body_in_animal_zoo():
    """CRS-01 (report #30): the host crashed 2.6 s after swapping a ball's body when a guest's kick ended. In a zoo with
    animals the host keeps its body, draws and sends the toy where the guest left it, and lets go once its own body moves."""
    h_lua, H = make_vm("host", 0)
    h_lua.execute("""
      entities[1001] = {name='_Prefab en_large_ball_Game 1', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}
      entities[7000] = {name='Animal', pid=1, x=400.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}
      api.world.GetWorldAPIs().animalsDataHelpers = {AnimalListType_Habitat = 1, GetAllAnimalEntities = function() return {7000} end}
    """)
    handle = H.BuildRoster()[1].a[1][1]
    H.OnPacket(h_lua.table(nType=0x12, nSender=2, tData=to_lua(h_lua, {"k": "phys_claim", "h": handle, "seq": 1})))
    H.OnPacket(h_lua.table(nType=0x12, nSender=2, tData=to_lua(h_lua, {"k": "phys_pose", "h": handle,
        "r": [handle, 1500, 50, 2000, 0, 0, 1000, 0, 1000, 0, 2, 1]})))
    o = H.GetStateForTest().tHostObjs[handle]
    assert o.tRemoteRow is not None
    H.Update(0.6)
    for _ in range(40):
        H.Update(0.1)
    assert o.nOwner == 0 and o.tReseat is None and o.nEnt == 1001, "host swapped a toy body in a zoo that has animals"
    assert not to_list(h_lua.globals().destroyed), "host destroyed a toy body in a zoo that has animals"
    assert h_lua.globals().shownAt[1001] is not None, "toy not drawn where the guest left it"
    H.GetStateForTest().tSent[handle] = None
    row = H.TakeRows()[1]
    assert row[2] == 1500 and row[11] == 0, f"host streams its stale body: {to_py(row)}"
    assert H.BuildRoster()[1].a[1][3] == 1500, "roster lists the stale body"
    # Somebody pushes the host's own body: the host's simulation counts again.
    h_lua.execute("entities[1001].x = 10.6")
    H.Update(0.1)
    H.GetStateForTest().tSent[handle] = None
    assert H.TakeRows()[1][2] == 1060, "moved host body is still hidden"
    print("[test_physicssync] host keeps the body in an animal zoo PASS")


def test_refused_claim_glides_back():
    """A claim the host never grants: once the 0.6 s pending window ends, the overlay must glide from the kicked
    pose to the host pose, not snap there in one frame."""
    h_lua, H = make_vm("host", 0)
    g_lua, G = make_vm("client", 1)
    h_lua.execute("entities[1001] = {name='_Prefab en_large_ball_Game 1', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    g_lua.execute("entities[9001] = {name='_Prefab en_large_ball_Game 2', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    g_lua.execute("entities[9500] = {name='FirstPersonCollider', pid=1, x=8.5, y=0.9, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    parts = H.BuildRoster()
    handle = parts[1].a[1][1]
    G.OnPacket(g_lua.table(nType=0x30, tData=wire_roundtrip(g_lua, parts[1])))
    G.OnRows(wire_roundtrip(g_lua, H.TakeRows()))
    G.Update(0.05)
    G.Update(0.3)
    g_lua.execute("entities[9001].x = 11.0")  # kicked 1 m; the claim goes out but is never granted
    G.Update(0.05)
    assert [p for p in to_list(g_lua.globals().packets) if p.tData.k == "phys_claim"], "no claim sent"
    G.OnRows(wire_roundtrip(g_lua, [[handle, 1000, 50, 2000, 0, 0, 1000, 0, 1000, 0, 0, 0]]))
    g_lua.execute("shownAt = {}")
    xs = []
    for _ in range(24):
        G.Update(0.05)
        tr = g_lua.globals().shownAt[9001]
        if tr is not None:
            xs.append(tr.x)
    assert xs, "overlay never resumed after the claim lapsed"
    assert xs[0] > 10.5, f"refused claim snapped to the host pose in one frame: first x={xs[0]}"
    assert abs(xs[-1] - 10.0) < 0.01, f"glide did not end at the host pose: {xs}"
    print("[test_physicssync] refused claim glide PASS")


def test_idle_zero_overhead():
    """PERF-01: guest with 0 toys skips CameraModeManager/BeginApply, and settled toys skip redundant SetTransform."""
    h_lua, H = make_vm("host", 0)
    g_lua, G = make_vm("client", 1)
    # Count BeginApply / SetTransform calls on idle guest with 0 toys
    g_lua.execute("""
    idleCalls = {apply = 0, cam = 0, setTr = 0}
    local origBegin = _G.__origBegin
    local br = require("PZ2Coop.Bridge")
    local rawBegin = br.BeginApply
    br.BeginApply = function(...) idleCalls.apply = idleCalls.apply + 1 return rawBegin(...) end
    local tw = api.world.GetWorldAPIs()
    local rawCam = tw.CameraModeManager.GetPosYPRZoom
    tw.CameraModeManager.GetPosYPRZoom = function(...) idleCalls.cam = idleCalls.cam + 1 return rawCam(...) end
    local rawSet = tw.transform.SetTransform
    tw.transform.SetTransform = function(...) idleCalls.setTr = idleCalls.setTr + 1 return rawSet(...) end
    """)
    for _ in range(10):
        G.Update(0.016)
    c = g_lua.globals().idleCalls
    assert c.apply == 0 and c.cam == 0 and c.setTr == 0, f"PERF-01: empty guest did per-frame work: apply={c.apply} cam={c.cam} setTr={c.setTr}"

    # Bind 1 toy, settle it to target pose, then verify subsequent idle frames skip redundant SetTransform
    h_lua.execute("entities[1001] = {name='_Prefab en_large_ball_Game 1', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    g_lua.execute("entities[9001] = {name='_Prefab en_large_ball_Game 2', pid=nil, x=10.0, y=0.5, z=20.0, fx=0, fy=0, fz=1, ux=0, uy=1, uz=0}")
    parts = H.BuildRoster()
    G.OnPacket(g_lua.table(nType=0x30, tData=wire_roundtrip(g_lua, parts[1])))
    G.OnRows(wire_roundtrip(g_lua, H.TakeRows()))
    for _ in range(10):
        G.Update(0.05)  # settle interpolation
    g_lua.execute("idleCalls.setTr = 0")
    for _ in range(20):
        G.Update(0.016)
    assert g_lua.globals().idleCalls.setTr == 0, f"PERF-01: settled idle toy called SetTransform {g_lua.globals().idleCalls.setTr} times in 20 frames"
    print("[test_physicssync] idle zero overhead PASS")


def to_list(t):
    return [t[i] for i in range(1, len(t) + 1)] if t is not None else []


if __name__ == "__main__":
    test_pure_helpers()
    test_two_vm_sync()
    test_row_cap()
    test_guest_slot2_claim_stream_reseat()
    test_guest_reseats_creeping_toy()
    test_reseat_wait_is_bounded()
    test_no_reseat_right_after_join()
    test_fresh_reseat_body_not_destroyed_again()
    test_reseat_capped_and_held_after_build()
    test_no_reseat_while_animal_uses_toy()
    test_host_never_swaps_body_in_animal_zoo()
    test_refused_claim_glides_back()
    test_idle_zero_overhead()
    print("ALL PHYSICSSYNC OFFLINE TESTS PASSED")
