#!/usr/bin/env python3
"""Turn an exported ZZZ model's material JSONs + PNGs into ZZZToon VTFs, VMTs and shaders for Garry's Mod.

Based on HJT_Shaders by HJT Studio (modified version). GPL-3.0-or-later.

    python convert.py <model folder> --out <addon folder> --matpath models/me/ellen --guide <gmod_shader_guide folder>

Needs: pip install numpy pillow   (and OpenEXR if your matcaps are .exr)
"""
import argparse
import io
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "shader_src")
BODY = {"NapAvatarStandard", "NapAvatarUI", "NapAvatarNPC", "NapAvatarSimple"}
FACE = {"NapAvatarStandardFace", "NapAvatarUIFace", "NapAvatarSimpleFace", "NapAvatarNPCFace"}

# shader define -> (material property, default), five values each
FLOATS = {
    "ZT_ALBEDO_SMOOTH": ("_AlbedoSmoothness", 0.1), "ZT_TOON_SPEC": ("_ToonSpecular", 0.01),
    "ZT_SPEC_RANGE": ("_SpecularRange", 1.0), "ZT_MODEL_SIZE": ("_ModelSize", 1.0),
    "ZT_HIGHLIGHT_SHAPE": ("_HighlightShape", 0.0), "ZT_SHAPE_SOFT": ("_ShapeSoftness", 0.1),
    "ZT_MATCAP_COLOR_BURST": ("_MatCapColorBurst", 1.0), "ZT_MATCAP_ALPHA_BURST": ("_MatCapAlphaBurst", 1.0),
    "ZT_MATCAP_MODE": ("_MatCapBlendMode", 0.0),
}
COLORS = {
    "ZT_SHALLOW_COLOR": ("_ShallowColor", 0.8), "ZT_SHADOW_COLOR": ("_ShadowColor", 0.6),
    "ZT_SPEC_COLOR": ("_SpecularColor", 1.0), "ZT_EMISSION_COLOR": ("_EmissionColor", 0.0),
    "ZT_RIM_COLOR": ("_RimGlowLightColor", 1.0), "ZT_MATCAP_TINT": ("_MatCapColorTint", 1.0),
    "ZT_OUTLINE_COLOR": ("_OutlineColor", 0.0),
}


# ---------------------------------------------------------------- material JSON

def load_material(path):
    """Returns shader, floats, colors {name: [r,g,b,a]}, textures {slot: name}, keywords. Reads both export layouts."""
    with open(path, encoding="utf-8-sig") as f:
        js = json.load(f)
    if not isinstance(js, dict):
        return None
    if "m_SavedProperties" in js:
        sp = js["m_SavedProperties"]
        colors = {k: [v.get(c, 1.0) for c in "rgba"] for k, v in (sp.get("m_Colors") or {}).items()}
        tex = {k: v["m_Texture"].get("Name", "") for k, v in (sp.get("m_TexEnvs") or {}).items()
               if not v["m_Texture"].get("IsNull")}
        kw = js.get("m_ValidKeywords") or js.get("m_ShaderKeywords") or []
        shader = (js.get("m_Shader") or {}).get("Name", "")
        floats = sp.get("m_Floats") or {}
    elif "shader" in js:
        colors = {k: (list(v) + [1.0] * 4)[:4] for k, v in {**(js.get("vectors") or {}), **(js.get("colors") or {})}.items()}
        tex = {}
        for t in js.get("textures") or []:
            if t.get("slot") and t.get("name") and not t.get("empty", True):
                stem = os.path.splitext((t.get("file") or "").replace("\\", "/").rsplit("/", 1)[-1])[0]
                tex[t["slot"]] = stem or t["name"]
        kw, shader, floats = js.get("keywords") or [], js.get("shader", ""), js.get("floats") or {}
    else:
        return None
    return {"shader": shader.split("/")[-1], "floats": floats, "colors": colors, "tex": tex,
            "keywords": kw.split() if isinstance(kw, str) else list(kw)}


def slot(table, key, i, default):
    """Value for material ID i (0-4): _Key, _Key2 ... _Key5, falling back to _Key."""
    return table.get(key if i == 0 else "%s%d" % (key, i + 1), table.get(key, default))


