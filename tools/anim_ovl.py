#!/usr/bin/env python3
"""Writes our own baked animation clips (.banis / .bani, format version 8) into a Cobra archive.

cobra-tools reads and writes version 7 only; Planet Zoo 2 keeps everything in one data buffer:
  [16 B clip header: scale, bias, bone map offset | bones << 24, key offset] * clips
  [bone map: (bone index, 255) per bone, padded to 32 B] * clips
  [12 B per bone per frame: rotation (smallest three, 3 * u16), position (3 * u16)] * clips
The .banis root starts with a pointer to a second, CPU-side bone map (256 B per clip, see cpu_bone_map). The game reads
it whenever it needs one bone of a playing clip (head, hands, neck): without it the game crashes.
Positions and rotations are in model space (metres, quaternion x y z w), 30 frames per second.
Self-check: python tools/anim_ovl.py
"""

from __future__ import annotations

import math
import struct
import sys
import tempfile
from pathlib import Path

import numpy as np

REPO = Path(__file__).resolve().parents[1]
COBRA = REPO / "tools" / "cobra-tools"
VERSION = 8
FPS = 30.0
SQ2 = math.sqrt(0.5)


def encode_keys(quats: np.ndarray, locs: np.ndarray) -> tuple[bytes, float, float]:
    """quats [frames, bones, 4] (x y z w), locs [frames, bones, 3] -> packed keys, scale, bias."""
    q = np.asarray(quats, dtype=np.float64)
    q = q / np.linalg.norm(q, axis=-1, keepdims=True)
    drop = np.abs(q).argmax(-1)
    q = q * np.where(np.take_along_axis(q, drop[..., None], -1) < 0, -1.0, 1.0)
    rest = np.array([[1, 2, 3], [0, 2, 3], [0, 1, 3], [0, 1, 2]])[drop]
    small = np.take_along_axis(q, rest, -1)
    out = np.empty(q.shape[:2] + (6,), dtype="<u2")
    out[..., :3] = np.clip(np.round((small + SQ2) / (2 * SQ2) * 32767), 0, 32767)
    out[..., 0] |= ((drop >> 1) << 15).astype(np.uint16)
    out[..., 1] |= ((drop & 1) << 15).astype(np.uint16)
    bias = float(locs.min())
    scale = max(float(locs.max()) - bias, 1e-6) / 65535.0
    out[..., 3:] = np.clip(np.round((locs - bias) / scale), 0, 65535)
    return out.tobytes(), scale, bias


def decode_keys(raw: bytes, frames: int, bones: int, scale: float, bias: float) -> tuple[np.ndarray, np.ndarray]:
    k = np.frombuffer(raw, "<u2", frames * bones * 6).reshape(frames, bones, 6)
    small = (k[..., :3] & 0x7FFF) / 32767 * 2 * SQ2 - SQ2
    drop = ((k[..., 0] >> 14) & 2) | (k[..., 1] >> 15)
    q = np.empty((frames, bones, 4))
    big = np.sqrt(np.clip(1 - (small**2).sum(-1), 0, 1))
    for d in range(4):
        m = drop == d
        q[m, d] = big[m]
        for i, axis in enumerate(a for a in range(4) if a != d):
            q[m, axis] = small[m, i]
    return q, k[..., 3:] * scale + bias


def pack_buffer(clips: list[tuple[bytes, float, float, int, int]]) -> tuple[bytes, list[int], int]:
    """clips: (keys, scale, bias, frames, bones) -> buffer, keys_start per clip, offset of the keys."""
    count = len(clips)
    maps, starts, at, start = [], [], count, 0
    map_at = []
    for keys, _s, _b, frames, bones in clips:
        m = bytes(x for i in range(bones) for x in (i, 255))
        m += b"\0" * (-len(m) % 32)
        map_at.append(at)
        maps.append(m)
        at += len(m) // 16
        starts.append(start)
        start += frames * bones
        assert len(keys) == frames * bones * 12
    heads = b"".join(struct.pack("<ffII", s, b, (map_at[i] - i) | (bones << 24), at - i)
                     for i, (_k, s, b, _f, bones) in enumerate(clips))
    buf = heads + b"".join(maps) + b"".join(c[0] for c in clips)
    return buf + b"\0" * (-len(buf) % 16), starts, at * 16


def cpu_bone_map(clips: int, bones: int) -> bytes:
    """128 slots of (bone index, 255) per clip; (255, 255) = the clip does not move that bone."""
    assert bones <= 128
    return (bytes(x for i in range(bones) for x in (i, 255)) + b"\xff" * (256 - 2 * bones)) * clips


