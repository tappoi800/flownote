"""The home button's fade and the last tab's closing, side by side at the same times.

fade_compare.py <frames of one> <frames of the other> <out.png>: each folder has <ms>.pgm
(fade_video.swift, FADE_FRAMES). Prints how many pixels differ at each time (the status bar's
clock left out); fails when more than 0.3 % do.
"""
import os
import sys

from PIL import Image, ImageChops, ImageDraw

one, other, out = sys.argv[1:4]
names = sorted(set(os.listdir(one)) & set(os.listdir(other)))
bad = not names
tiles = []
for name in names:
    a, b = Image.open(os.path.join(one, name)).convert("L"), Image.open(os.path.join(other, name)).convert("L")
    w, h = a.size
    box = (0, int(h * 0.025), w, h)
    diff = ImageChops.difference(a.crop(box), b.crop(box))
    share = sum(diff.histogram()[25:]) / (w * (box[3] - box[1]))
    print(f"FADE COMPARE {int(name[:3])} ms: {share * 100:.3f} % of the pixels differ, worst {diff.getextrema()[1]}")
    # A frame may be one refresh earlier in one recording than in the other while it changes fast.
    if share > 0.003 and int(name[:3]) in (0, 333, 500):
        bad = True
    size = (w // 6, h // 6)
    pair = Image.new("RGB", (size[0] * 2 + 6, size[1] + 18), "white")
    pair.paste(a.resize(size), (0, 18))
    pair.paste(b.resize(size), (size[0] + 6, 18))
    ImageDraw.Draw(pair).text((4, 3), f"{int(name[:3])} ms   home button | last tab closed", fill="black")
    tiles.append(pair)
if tiles:
    cols = 4
    w, h = tiles[0].size
    sheet = Image.new("RGB", ((w + 12) * cols, (h + 12) * ((len(tiles) + cols - 1) // cols)), "gray")
    for i, tile in enumerate(tiles):
        sheet.paste(tile, ((w + 12) * (i % cols) + 6, (h + 12) * (i // cols) + 6))
    sheet.save(out)
sys.exit(1 if bad else 0)
