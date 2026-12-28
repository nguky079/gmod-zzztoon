#!/usr/bin/env python3
"""Builds the shaders ZZZToon uses in the game for models that have nothing prepared. Only needed after changing shader_src.

Based on HJT_Shaders by HJT Studio (modified version). GPL-3.0-or-later.

    python build_generic.py --out <addon folder> --guide <gmod_shader_guide folder>
"""
import argparse
import os
import shutil
import sys
import tempfile

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from convert import compile_all, emit, write_vtf  # noqa: E402
from convert_port import CLOTH, HAIR, SKIN, port_values  # noqa: E402

KINDS = ("body", "skin", "hair", "face", "metal")  # the order of ZT_GENERIC, and the names used by the Lua

p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument("--out", required=True)
p.add_argument("--guide", required=True)
p.add_argument("--wine", default="wine")
p.add_argument("--keep-hlsl", default="")
args = p.parse_args()
addon, args.guide = os.path.abspath(args.out), os.path.abspath(args.guide)
args.matpath = "zzztoon/generic"
with tempfile.TemporaryDirectory() as args.work, tempfile.TemporaryDirectory() as args.out:
    for i, kind in enumerate(KINDS):
        fl, co = port_values(HAIR if kind == "hair" else CLOTH)
        if kind == "metal":
            fl.update(_SpecIntensity=0.1, _Glossiness=1)
        for clip in (0, 1):
            emit(kind + ("clip" if clip else ""), args, fl, co, False, ["-", "-", "-", None],
                 extra=["ZT_GENERIC %d" % (i + 1), "ZT_ALPHACLIP %d" % clip, "ZT_PLAIN_NORMAL 1"])
            if kind == "face":
                for see, name in ((1, "facesee"), (2, "facemap")):
                    tag = emit(name + ("clip" if clip else ""), args, fl, co, False, ["-", "-", "-", None],
                               extra=["ZT_GENERIC 4", "ZT_SEE %d" % see, "ZT_ALPHACLIP %d" % clip, "ZT_PLAIN_NORMAL 1"])
                    os.remove(os.path.join(args.work, tag + "ol_ps3x.hlsl"))
    failed = compile_all(args)
    for f in os.listdir(os.path.join(args.out, "shaders", "fxc")):
        shutil.copy(os.path.join(args.out, "shaders", "fxc", f), os.path.join(addon, "shaders", "fxc"))
write_vtf(os.path.join(addon, "materials", args.matpath, "flat.vtf"), np.broadcast_to(np.float32([0.5, 0.5, 1, 1]), (4, 4, 4)))
print("%d shader(s) failed" % failed)
sys.exit(1 if failed else 0)