# ---------------------------------------------------------------- images

def index_images(folders):
    found = {}
    for folder in folders:
        for dp, _, files in os.walk(folder):
            for f in files:
                stem, ext = os.path.splitext(f)
                if ext.lower() in (".png", ".tga", ".exr"):
                    found.setdefault(stem.lower(), os.path.join(dp, f))
    return found


def read_image(path):
    """float32 RGBA, 0-1, as stored (no colour conversion)."""
    if path.lower().endswith(".exr"):
        try:
            import OpenEXR
        except ImportError:
            sys.exit("%s is an EXR: run  pip install OpenEXR" % path)
        ch = OpenEXR.File(path).channels()
        if "RGBA" in ch or "RGB" in ch:
            a = np.asarray((ch.get("RGBA") or ch.get("RGB")).pixels, np.float32)
        else:
            a = np.stack([np.asarray(ch[c].pixels, np.float32) for c in "RGBA" if c in ch], -1)
        if a.shape[2] == 3:
            a = np.concatenate([a, np.ones_like(a[..., :1])], -1)
        return np.clip(a, 0, 1)
    im = Image.open(path)
    if im.mode.startswith("I"):  # 16-bit grey
        g = np.asarray(im, np.float32) / 65535.0
        return np.stack([g, g, g, np.ones_like(g)], -1)
    return np.asarray(im.convert("RGBA"), np.float32) / 255.0


def fit(a, w, h):
    if a.shape[:2] == (h, w):
        return a
    chans = [np.asarray(Image.fromarray(a[..., c]).resize((w, h), Image.BILINEAR)) for c in range(4)]
    return np.stack(chans, -1)


def pot(n, cap):
    p = 1
    while p < n:
        p *= 2
    return min(p, cap)


def dxt5(a):
    f = io.BytesIO()
    Image.fromarray(a).save(f, "DDS", pixel_format="DXT5")
    h, w = a.shape[:2]
    return f.getvalue()[128:][:max(w + 3 >> 2, 1) * max(h + 3 >> 2, 1) * 16]


