#!/usr/bin/env python3
"""Builds the custom jump clips (build/Anims.ovl) from a CC0 motion, fitted to the four player bodies.

The clips are near-still poses (stand, rise, fall, crouch); the game's crossfades make the motion, timed by the jump physics
(Presence.StepJumpClip). A played-through clip cannot be used: the game starts a new base clip at the relative position
of the old one, so it would begin somewhere in the middle (measured live 2026-12-21).

Motion: Jump_Start / Jump_Loop / Jump_Land of the Universal Animation Library by Quaternius (CC0 1.0), kept as bone
transforms in assets/ual_jump_cc0.npz. Body proportions and the standing pose are measured from the installed game at
build time and cached in build/; neither they nor the .ovl go into Git.

  python tools/build_jump_anim.py                        build + check every frame
  python tools/build_jump_anim.py --import-source a.zip  make assets/ual_jump_cc0.npz again from the original pack
"""

from __future__ import annotations

import argparse
import json
import re
import struct
import sys
import tempfile
import zipfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import anim_ovl  # noqa: E402

REPO = Path(__file__).resolve().parents[1]
SOURCE = REPO / "assets" / "ual_jump_cc0.npz"
RIGS = REPO / "build" / "jump_rigs.npz"
OUT = REPO / "build" / "Anims.ovl"
FPS = 30.0
GROUPS = ("AF", "AM", "TF", "TM")

HOLD = 31  # frames of a still pose (1 s)
RISE_AT = 8  # Jump_Start frame: knees driving up, arms on the way up
FALL_REACH = 0.6  # 0 = hanging legs of Jump_Loop, 1 = legs stretched for the touchdown (first frame of Jump_Land)
CROUCH_AT, CROUCH_DEPTH = 4, 0.55  # Jump_Land frame; share of its knee bend, made for a much higher jump

# bone group: (parent group, source bone, game bones that move rigidly with it; the first one is its joint)
CHAIN = {
    "hips": (None, "DEF-hips", r"c_hips|c_root"),
    "spine1": ("hips", "DEF-spine.001", r"c_spine1"),
    "spine2": ("spine1", "DEF-spine.002", r"c_spine2"),
    "chest": ("spine2", "DEF-spine.003", r"c_chest"),
    "neck": ("chest", "DEF-neck", r"c_neck1|c_neck2|c_neck"),
    "head": ("neck", "DEF-head", r"c_head"),
}
for _s, _S in (("l", "L"), ("r", "R")):
    CHAIN |= {
        f"{_s}_clavicle": ("chest", f"DEF-shoulder.{_S}", rf"{_s}_clavicle"),
        f"{_s}_armUpr": (f"{_s}_clavicle", f"DEF-upper_arm.{_S}", rf"{_s}_armUpr.*"),
        f"{_s}_armLwr": (f"{_s}_armUpr", f"DEF-forearm.{_S}", rf"{_s}_armLwr.*"),
        f"{_s}_hand": (f"{_s}_armLwr", f"DEF-hand.{_S}", rf"{_s}_hand|{_s}_attach|{_s}_finger.*"),
        f"{_s}_legUpr": ("hips", f"DEF-thigh.{_S}", rf"{_s}_legUpr.*"),
        f"{_s}_legLwr": (f"{_s}_legUpr", f"DEF-shin.{_S}", rf"{_s}_legLwr.*"),
        f"{_s}_foot": (f"{_s}_legLwr", f"DEF-foot.{_S}", rf"{_s}_foot"),
        f"{_s}_toe": (f"{_s}_foot", f"DEF-toe.{_S}", rf"{_s}_toe"),
    }
NAMES = list(CHAIN)
SRC_CLIPS = {"idle": "Idle_Loop", "start": "Jump_Start", "air": "Jump_Loop", "land": "Jump_Land"}


# --- quaternions (x y z w) ---
def qmul(a, b):
    ax, ay, az, aw = np.moveaxis(a, -1, 0)
    bx, by, bz, bw = np.moveaxis(b, -1, 0)
    return np.stack([aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
                     aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz], -1)


def qinv(q):
    return q * np.array([-1.0, -1, -1, 1])


def qrot(q, v):
    u, w = q[..., :3], q[..., 3:]
    t = 2 * np.cross(u, v)
    return v + w * t + np.cross(u, t)


def qnorm(q):
    return q / np.linalg.norm(q, axis=-1, keepdims=True)


def qlerp(a, b, f):
    b = b * np.where((a * b).sum(-1, keepdims=True) < 0, -1.0, 1.0)
    return qnorm(a + (b - a) * f)


def qbetween(a, b):
    a, b = qnorm(a), qnorm(b)
    return qnorm(np.concatenate([np.cross(a, b), 1 + (a * b).sum(-1, keepdims=True)], -1))


