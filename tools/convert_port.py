#!/usr/bin/env python3
"""Make ZZZToon materials for a finished Garry's Mod port that only has colour and normal maps.

Based on HJT_Shaders by HJT Studio (modified version). GPL-3.0-or-later.

This is an APPROXIMATION. The game's material IDs, metal/specular masks, shadow bias, matcaps and colours are not in a
port, so skin is found by its colour and the shadow colours are picked by hand. Use convert.py when you have the game export.

    python convert_port.py <folder with the port's .vmt/.vtf> --port-path models/author/character \\
        --face-smd <decompiled Face.smd> --out <addon folder> --guide <gmod_shader_guide folder>

It works for characters from any game. Leave --face-smd out if there is no separate face mesh: the face is then shaded
like the body's skin.

The port's own textures are used in place, so its addon must stay installed. Nothing in it is changed.
"""
import argparse
import math
import os
import re
import struct
import sys
import tempfile

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from convert import compile_all, emit, write_vtf  # noqa: E402

# (shallow, shadow, outline) colours, linear. Skin uses the game's own values.
SKIN = ([0.92, 0.89, 0.89], [0.88, 0.80, 0.80], [1.00, 0.50, 0.50])
CLOTH = ([0.80, 0.78, 0.88], [0.58, 0.54, 0.70], [0.30, 0.26, 0.34])
HAIR = ([0.92, 0.78, 0.86], [0.78, 0.58, 0.70], [0.45, 0.28, 0.36])


def read_vtf(path):
    with open(path, "rb") as f:
        b = f.read()
    w, h = struct.unpack("<HH", b[16:20])
    fmt = struct.unpack("<I", b[52:56])[0]
    if fmt in (13, 14, 15):  # DXT1/3/5
        size = w * h // (2 if fmt == 13 else 1)
        return np.asarray(Image.frombytes("RGBA", (w, h), b[-size:], "bcn", fmt - 12))
    if fmt in (0, 12):  # RGBA8888, BGRA8888
        a = np.frombuffer(b[-w * h * 4:], np.uint8).reshape(h, w, 4)
        return a if fmt == 0 else a[..., [2, 1, 0, 3]]
    sys.exit("%s: VTF format %d is not supported" % (path, fmt))


def vmt_value(text, key):
    m = re.search(r'^\s*"?\$%s"?\s+"?([^"\r\n]+?)"?\s*$' % key, text, re.I | re.M)
    return re.sub(r"[\\/]+", "/", m.group(1)).lower() if m else None


def skin_mask(a):
    c = a[..., :3].astype(np.float32) / 255
    r, g, b = c[..., 0], c[..., 1], c[..., 2]
    return (r > 0.78) & (g > 0.6) & (r - b > 0.05) & (r - b < 0.36) & (r >= g) & (g >= b - 0.03)


def read_smd(path):
    """Triangle corners as (n, 3, 8): position, normal, uv."""
    with open(path, errors="replace") as f:
        lines = f.read().split("\n")
    i = [x.strip() for x in lines].index("triangles") + 1
    out = []
    while lines[i].strip() != "end":
        out.append([[float(x) for x in lines[i + k].split()[1:9]] for k in (1, 2, 3)])
        i += 4
    return np.array(out)