def half(p, point_red=False):
    ph, pw = p.shape[:2]
    q = p[: ph // 2 * 2 or 1, : pw // 2 * 2 or 1]
    if ph > 1:
        q = (q[0::2] + q[1::2]) * 0.5
    if pw > 1:
        q = (q[:, 0::2] + q[:, 1::2]) * 0.5
    if point_red:
        q = q.copy()
        q[..., 0] = p[:: 2 if ph > 1 else 1, :: 2 if pw > 1 else 1, 0]
    return q


def write_vtf(path, a, clamp=False, mips=True, point_red=False, compress=False):
    """VTF 7.2, BGRA8888 or DXT5. point_red keeps material IDs exact in the mip chain."""
    if a.shape[0] > 4 and (np.ptp(a, axis=(0, 1)) < 1 / 512).all():
        a = a[:4, :4]  # one flat colour
    h, w = a.shape[:2]
    levels = [a]
    while mips and max(levels[-1].shape[:2]) > 1:
        levels.append(half(levels[-1], point_red))
    flags = 0x2000 | (0x0C if clamp else 0) | (0x10 if mips else 0x300)
    head = struct.pack("<4sIIIHHIHH4x3f4xfIBIBBH", b"VTF\0", 7, 2, 80, w, h, flags, 1, 0,
                       0.5, 0.5, 0.5, 1.0, 15 if compress else 12, len(levels), 0xFFFFFFFF, 0, 0, 1)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(head.ljust(80, b"\0"))
        for m in reversed(levels):
            m = (np.clip(m, 0, 1) * 255 + 0.5).astype(np.uint8)
            f.write(dxt5(m) if compress else m[..., [2, 1, 0, 3]].tobytes())


# ---------------------------------------------------------------- one material

def port_materials(args, names):
    """Pairs a finished port's materials with the game's: {port name: (game name, no cull, cut-out)}."""
    fixed = dict(reversed(x.lower().split("=", 1)) for x in args.name)
    out = {}
    for f in sorted(os.listdir(args.port)):
        port, ext = os.path.splitext(f.lower())
        if ext != ".vmt":
            continue
        game = fixed.get(port) or max((n for n in names if port.startswith(n)), key=len, default=None)
        if game not in names:
            print("! %s: no game material found, it keeps its own look (pair it with --name GAME=%s)" % (port, port))
            continue
        with open(os.path.join(args.port, f), errors="replace") as h:
            text = h.read()
        on = [bool(re.search(r'^\s*"?\$%s"?\s+"?1' % k, text, re.I | re.M)) for k in ("nocull", "alphatest")]
        out[port] = (game, *on)
    return out


def light_loose_parts(light, smd):
    """Eyes, brows and mouth share the face texture in many ports, but the lightmap only covers the skin: they get one
    shade all over, which darkens softly as the light moves behind the face."""
    from convert_port import read_smd, uv_shells
    size = 1024
    uv = read_smd(smd)[..., 6:8]
    e1, e2 = uv[:, 1] - uv[:, 0], uv[:, 2] - uv[:, 0]
    area = np.abs(e1[:, 0] * e2[:, 1] - e1[:, 1] * e2[:, 0])
    shells = uv_shells(uv)
    skin = Image.new("L", (size, size))
    draw = ImageDraw.Draw(skin)
    for t in uv[shells == max(set(shells), key=lambda s: area[shells == s].sum())]:
        draw.polygon([(u * size, (1 - v) * size) for u, v in t], fill=255)
    on = np.asarray(skin.filter(ImageFilter.MaxFilter(5))) > 0
    light = fit(light, size, size).copy()
    light[~(on | on[:, ::-1])] = (0.5, 0.5, 0, 1)  # the lightmap is read mirrored too
    light[..., 2] = on  # unused by the shading, so it switches the outline
    return light


def convert(name, mat, images, args, warn, cull=True, cutout=False):
    face = mat["shader"] in FACE
    fl, co, tx = mat["floats"], mat["colors"], mat["tex"]

    def image(key):
        n = tx.get(key)
        if not n:
            return None
        p = images.get(n.lower())
        if not p:
            warn("%s: texture %s (%s) not found, using a neutral value" % (name, n, key))
            return None
        return read_image(p)

    main, light, od, od2 = (image(k) for k in ("_MainTex", "_LightTex", "_OtherDataTex", "_OtherDataTex2"))
    if main is None:
        warn("%s: skipped, it has no albedo texture" % name)
        return None
    w = pot(max(x.shape[1] for x in (main, od, od2) if x is not None), args.max_size)
    h = pot(max(x.shape[0] for x in (main, od, od2) if x is not None), args.max_size)

    def flat(*v):
        return np.broadcast_to(np.array(v, np.float32), (h, w, 4)).copy()

    main = fit(main, w, h)
    if od is not None and od.shape[:2] != (h, w):  # IDs must not be blended
        ids = np.asarray(Image.fromarray(od[..., 0]).resize((w, h), Image.NEAREST))
        od = fit(od, w, h).copy()
        od[..., 0] = ids
    od = flat(1, 0, 0, 0) if od is None else od
    od2 = flat(1, 0.5, 0, 0) if od2 is None else fit(od2, w, h)

    albedo = np.concatenate([main[..., :3], od2[..., 2:3]], -1)
    data = np.concatenate([od[..., :3], od2[..., 1:2]], -1)
    if light is None:
        light = np.full((4, 4, 4), 0.5, np.float32)
        if face:
            warn("%s: no face lightmap, so it gets plain body shading" % name)
            light[...] = 0
    else:
        light = fit(light, pot(light.shape[1], args.max_size), pot(light.shape[0], args.max_size)).copy()
    extra = []
    if face and args.face_smd:
        light = light_loose_parts(light, args.face_smd)
        extra.append("ZT_OUTLINE_MASK 1")
    if cutout and main[..., 3].min() < 0.5:
        if fl.get("_Emission", 0) > 0.5 and od2[..., 2].max() > 0.02:
            warn("%s: cut-out and glow can't be combined, so the glow is off" % name)
        albedo[..., 3] = main[..., 3]
        extra.append("ZT_ALPHACLIP 1")
    if not face:
        light[..., 3] = 0  # height blend: vertex colour alpha, which Source models can't carry

    # Matcaps, by material ID
    on, strip = [0.0] * 5, None
    if fl.get("_MatCap", 0) > 0.5 and not face:
        for i in range(5):
            n = tx.get("_MatCapTex" if i == 0 else "_MatCapTex%d" % (i + 1), "")
            if not n:
                continue
            p = images.get(n.lower())
            if not p:
                warn("%s: matcap %s not found (add its folder with --textures)" % (name, n))
                continue
            if strip is None:
                strip = np.zeros((256, 2048, 4), np.float32)
            strip[:, i * 256:(i + 1) * 256] = fit(read_image(p), 256, 256)
            on[i] = 1.0
            if slot(fl, "_MatCapRefract", i, 0) > 0.5:
                warn("%s: matcap %d uses refraction, which is drawn as a normal matcap" % (name, i + 1))

    base = "materials/" + args.matpath + "/" + name
    out = os.path.join(args.out, base)
    write_vtf(out + "_zt_a.vtf", albedo, compress=True)
    write_vtf(out + "_zt_l.vtf", light)
    while max(data.shape[:2]) > args.data_size:
        data = half(data, True)
    write_vtf(out + "_zt_d.vtf", data, point_red=True)
    if strip is not None:
        write_vtf(out + "_zt_m.vtf", strip, clamp=True, mips=False)

    t = args.matpath + "/" + name
    return emit(name, args, fl, co, face, [t + "_zt_a", t + "_zt_l", t + "_zt_d", t + "_zt_m" if strip is not None else None], on, extra, cull)


def emit(name, args, fl, co, face, textures, matcaps_on=(0,) * 5, extra=(), cull=True, flex=False):
    """Writes the HLSL for one material into the work folder and its two VMTs into the addon."""
    out = os.path.join(args.out, "materials/" + args.matpath + "/" + name)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    on = matcaps_on

    # Compiled-in values: the engine only leaves 16 free constants, and those carry the lighting
    def num(v):
        return "%.6f" % float(v)

    def rgb(v):
        return "float3(%s)" % ", ".join(num(x) for x in v[:3])

    d = ["#define ZT_FACE %d" % face, "#define ZT_MATCAP %d" % bool(textures[3]),
         "#define ZT_EMISSION %d" % (fl.get("_Emission", 0) > 0.5),
         "#define ZT_MATCAP_USE_MASK %d" % (fl.get("_UseMatCapMask", 0) > 0.5),
         "#define ZT_COLOR " + rgb(co.get("_Color", [1, 1, 1])),
         "#define ZT_SKIN_ID " + num(fl.get("_SkinMatId", 0)),
         "#define ZT_BUMP_SCALE " + num(fl.get("_BumpScale", 1)),
         "#define ZT_METALLIC " + num(fl.get("_Metallic", 1)),
         "#define ZT_GLOSSINESS " + num(fl.get("_Glossiness", 0.5)),
         "#define ZT_SPEC_INTENSITY " + num(fl.get("_SpecIntensity", 0.1))]
    d += ["#define " + x for x in extra]
    for k, (prop, dv) in FLOATS.items():
        d += ["#define %s(i) %s_##i" % (k, k)] + ["#define %s_%d %s" % (k, i, num(slot(fl, prop, i, dv))) for i in range(5)]
    d += ["#define ZT_MATCAP_ON(i) ZT_MATCAP_ON_##i"] + ["#define ZT_MATCAP_ON_%d %s" % (i, num(on[i])) for i in range(5)]
    for k, (prop, dv) in COLORS.items():
        d.append("#define %s %s" % (k, ", ".join(rgb(slot(co, prop, i, [dv] * 3)) for i in range(5))))
    oa = [slot(co, "_OutlineColor", i, [0, 0, 0, 1])[3] for i in range(5)]
    d += ["#define ZT_OUTLINE_ALBEDO(i) ZT_OUTLINE_ALBEDO_##i"] + ["#define ZT_OUTLINE_ALBEDO_%d %s" % (i, num(v)) for i, v in enumerate(oa)]

    # Shader names are global in the game, so tie them to the material path and not just its name
    tag = "zzzt_" + re.sub(r"[^a-z0-9]+", "", (args.matpath.split("/")[-1] + name).lower())
    for suffix, outline in (("", 0), ("ol", 1)):
        with open(os.path.join(args.work, tag + suffix + "_ps3x.hlsl"), "w", newline="\n") as f:
            f.write("// Generated by ZZZToon from %s. GPL-3.0-or-later.\n#define ZT_OUTLINE %d\n%s\n#include \"zzztoon_ps.h\"\n"
                    % (name, outline, "\n".join(d)))

    def vmt(suffix, ps, vs, flex=False):
        lines = ["screenspace_general", "{", '\t$pixshader "%s_ps30"' % ps, '\t$vertexshader "%s_vs30"' % vs,
                 '\t$basetexture "%s"' % textures[0], '\t$texture1 "%s"' % textures[1], '\t$texture2 "%s"' % textures[2]]
        if textures[3]:
            lines.append('\t$texture3 "%s"' % textures[3])
        lines += ["\t$linearread_texture1 1", "\t$linearread_texture2 1", "", "\t$model 1", "" if flex else "\t$softwareskin 1",
                  "\t$vertexnormal 1", "\t$cull %d" % (cull or suffix.endswith("_ol")), "\t$depthtest 1", ""]
        # Sensible light for the first frame, before Lua sets the real one
        for k, v in (("c0_x", 0.4), ("c0_y", 0.4), ("c0_z", 0.82), ("c0_w", 0), ("c1_x", 1), ("c1_y", 1), ("c1_z", 1), ("c1_w", 0.3),
                     ("c2_x", 0.18), ("c2_y", 0.19), ("c2_z", 0.2), ("c2_w", 0.9), ("c3_x", 1)):
            lines.append("\t$%s %s" % (k, v))
        lines += ["", "\tProxies", "\t{", "\t\tZZZToon", "\t\t{", "\t\t}", "\t}", "}", ""]
        with open(out + suffix + ".vmt", "w", newline="\n") as f:
            f.write("\n".join(lines))

    vmt("", tag, "zzztoon")
    vmt("_zt_ol", tag + "ol", "zzztoon_outline")
    if face or flex:  # $softwareskin turns face flexes off. Lua uses this pair instead unless zzztoon_flex is 0
        vmt("_zt_f", tag, "zzztoon_flex", True)
        vmt("_zt_f_ol", tag + "ol", "zzztoon_flex_outline", True)
    return tag


# ---------------------------------------------------------------- compile

def compile_all(args):
    """Runs ShaderCompile.exe from the gmod_shader_guide folder on everything in the work folder."""
    exe = os.path.join(args.guide, "shaders", "ShaderCompile.exe")
    if not os.path.exists(exe):
        sys.exit("No shaders/ShaderCompile.exe in %s" % args.guide)
    for f in os.listdir(os.path.dirname(exe)):
        if f.endswith(".h") or f == "ShaderCompile.exe":
            shutil.copy(os.path.join(os.path.dirname(exe), f), args.work)
    for f in os.listdir(SRC):
        shutil.copy(os.path.join(SRC, f), args.work)
    cwd = args.work if os.name == "nt" else "Z:" + args.work.replace("/", "\\")
    runner = [] if os.name == "nt" else args.wine.split()
    failed = 0
    fxc = os.path.join(args.out, "shaders", "fxc")
    os.makedirs(fxc, exist_ok=True)
    if args.keep_hlsl:
        shutil.copytree(args.work, args.keep_hlsl, dirs_exist_ok=True)
    os.makedirs(os.path.join(args.work, "shaders", "fxc"), exist_ok=True)

    def compile_one(f):
        return f, subprocess.run(runner + [os.path.join(args.work, "ShaderCompile.exe"), "/O", "3", "-ver", "30", "-shaderpath", cwd, "./" + f],
                           cwd=args.work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)

    jobs = sorted(f for f in os.listdir(args.work) if f.endswith("3x.hlsl"))
    with ThreadPoolExecutor(min(os.cpu_count() or 2, 8)) as pool:
        results = list(pool.map(compile_one, jobs))
    for f, r in results:
        vcs = f.replace("3x.hlsl", "30.vcs")
        built = os.path.join(args.work, "shaders", "fxc", vcs)
        if os.path.exists(built):
            shutil.copy(built, fxc)
            print("  compiled", vcs)
        else:
            failed += 1
            print("  FAILED", f, "\n", r.stdout.decode(errors="replace"))
    return failed


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("model", help="exported model folder (material .json files and textures, any sub folders)")
    p.add_argument("--out", required=True, help="addon folder to write into")
    p.add_argument("--matpath", required=True, help="material path under materials/, the same as $cdmaterials in your QC")
    p.add_argument("--guide", required=True, help="folder of github.com/meetric1/gmod_shader_guide, for the compiler and Valve headers")
    p.add_argument("--textures", action="append", default=[], help="extra texture folder, e.g. HJT_Shaders data/zzz/shared for matcaps")
    p.add_argument("--max-size", type=int, default=2048, help="largest texture side (default 2048)")
    p.add_argument("--data-size", type=int, default=1024, help="largest side of the mask textures, which can't be compressed (default 1024)")
    p.add_argument("--only", default="", help="only materials whose name matches this regular expression")
    p.add_argument("--wine", default="wine", help="wine command, when not on Windows")
    p.add_argument("--keep-hlsl", default="", help="also save the generated HLSL in this folder")
    p.add_argument("--port", default="", help="a finished port's .vmt folder: writes replacements for it under materials/zzztoon/ and leaves it untouched")
    p.add_argument("--name", action="append", default=[], metavar="GAME=PORT", help="pair a game material with a port's material when the names differ")
    p.add_argument("--face-smd", default="", help="decompiled face mesh, when eyes and brows share the face material")
    args = p.parse_args()
    args.out, args.guide = os.path.abspath(args.out), os.path.abspath(args.guide)
    args.matpath = args.matpath.replace("\\", "/").strip("/").lower()
    args.matpath = re.sub(r"^materials/", "", args.matpath)

    if args.port:
        args.matpath = "zzztoon/" + args.matpath

    warnings = []
    images = index_images([args.model] + args.textures)
    with tempfile.TemporaryDirectory() as args.work:
        done, mats = {}, {}
        for dp, _, files in os.walk(args.model):
            for f in sorted(files):
                name = os.path.splitext(f)[0].lower()
                if not f.lower().endswith(".json") or not re.search(args.only, name, re.I):
                    continue
                try:
                    mat = load_material(os.path.join(dp, f))
                except (ValueError, KeyError, TypeError, AttributeError) as e:
                    warnings.append("%s: not a readable material (%s)" % (f, e))
                    continue
                if not mat:
                    continue
                if args.port:
                    if mat["shader"] in BODY | FACE:
                        mats[name] = mat
                    continue
                if mat["shader"] not in BODY | FACE:
                    warnings.append("%s: %s is not supported, so keep your usual VMT for it" % (name, mat["shader"] or "unknown shader"))
                    continue
                tag = convert(name, mat, images, args, warnings.append)
                if tag in done:
                    sys.exit("%s and %s would share the shader name %s: rename one" % (name, done[tag], tag))
                if tag:
                    done[tag] = name
                    print("converted", name)
        if args.port:
            for port, (game, nocull, cutout) in port_materials(args, mats).items():
                tag = convert(port, mats[game], images, args, warnings.append, not nocull, cutout)
                if tag:
                    done[tag] = port
                    print("converted %s -> %s" % (game, port))
        if not done:
            print("\n".join("! " + w for w in warnings))
            sys.exit("No supported materials found.")
        failed = compile_all(args)
    print("\n".join("! " + w for w in warnings))
    print("%d material(s) converted, %d shader(s) failed" % (len(done), failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