# --- source motion ---
def import_source(pack: Path) -> None:
    kinds = {5121: "u1", 5123: "<u2", 5125: "<u4", 5126: "<f4"}
    with zipfile.ZipFile(pack) as z:
        raw = z.read(next(n for n in z.namelist() if n.endswith(".glb")))
        licence = z.read(next(n for n in z.namelist() if n.lower().endswith("license.txt"))).decode("utf-8")
    if "CC0 1.0" not in licence:
        sys.exit("the pack's License.txt does not say CC0 1.0")
    size = struct.unpack_from("<I", raw, 12)[0]
    gltf, blob = json.loads(raw[20:20 + size]), raw[28 + size:]
    nodes = gltf["nodes"]
    parent = {c: i for i, n in enumerate(nodes) for c in n.get("children", [])}
    index = {n.get("name"): i for i, n in enumerate(nodes)}

    def read(i):
        a = gltf["accessors"][i]
        view = gltf["bufferViews"][a["bufferView"]]
        width = {"SCALAR": 1, "VEC3": 3, "VEC4": 4}[a["type"]]
        at = view.get("byteOffset", 0) + a.get("byteOffset", 0)
        return np.frombuffer(blob, kinds[a["componentType"]], a["count"] * width, at).reshape(-1, width).astype(float)

    out = {}
    for key, name in SRC_CLIPS.items():
        anim = next(a for a in gltf["animations"] if a["name"] == name)
        end = max(gltf["accessors"][s["input"]]["max"][0] for s in anim["samplers"])
        times = np.arange(int(round(end * FPS)) + 1) / FPS
        rot = [np.tile(np.array(n.get("rotation", [0, 0, 0, 1]), float), (len(times), 1)) for n in nodes]
        pos = [np.tile(np.array(n.get("translation", [0, 0, 0]), float), (len(times), 1)) for n in nodes]
        for c in anim["channels"]:
            s, node, path = anim["samplers"][c["sampler"]], c["target"]["node"], c["target"]["path"]
            if path not in ("rotation", "translation"):
                continue
            t, v = read(s["input"])[:, 0], read(s["output"])
            hi = np.clip(np.searchsorted(t, times), min(1, len(t) - 1), len(t) - 1)
            lo = np.maximum(hi - 1, 0)
            f = np.clip((times - t[lo]) / np.maximum(t[hi] - t[lo], 1e-9), 0, 1)[:, None]
            if path == "rotation":
                rot[node] = qlerp(v[lo], v[hi], f)
            else:
                pos[node] = v[lo] + (v[hi] - v[lo]) * f

        def world(i):
            if i not in parent:
                return rot[i], pos[i]
            pr, pp = world(parent[i])
            return qmul(pr, rot[i]), pp + qrot(pr, pos[i])

        pairs = [world(index[CHAIN[n][1]]) for n in NAMES]
        # The game's X axis points the other way: mirror, left stays left.
        out[key + "_q"] = (np.stack([p[0] for p in pairs], 1) * np.array([1, -1, -1, 1])).astype("f4")
        out[key + "_p"] = (np.stack([p[1] for p in pairs], 1) * np.array([-1, 1, 1])).astype("f4")
    SOURCE.parent.mkdir(exist_ok=True)
    np.savez_compressed(SOURCE, **out)
    print(f"[build_jump_anim] wrote {SOURCE} ({SOURCE.stat().st_size} bytes)")


# --- the player's own game files: names and first standing frame of each body ---
def load_rigs() -> dict[str, np.ndarray]:
    sys.path.insert(0, str(REPO / "tools"))
    from build_ovl_mod import find_game_dir, load_cobra

    game = find_game_dir()
    if game is None:
        sys.exit("Planet Zoo 2 not found")
    path = game / "Win64" / "ovldata" / "Content0" / "Characters" / "Guests" / "Guests.ovl"
    stamp = f"{path.stat().st_size}:{path.stat().st_mtime_ns}"
    if RIGS.is_file():
        cached = dict(np.load(RIGS))
        if str(cached.get("stamp")) == stamp:
            return cached
    archive = load_cobra()()
    archive.load(str(path), {})
    out = {"stamp": np.array(stamp)}
    for g in GROUPS:
        clip = archive.loaders[f"{g.lower()}$standbaseidle01.bani"]
        pool, at = clip.root_ptr
        _p, i, _o, start, frames, _len, bones, _mode = struct.unpack_from("<QIIIIfHH", pool.data.getvalue(), at)
        target = pool.offset_2_link[at]
        owner = next(x for x in archive.loaders.values() if x.ext == ".banis" and x.root_ptr == target)
        buf = owner.data_entry.buffer_datas[0]
        scale, bias, packed, keys = struct.unpack_from("<ffII", buf, i * 16)
        assert packed >> 24 == bones
        first = (i + keys) * 16 + start * 12
        q, p = anim_ovl.decode_keys(buf[first:first + bones * 12], 1, bones, scale, bias)
        with tempfile.TemporaryDirectory() as tmp:
            archive.loaders[f"{g.lower()}.ms2"].extract(lambda n: str(Path(tmp) / n))
            ms2 = (Path(tmp) / f"{g.lower()}.ms2").read_bytes()
        names = ms2[ms2.index(b"def_c_root_joint\0"):].split(b"\0", bones)[:bones]
        out |= {g + "_q": q[0], g + "_p": p[0], g + "_n": np.array([n.decode("ascii") for n in names])}
    RIGS.parent.mkdir(exist_ok=True)
    np.savez_compressed(RIGS, **out)
    return out


