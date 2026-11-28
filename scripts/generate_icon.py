"""Generate the FlowNote app icon (1024x1024 RGB PNG, no alpha). Standard library only.

    python scripts/generate_icon.py
"""

import math
import struct
import zlib
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "FlowNote" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"
N = 1024


def rounded_rect_alpha(x, y, x0, y0, x1, y1, r):
    cx = min(max(x, x0 + r), x1 - r)
    cy = min(max(y, y0 + r), y1 - r)
    d = math.hypot(x - cx, y - cy) - r
    return min(max(0.5 - d, 0.0), 1.0)


def stroke_distance(x, y):
    # A flowing ink line across the page: y = 560 + 70 sin((x - 250) / 70)
    best = 1e9
    for sx in range(max(250, int(x) - 90), min(780, int(x) + 90), 3):
        sy = 560 + 70 * math.sin((sx - 250) / 70)
        best = min(best, math.hypot(x - sx, y - sy))
    return best


def pixel(x, y):
    t = y / N
    bg = (int(28 + 20 * t), int(54 + 40 * t), int(110 + 60 * t))
    a = rounded_rect_alpha(x, y, 190, 150, 834, 874, 48)
    if a <= 0:
        return bg
    paper = (250, 250, 247)
    # ruled lines on the page
    if 230 < x < 794 and (y - 300) % 90 < 5 and 280 < y < 840:
        paper = (190, 205, 235)
    color = paper
    if 240 < x < 790 and 460 < y < 660:
        d = stroke_distance(x, y)
        ink = min(max(16.5 - d, 0.0), 1.0)
        if ink > 0:
            color = tuple(int(p * (1 - ink) + i * ink) for p, i in zip(paper, (30, 90, 220)))
    return tuple(int(b * (1 - a) + c * a) for b, c in zip(bg, color))


def main() -> None:
    rows = bytearray()
    for y in range(N):
        rows.append(0)
        for x in range(N):
            rows.extend(pixel(x + 0.5, y + 0.5))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", N, N, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(rows), 9))
    png += chunk(b"IEND", b"")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(png)
    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
