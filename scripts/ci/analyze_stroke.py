"""Measure whether existing ink gets blurrier when a new stroke is committed.

    python analyze_stroke.py <mode> <frames-dir> <before.png> <after.png> <out-dir>

Inputs (all from the CI simulator, iPad 2x screen):
  frames-dir   video frames cropped to x 300..1800, y 280..1700 (device pixels)
  before/after lossless XCUITest screenshots (full screen) before and after the stroke

The "existing ink" region (sample strokes drawn at launch) is device pixels x 700..1400,
y 280..600. The new stroke is drawn lower down, around y 1510..1660.

Metric, as in the report from the real iPad: the number of intermediate-tone pixels
(luminance 30..225) in the existing-ink region. A softer (blurrier) rendering of the same
ink has more of them. Prints one summary line and writes crops for a visual check.
"""

import statistics
import sys
from pathlib import Path

from PIL import Image, ImageChops

INK_BOX_SCREEN = (700, 280, 1400, 600)
CROP_ORIGIN = (300, 280)
INK_BOX_FRAME = tuple(v - CROP_ORIGIN[i % 2] for i, v in enumerate(INK_BOX_SCREEN))
STROKE_BOX_FRAME = (0, 1150, 1500, 1420)


def luminance(im):
    return im.convert("L")


def intermediate(im) -> int:
    hist = luminance(im).histogram()
    return sum(hist[31:225])


def dark(im) -> int:
    hist = luminance(im).histogram()
    return sum(hist[:80])


def is_app(frame) -> bool:
    r, g, b = frame.convert("RGB").getpixel((5, frame.height // 2))
    return min(r, g, b) > 200 and max(r, g, b) - min(r, g, b) < 24


def main() -> None:
    mode, frames_dir, before_path, after_path, out = sys.argv[1:6]
    out_dir = Path(out)
    out_dir.mkdir(parents=True, exist_ok=True)

    # Lossless screenshots: exact before/after comparison.
    before = Image.open(before_path).convert("RGB").crop(INK_BOX_SCREEN)
    after = Image.open(after_path).convert("RGB").crop(INK_BOX_SCREEN)
    changed = sum(1 for px in ImageChops.difference(before, after).getdata() if px != (0, 0, 0))
    shot_before, shot_after = intermediate(before), intermediate(after)

    # Video: before / while drawing / after lift.
    frames = []
    for path in sorted(Path(frames_dir).glob("frame-*.png")):
        im = Image.open(path).convert("RGB")
        if is_app(im):
            frames.append((path, im))
    series = [(p, intermediate(im.crop(INK_BOX_FRAME)), dark(im.crop(STROKE_BOX_FRAME))) for p, im in frames]
    first_ink = next((i for i, (_, _, d) in enumerate(series) if d > 0), None)
    if first_ink is None or first_ink < 5:
        print(f"::error::[{mode}] could not find the new stroke in the video ({len(series)} app frames)")
        sys.exit(1)
    final_dark = series[-1][2]
    v_before = [v for _, v, _ in series[max(first_ink - 10, 0):first_ink]]
    # While drawing: the new stroke is visible but still growing.
    v_during = [v for _, v, d in series[first_ink:] if 0 < d < final_dark * 0.97]
    v_after = [v for _, v, _ in series[-10:]]
    med = lambda xs: statistics.median(xs) if xs else float("nan")

    # Crops for a visual check (3x, nearest neighbour so pixels stay visible).
    def save(index, name):
        im = frames[index][1].crop(INK_BOX_FRAME)
        im = im.crop((200, 60, 420, 200)).resize((660, 420), Image.NEAREST)
        im.save(out_dir / f"{name}.png")

    during_indices = [i for i, (_, _, d) in enumerate(series) if 0 < d < final_dark * 0.97]
    save(first_ink - 1, "1-before")
    if during_indices:
        save(during_indices[len(during_indices) // 2], "2-during")
    save(len(series) - 1, "3-after")

    print(
        f"[{mode}] screenshots: existing-ink pixels changed={changed}, "
        f"intermediate before={shot_before} after={shot_after} | "
        f"video intermediate before={med(v_before)} during={med(v_during)} after={med(v_after)} "
        f"(frames: before={len(v_before)} during={len(v_during)} after={len(v_after)})"
    )
    (out_dir / "result.txt").write_text(
        f"changed={changed}\nshot_before={shot_before}\nshot_after={shot_after}\n"
        f"video_before={med(v_before)}\nvideo_during={med(v_during)}\nvideo_after={med(v_after)}\n"
    )


if __name__ == "__main__":
    main()