def split_bones(names) -> tuple[np.ndarray, list[int]]:
    """Group index of every bone, and the joint bone of every group. Face, hair, hat, jaw ... go with the head."""
    short = [re.sub(r"^def_|_joint\w*$", "", str(n)) for n in names]
    owner = np.full(len(short), NAMES.index("head"))
    for i, n in enumerate(short):
        for g, (_p, _s, pattern) in CHAIN.items():
            if re.fullmatch(pattern, n):
                owner[i] = NAMES.index(g)
    joints = [short.index(CHAIN[g][2].split("|")[0].replace(".*", "")) for g in NAMES]
    return owner, joints


# --- timeline: source poses as deltas from the source's own standing pose ---
def sample(src, key, times):
    at = np.clip(np.asarray(times) * FPS, 0, len(src[key + "_q"]) - 1)
    lo = np.floor(at).astype(int)
    hi = np.minimum(lo + 1, len(src[key + "_q"]) - 1)
    f = (at - lo)[:, None, None]
    q = qlerp(src[key + "_q"][lo].astype(float), src[key + "_q"][hi].astype(float), f)
    p = src[key + "_p"][lo] * (1 - f) + src[key + "_p"][hi] * f
    q0, p0 = src["idle_q"][:1].astype(float), src["idle_p"][:1].astype(float)
    return qnorm(qmul(q, qinv(qnorm(q0)))), p - p0


def timelines(src) -> dict[str, tuple[np.ndarray, np.ndarray]]:
    hips = NAMES.index("hips")
    rise = sample(src, "start", np.full(HOLD, RISE_AT / FPS))
    loop = sample(src, "air", np.arange(len(src["air_q"])) / FPS)
    reach = sample(src, "land", np.zeros(len(src["air_q"])))
    fall = qlerp(loop[0], reach[0], FALL_REACH), loop[1] * (1 - FALL_REACH) + reach[1] * FALL_REACH
    crouch = sample(src, "land", np.full(HOLD, CROUCH_AT / FPS))
    crouch[1][:, hips, 1] *= CROUCH_DEPTH
    stand = sample(src, "idle", np.zeros(HOLD))  # no change = the body's own standing pose
    return {"$PZ2CoopJumpStand": stand, "$PZ2CoopJumpRise": rise, "$PZ2CoopJumpFall": fall, "$PZ2CoopJumpCrouch": crouch}