def write_ovl(path: Path, sets: dict[str, list[tuple[str, np.ndarray, np.ndarray]]],
              packages: dict[str, str] | None = None) -> None:
    """sets: {set name: [(clip name, quats, locs)]} (one bone count per set); packages: {name: archive path}."""
    sys.path.insert(0, str(COBRA))
    import logging

    if not hasattr(logging, "success"):
        logging.success = logging.info
    previous = logging.root.manager.disable
    logging.disable(logging.WARNING)
    from generated.formats.ovl import OvlFile
    from modules.formats.BANI import BaniLoader, BanisLoader

    ovl = OvlFile()
    ovl.game = "Planet Coaster 2"
    ovl.load_hash_table()
    ovl.clear()
    ovl.commands = {}
    ovl.store_filepath(str(path))
    ovl.create_archive(name="STATIC")
    ovl.loaders = {}
    vanilla_mime = ovl.get_mime
    ovl.get_mime = lambda ext, key: VERSION if key == "version" and ext in (".bani", ".banis") else vanilla_mime(ext, key)

    def add(file_path: str, name: str):
        loader = ovl.create_file(file_path, name)
        ovl.register_loader(loader)
        return loader

    create = BaniLoader.create, BanisLoader.create
    BaniLoader.create = BanisLoader.create = lambda self, file_path: None
    try:
        for set_name, clips in sets.items():
            clips = sorted(clips, key=lambda c: c[0].lower())
            packed = []
            for _n, q, p in clips:
                keys, scale, bias = encode_keys(q, p)
                packed.append((keys, scale, bias, len(q), q.shape[1]))
            bones = {c[4] for c in packed}
            assert len(bones) == 1, f"{set_name}: mixed bone counts {bones}"
            buf, starts, keys_at = pack_buffer(packed)
            root = add("x", f"{set_name}.banis")
            root.write_root_bytes(struct.pack("<12I", 0, 0, 256 * len(packed), len(buf), 0, 0, 0, 0, 0, keys_at,
                                              sum(c[3] for c in packed), max(bones)))
            pool = root.get_pool(4)
            stream, at = pool.align_write(b"")
            table = cpu_bone_map(len(packed), max(bones))
            stream.write(table)
            pool.offsets.add(at)
            pool.size_map[at] = len(table)
            root.attach_frag_to_ptr(*root.root_ptr, pool, at)
            root.create_data_entry((None, buf))
            for i, ((name, *_), c) in enumerate(zip(clips, packed)):
                clip = add("x", f"{name}.bani")
                clip.write_root_bytes(struct.pack("<QIIIIfHH", 0, i, i * 128, starts[i], c[3], (c[3] - 1) / FPS, c[4], 1))
                clip.attach_frag_to_ptr(*clip.root_ptr, *root.root_ptr)
        with tempfile.TemporaryDirectory() as tmp:
            for name, target in (packages or {}).items():
                f = Path(tmp) / f"{name}.assetpkg"
                f.write_text(f'<AssetpkgRoot shared="0" game="Planet Coaster 2"><asset_path>{target}</asset_path></AssetpkgRoot>')
                add(str(f), f.name)
            ovl.save(str(path), commands={"update_aux": False})
    finally:
        BaniLoader.create, BanisLoader.create = create
        logging.disable(previous)


def check_bone_maps(path: Path, sets: int) -> None:
    """Reads a written archive back: every clip must find its bones through the .banis pointer, as the game does."""
    import logging

    from generated.formats.ovl import OvlFile

    # cobra-tools cannot parse our BaniGpuAnimHeader array and logs a traceback per clip set at ERROR; the asserts
    # below are the real check, so its log is silenced for the read only.
    previous = logging.root.manager.disable
    logging.disable(logging.ERROR)
    try:
        ovl = OvlFile()
        ovl.load(str(path), {})
    finally:
        logging.disable(previous)
    found = 0
    for x in ovl.loaders.values():
        if x.ext != ".banis":
            continue
        pool, at = x.root_ptr
        size, bones = struct.unpack_from("<I32xI", pool.data.getvalue(), at + 8)
        assert at in pool.offset_2_link, f"{x.name}: no pointer to the bone map"
        target, offset = pool.offset_2_link[at]
        assert target.data.getvalue()[offset:offset + size] == cpu_bone_map(size // 256, bones), f"{x.name}: bone map"
        found += 1
    assert found == sets, f"{found} clip sets, want {sets}"


def selfcheck() -> None:
    rng = np.random.default_rng(1)
    q = rng.normal(size=(7, 114, 4))
    q /= np.linalg.norm(q, axis=-1, keepdims=True)
    p = rng.uniform(-1, 2, size=(7, 114, 3))
    raw, scale, bias = encode_keys(q, p)
    q2, p2 = decode_keys(raw, 7, 114, scale, bias)
    assert np.abs((q * q2).sum(-1)).min() > 1 - 1e-7, "rotation codec"
    assert np.abs(p - p2).max() < 1e-4, "position codec"
    buf, starts, keys_at = pack_buffer([(raw, scale, bias, 7, 114)] * 3)
    assert starts == [0, 798, 1596] and keys_at == 16 * (3 + 3 * 16) and buf[keys_at:keys_at + len(raw)] == raw
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "Test.ovl"
        write_ovl(path, {"aa.test": [("AA$One", q, p), ("AA$Two", q, p)],
                         "bb.test": [("BB$One", q[:, :100], p[:, :100])]})
        check_bone_maps(path, 2)
    print("ok: anim ovl codec, layout and bone maps")


if __name__ == "__main__":
    selfcheck()