def uv_shells(uv):
    """Shell number of each triangle, joining the ones that share a UV corner."""
    _, ids = np.unique(np.round(uv.reshape(-1, 2), 5), axis=0, return_inverse=True)
    ids = ids.reshape(-1, 3)
    parent = list(range(ids.max() + 1))

    def root(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x
    for a, b, c in ids:
        parent[root(b)] = root(a)
        parent[root(c)] = root(a)
    return np.array([root(a) for a in ids[:, 0]])


def bake_face(path, size=512):
    """Face shadow lightmap from the head shape. r: how far round the light can go before a point turns dark."""
    tri = read_smd(path)
    uv = tri[..., 6:8] * [size, -size] + [0, size]
    e1, e2 = uv[:, 1] - uv[:, 0], uv[:, 2] - uv[:, 0]
    area = np.abs(e1[:, 0] * e2[:, 1] - e1[:, 1] * e2[:, 0])
    shells = uv_shells(tri[..., 6:8])
    skin = shells == max(set(shells), key=lambda s: area[shells == s].sum())

    # Angle around the head's own axis, so the nose and lips don't break up the shadow. SMDs face -Y, left is +X.
    pts = tri[skin][..., :3]
    axis_y = pts[..., 1].max()
    phi = np.arctan2(tri[..., 0], np.maximum(axis_y - tri[..., 1], 0.001))
    turn = np.clip(phi + math.pi / 2, 0, math.pi)
    th = np.arctan2(np.sin(turn), np.cos(turn) + 0.5 * np.abs(np.sin(turn))) / math.pi
    w = 0.025  # band width the shader uses where g is 0.9
    val = ((th + w - 0.6) * (4 * w + 1) + 0.6) / 1.2

    img = np.full((size, size), np.nan)
    for t, v in zip(uv[skin], val[skin]):
        lo = np.maximum(np.floor(t.min(0)).astype(int), 0)
        hi = np.minimum(np.ceil(t.max(0)).astype(int) + 1, size)
        x, y = np.meshgrid(np.arange(lo[0], hi[0]) + 0.5, np.arange(lo[1], hi[1]) + 0.5)
        d = (t[1, 1] - t[2, 1]) * (t[0, 0] - t[2, 0]) + (t[2, 0] - t[1, 0]) * (t[0, 1] - t[2, 1])
        if abs(d) < 1e-9 or not x.size:
            continue
        a = ((t[1, 1] - t[2, 1]) * (x - t[2, 0]) + (t[2, 0] - t[1, 0]) * (y - t[2, 1])) / d
        b = ((t[2, 1] - t[0, 1]) * (x - t[2, 0]) + (t[0, 0] - t[2, 0]) * (y - t[2, 1])) / d
        c = 1 - a - b
        inside = (a >= -0.01) & (b >= -0.01) & (c >= -0.01)
        img[lo[1]:hi[1], lo[0]:hi[0]][inside] = (a * v[0] + b * v[1] + c * v[2])[inside]
    for _ in range(6):  # bleed past the shell edge
        for ax, step in ((0, 1), (0, -1), (1, 1), (1, -1)):
            n = np.roll(img, step, ax)
            img = np.where(np.isnan(img), n, img)
    out = np.ones((size, size, 4), np.float32)
    on = ~np.isnan(img)
    out[..., 0] = np.where(on, img, 1)  # eyes, brows and mouth are other shells and stay lit
    out[..., 1] = 0.9
    out[..., 2] = on
    return out


def port_values(other):
    """Shader floats and colours: ID 1 is skin, the rest use the given (shallow, shadow, outline) colours."""
    co = {}
    for key, i in (("_ShallowColor", 0), ("_ShadowColor", 1), ("_OutlineColor", 2)):
        co[key] = SKIN[i] + [1]
        for n in "2345":
            co[key + n] = other[i] + [1]
    return {"_AlbedoSmoothness": 0.08, "_SkinMatId": 0, "_SpecIntensity": 0, "_Glossiness": 0}, co


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("materials", help="folder with the port's .vmt and .vtf files")
    p.add_argument("--port-path", required=True, help="that folder's path in the game, under materials/")
    p.add_argument("--face", default="face", help="name of the face material")
    p.add_argument("--face-smd", default="", help="decompiled face mesh, facing -Y, for a smooth face shadow")
    p.add_argument("--skin", action="append", default=[], help="another material that is all skin, such as a separate face or arms")
    p.add_argument("--flex", action="append", default=[], help="another material that moves with face expressions, such as eyes, brows or mouth")
    p.add_argument("--skip", action="append", default=[], help="material to leave out")
    p.add_argument("--out", required=True)
    p.add_argument("--guide", required=True)
    p.add_argument("--wine", default="wine")
    p.add_argument("--keep-hlsl", default="")
    args = p.parse_args()
    args.out, args.guide = os.path.abspath(args.out), os.path.abspath(args.guide)
    port = args.port_path.replace("\\", "/").strip("/").lower()
    args.matpath = "zzztoon/" + port

    vmts = {os.path.splitext(f)[0].lower(): os.path.join(args.materials, f) for f in os.listdir(args.materials) if f.lower().endswith(".vmt")}
    vtfs = {os.path.splitext(f)[0].lower(): os.path.join(args.materials, f) for f in os.listdir(args.materials) if f.lower().endswith(".vtf")}
    with tempfile.TemporaryDirectory() as args.work:
        for name, path in sorted(vmts.items()):
            if name.endswith("_n") or name in [x.lower() for x in args.skip]:
                continue
            with open(path, errors="replace") as f:
                text = f.read()
            base, bump = vmt_value(text, "basetexture"), vmt_value(text, "bumpmap")
            tex = vtfs.get((base or "").rsplit("/", 1)[-1])
            if not tex or vmt_value(text, "translucent") == "1" or vmt_value(text, "additive") == "1":
                print("skipped   %-14s %s, it keeps its own look" % (name, "see-through" if tex else "no texture in this folder"))
                continue
            face = name == args.face.lower() and bool(args.face_smd)
            all_skin = name in [args.face.lower()] + [x.lower() for x in args.skin]
            a = read_vtf(tex)
            clip = vmt_value(text, "alphatest") == "1" and a[..., 3].min() < 128
            here = os.path.join(args.out, "materials", args.matpath, name)

            small = np.asarray(Image.fromarray(a).resize((512, 512), Image.BOX))
            skin = np.ones((512, 512), bool) if all_skin else np.zeros((512, 512), bool) if "hair" in name else skin_mask(small)
            data = np.zeros((512, 512, 4), np.float32)
            data[..., 0] = np.where(skin, 0.9, 0.7)  # ID 1 skin, ID 2 the rest
            write_vtf(here + "_zt_d.vtf", data, point_red=True)
            light = bump
            if face:
                write_vtf(here + "_zt_l.vtf", bake_face(args.face_smd))
                light = args.matpath + "/" + name + "_zt_l"

            elif not bump:
                write_vtf(here + "_zt_l.vtf", np.broadcast_to(np.float32([0.5, 0.5, 1, 1]), (4, 4, 4)))
                light = args.matpath + "/" + name + "_zt_l"

            fl, co = port_values(HAIR if "hair" in name else CLOTH)
            emit(name, args, fl, co, face, [base, light, args.matpath + "/" + name + "_zt_d", None], cull=False,
                 flex=name in [args.face.lower()] + [x.lower() for x in args.flex],
                 extra=["ZT_ALPHACLIP %d" % clip, "ZT_PLAIN_NORMAL 1", "ZT_OUTLINE_MASK %d" % face])
            print("converted %-14s cut-out: %-5s skin: %d%%" % (name, bool(clip), skin.mean() * 100))
        failed = compile_all(args)
    print("%d shader(s) failed" % failed)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