def fit(dq, dp, src, rig_q, rig_p, names):
    """Applies the source deltas to one body: rotations as they are, hips and feet scaled, legs solved to reach."""
    owner, joints = split_bones(names)
    j0 = rig_p[joints]
    idx = {n: i for i, n in enumerate(NAMES)}
    s0 = src["idle_p"][0].astype(float)

    def leg(p):
        a, b, c = (p[idx[n]] for n in ("l_legUpr", "l_legLwr", "l_foot"))
        return np.linalg.norm(a - b) + np.linalg.norm(b - c)

    k = leg(j0) / leg(s0)
    rot = dq.copy()
    pos = np.empty((len(dq), len(NAMES), 3))
    for g, (parent, _s, _b) in CHAIN.items():
        i = idx[g]
        if parent is None:
            pos[:, i] = j0[i] + dp[:, i] * k
        else:
            pos[:, i] = pos[:, idx[parent]] + qrot(rot[:, idx[parent]], j0[i] - j0[idx[parent]])
    for s in "lr":
        u, l, f, toe = (idx[f"{s}_{b}"] for b in ("legUpr", "legLwr", "foot", "toe"))
        hip, knee = pos[:, u], pos[:, l]
        goal = j0[f] + dp[:, f] * k
        # on tiptoe the ankle is higher: neither heel nor toes go through the ground
        tip = qrot(rot[:, f], np.broadcast_to(j0[toe] - j0[f], goal.shape))[:, 1]
        goal[:, 1] = np.maximum(goal[:, 1], np.maximum(j0[f][1], j0[toe][1] - tip))
        a, b = np.linalg.norm(j0[l] - j0[u]), np.linalg.norm(j0[f] - j0[l])
        axis = goal - hip
        d = np.linalg.norm(axis, axis=-1, keepdims=True)
        axis, reach = axis / d, np.clip(d, abs(a - b) + 1e-3, (a + b) * 0.9995)
        goal = hip + axis * reach
        pole = knee - hip
        pole = pole - axis * (pole * axis).sum(-1, keepdims=True)
        weak = np.linalg.norm(pole, axis=-1, keepdims=True)
        ahead = np.array([0, 0, 1.0]) - axis * axis[:, 2:]
        pole = qnorm(pole + ahead * np.clip(0.05 - weak, 0, 0.05))
        along = (a * a - b * b + reach * reach) / (2 * reach)
        new = hip + axis * along + pole * np.sqrt(np.maximum(a * a - along * along, 0))
        rot[:, u] = qmul(qbetween(knee - hip, new - hip), rot[:, u])
        shin = qrot(rot[:, l], np.broadcast_to(j0[f] - j0[l], new.shape))
        rot[:, l] = qmul(qbetween(shin, goal - new), rot[:, l])
        pos[:, l], pos[:, f] = new, goal
        pos[:, toe] = goal + qrot(rot[:, f], np.broadcast_to(j0[toe] - j0[f], goal.shape))
    q = qnorm(qmul(rot[:, owner], rig_q[None]))
    p = pos[:, owner] + qrot(rot[:, owner], rig_p[None] - j0[owner][None])
    return q, p


def check(clip, q, p, rig_p, names) -> None:
    owner, joints = split_bones(names)
    for g, (parent, _s, _b) in CHAIN.items():
        if parent is None:
            continue
        a, b = joints[NAMES.index(g)], joints[NAMES.index(parent)]
        want = np.linalg.norm(rig_p[a] - rig_p[b])
        off = np.abs(np.linalg.norm(p[:, a] - p[:, b], axis=-1) - want).max()
        assert off < 0.001, f"{clip}: {parent} - {g} changes length by {off * 1000:.1f} mm"
    feet = [joints[NAMES.index(f"{s}_{b}")] for s in "lr" for b in ("foot", "toe")]
    sink = (rig_p[feet, 1] - p[:, feet, 1]).max()
    assert sink < 0.01, f"{clip}: a foot is {sink * 100:.1f} cm under the ground"
    step = 2 * np.degrees(np.arccos(np.clip(np.abs((q[1:] * q[:-1]).sum(-1)), 0, 1)))
    assert step.size == 0 or step.max() < 75, \
        f"{clip}: {names[np.unravel_index(step.argmax(), step.shape)[1]]} turns {step.max():.0f} deg in one frame"


def build_clips() -> dict[str, dict[str, tuple[np.ndarray, np.ndarray]]]:
    src, rigs = dict(np.load(SOURCE)), load_rigs()
    clips = {}
    for g in GROUPS:
        rig_q, rig_p, names = qnorm(rigs[g + "_q"]), rigs[g + "_p"], rigs[g + "_n"]
        clips[g] = {}
        for clip, (dq, dp) in timelines(src).items():
            q, p = fit(dq, dp, src, rig_q, rig_p, names)
            check(g + clip, q, p, rig_p, names)
            clips[g][clip] = (q, p)
        for clip, (_q, p) in clips[g].items():
            gap = np.linalg.norm(p[-1] - p[0], axis=-1).max()
            assert gap < 0.02, f"{g}{clip}: loop does not close: {gap * 100:.1f} cm off"
        hip = split_bones(names)[1][NAMES.index("hips")]
        bend = rig_p[hip, 1] - clips[g]["$PZ2CoopJumpCrouch"][1][0, hip, 1]
        assert 0.10 < bend < 0.35, f"{g}: crouch lowers the hips by {bend:.2f} m"
    return clips


def build(out: Path = OUT) -> Path:
    clips = build_clips()
    out.parent.mkdir(exist_ok=True)
    anim_ovl.write_ovl(out, {f"{g.lower()}.pz2coopjump": [(g + n, q, p) for n, (q, p) in c.items()]
                             for g, c in clips.items()})
    anim_ovl.check_bone_maps(out, len(clips))
    lengths = {n: round((len(q) - 1) / FPS, 2) for n, (q, _p) in clips["TM"].items()}
    print(f"[build_jump_anim] built {out} ({out.stat().st_size} bytes), seconds: {lengths}")
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--import-source", type=Path, metavar="ZIP")
    args = ap.parse_args()
    if args.import_source:
        import_source(args.import_source)
    build()
