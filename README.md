# ZZZToon for Garry's Mod

Zenless Zone Zero style character shading for Garry's Mod: toon bands, specular, matcaps, rim light, SDF face
shadow and outlines.

**Based on HJT_Shaders by HJT Studio.** This is a modified version: an HLSL rewrite of the ZZZ part of their Blender
add-on. It is not an official HJT Studio release and is not endorsed by them. Licensed GPL-3.0-or-later with the extra
terms in `NOTICE`; share the full source with any release. Game textures belong to HoYoverse and are not covered by that licence.

## 1. Check that it works in your game

1. Run `git clone https://github.com/nguky079/gmod-zzztoon zzztoon` in `GarrysMod/garrysmod/addons` and start the game.
2. Look at the ground and run `zzztoon_test` in the console. A citizen with five coloured stripes, stepped shadows and
   a dark outline should appear. Run it again to remove it.

Purple and black, invisible, or see-through means the shaders need fixing before you convert a character.

## 2. Convert a character

You need the exported model folder with its material `.json` files and textures, Python 3, and a download of
https://github.com/meetric1/gmod_shader_guide (for the compiler).

```bash
pip install numpy pillow OpenEXR
```

```bash
python tools/convert.py "C:/zzz/Ellen" --out . --matpath models/me/ellen --guide "C:/gmod_shader_guide" --textures "C:/HJT_Shaders/data/zzz/shared"
```

- `--matpath` must match `$cdmaterials` in the model's QC, and the model's material names must match the JSON names.
- `--textures` is where the matcaps are. Leave it out if they are in the model folder.
- Existing VMTs with the same name are **overwritten**, so keep a copy of yours.
- Restart the game after converting. It doesn't reload a compiled shader with the same name.

Eyes, transparent parts and effects are listed as unsupported. Keep your usual VMTs for those.

## Any other character, in the game

No files needed. Hold C, right-click a character and tick **ZZZToon shading**, or run `zzztoon_add` for your current player
model. Do the same again to turn it off. The choice is saved per model file.

Each model file is remembered on its own: tick an NPC once, and every NPC with that model gets the shading from then on, also
after a restart. A player model and its NPC usually use different files, so tick both.

ZZZToon then builds toon materials from the model's own textures and picks a style from each material's name: `metal`,
`hair`, `face` or `head`, `skin`, and body for the rest, where light skin is found by its colour. Separate eye, brow, lash,
mouth and glass materials and see-through parts keep their own look. There is no metal shine from matcaps, and shadow
colours are generic. For a ZZZ character with a game export, `--port` below looks better.

If a part gets the wrong style, right-click and choose **ZZZToon materials...**, or run `zzztoon_menu` for your current
player model. Pointing at a material lights it up in the preview, and each one can be set to clothes, skin, hair, face,
metal or its original look. Set everything that moves with expressions to Face.

On very detailed models the eyes don't show through the hair, as that could stall the game. On models with more than 32 materials, only the first 32 are shaded and there are no outlines, as
the game can't replace more.

If a ticked character isn't shaded, look at it and run `zzztoon_debug` to see what ZZZToon knows about it.

After changing `shader_src`, run `tools/build_generic.py` to rebuild these shaders.

## Finished ports with the game export

`--port` gives an existing port the game's full shading without recompiling it or changing its files. Unzip the export
first, then:

```bash
python tools/convert.py "C:/zzz/Ellen" --port "C:/ellen_port/materials/models/someone/ellen" --matpath models/someone/ellen --out "C:/ellen_zzztoon" --guide "C:/gmod_shader_guide"
```

- `--out` can be an addon of its own. Delete the `zzztoon_*` files from its `shaders/fxc` folder, as ZZZToon has them.
- Materials are paired by name. Use `--name GAME=PORT` where the names differ.
- The port must use the game's own UVs.
- Use `--face-smd` when the eyes and brows share the face material. They then get one shade all over, which darkens as the light moves behind the face, and no outline.
- Eyes have no shader of their own yet, and transparent parts are drawn solid.

## Finished ports without the game export

`tools/convert_port.py` makes an approximate version from a port's own colour and normal maps:

```bash
python tools/convert_port.py "C:/my_port/materials/models/someone/character" --port-path models/someone/character --out "C:/my_character_zzztoon" --guide "C:/gmod_shader_guide"
```

- Characters from any game work, not only ZZZ. `--face NAME --face-smd Face.smd` bakes a smooth face shadow from a
  separate face mesh, `--skin NAME` marks a material as all skin, `--flex NAME` marks one that
  moves with expressions (separate eyes, brows or mouth) and `--skip NAME` leaves one out.
- The port's addon must stay installed, because its textures are used in place. None of its files are changed:
  replacements live under `materials/zzztoon/` and are swapped in while drawing.
- Skin is found by colour, the shadow colours are chosen by hand, and the face shadow is baked from the head's shape.
  Metal, specular, matcaps and the game's own shadow colours need the game export and `convert.py`.
- The colours are `SKIN`, `CLOTH` and `HAIR` at the top of the script.

## Packing it as a .gma

`addon.json` leaves out the folders the game doesn't need. The packer refuses `LICENSE` and `NOTICE`, so copies are in
`data_static/zzztoon/`. Link the source on the Workshop page.

## Settings

| Console variable | Default | |
|---|---|---|
| `zzztoon_enable` | 1 | Swap ported characters to toon materials, 0 = the original look |
| `zzztoon_flex` | 1 | Face flexes, 0 = static face |
| `zzztoon_eyes_through_hair` | 0.6 | How strongly eyes and brows show through the hair, 0 = off. Needs `zzztoon_flex 1` |
| `zzztoon_eyes_max` | 1 | How many characters show their eyes through the hair at once, nearest first. Each costs three extra passes |
| `zzztoon_rim` | 1 | Rim light strength |
| `zzztoon_map_light` | 0.6 | How much the map's light affects the character, 0 = studio light |
| `zzztoon_min_light` | 0.35 | Darkest the key light may get |
| `zzztoon_light_yaw` | -1 | Fixed light direction in degrees, -1 = follow the map |
| `zzztoon_outline` | 1 | Outlines on or off |
| `zzztoon_outline_distance` | 1500 | Where outlines stop, in units. They always stop where they get too thin to see, about 600 units at 1080p, and are left out of water reflections |
| `zzztoon_gpu_skinning` | 1 | Move the model on the graphics card, 0 = on the processor. Which is faster depends on your computer. Try 0 if a body part looks broken |

To see what each part costs, turn vsync off, look at your characters and run `zzztoon_bench`, then close the console and keep
still for a minute. It tries every setting in the same scene, reports the frame times and what was drawn in chat and the
console, and puts your settings back. `zzztoon_draws` only lists how often each character is drawn and which scripts
are behind it, the one that started it first. That takes two seconds.

If the game still runs slowly, `zzztoon_eyes_through_hair 0` saves the most near characters (three extra passes), then `zzztoon_outline 0` (one extra pass).

Outline width is `ZT_OUTLINE_SCALE` in `shader_src/zzztoon_vs.h` (1.0 = the game's width). Convert again after changing it.

## Not included yet

Shadows cast onto the character, hair shadow on the face, the layered eye shader, nose line, see-through hair, refracting or scrolling matcaps, glow
effects, colour LUTs, bloom, fog, flashlight, and the data the game keeps in vertex colours (outline width, height blend).
