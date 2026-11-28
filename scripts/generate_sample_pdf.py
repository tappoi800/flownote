"""Generate the test PDF bundled with FlowNote (FlowNote/Resources/Sample.pdf).

Everything on the pages is drawn by this script (grids, lines, shapes, sample text),
so the PDF contains no third-party content. Pages deliberately have different sizes.
Pure standard library; the output is deterministic.

    python scripts/generate_sample_pdf.py
"""

import math
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "FlowNote" / "Resources" / "Sample.pdf"
MM = 72 / 25.4
PANGRAM = "The quick brown fox jumps over the lazy dog 0123456789"


class Page:
    def __init__(self, width: float, height: float, label: str):
        self.w, self.h, self.ops = width, height, []
        self.header(label)

    # --- primitives -----------------------------------------------------
    def stroke_rgb(self, r, g, b):
        self.ops.append(f"{r:.3f} {g:.3f} {b:.3f} RG")

    def fill_rgb(self, r, g, b):
        self.ops.append(f"{r:.3f} {g:.3f} {b:.3f} rg")

    def width(self, w):
        self.ops.append(f"{w:.3f} w")

    def line(self, x1, y1, x2, y2):
        self.ops.append(f"{x1:.2f} {y1:.2f} m {x2:.2f} {y2:.2f} l S")

    def rect(self, x, y, w, h, fill=False):
        self.ops.append(f"{x:.2f} {y:.2f} {w:.2f} {h:.2f} re {'f' if fill else 'S'}")

    def circle(self, cx, cy, r, fill=False):
        k = 0.5523 * r
        self.ops.append(
            f"{cx + r:.2f} {cy:.2f} m "
            f"{cx + r:.2f} {cy + k:.2f} {cx + k:.2f} {cy + r:.2f} {cx:.2f} {cy + r:.2f} c "
            f"{cx - k:.2f} {cy + r:.2f} {cx - r:.2f} {cy + k:.2f} {cx - r:.2f} {cy:.2f} c "
            f"{cx - r:.2f} {cy - k:.2f} {cx - k:.2f} {cy - r:.2f} {cx:.2f} {cy - r:.2f} c "
            f"{cx + k:.2f} {cy - r:.2f} {cx + r:.2f} {cy - k:.2f} {cx + r:.2f} {cy:.2f} c "
            + ("f" if fill else "S")
        )

    def text(self, x, y, size, s, bold=False):
        s = s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
        self.ops.append(f"BT /{'F2' if bold else 'F1'} {size:.2f} Tf {x:.2f} {y:.2f} Td ({s}) Tj ET")

    # --- building blocks ------------------------------------------------
    def header(self, label):
        self.fill_rgb(0.12, 0.23, 0.45)
        self.rect(0, self.h - 36, self.w, 36, fill=True)
        self.fill_rgb(1, 1, 1)
        self.text(18, self.h - 23, 13, "FlowNote test PDF", bold=True)
        self.text(160, self.h - 23, 10, label)
        self.fill_rgb(0, 0, 0)

    def size_note(self):
        self.fill_rgb(0.4, 0.4, 0.4)
        self.text(18, 14, 7, f"{self.w:.0f} x {self.h:.0f} pt  ({self.w / MM:.0f} x {self.h / MM:.0f} mm)")
        self.fill_rgb(0, 0, 0)

    def text_ladder(self, x, y, sizes):
        for size in sizes:
            self.text(x, y, size, f"{size:g} pt  {PANGRAM}")
            y -= size * 1.6 + 4
        return y

    def content(self) -> bytes:
        self.size_note()
        return "\n".join(self.ops).encode("latin-1")


def page_a4_grid() -> Page:
    p = Page(210 * MM, 297 * MM, "Page 1 - A4 portrait - 5 mm grid")
    top = p.h - 48
    p.stroke_rgb(0.75, 0.85, 0.95)
    p.width(0.3)
    x = 18.0
    while x <= p.w - 18:
        p.line(x, 30, x, top)
        x += 5 * MM
    y = 30.0
    while y <= top:
        p.line(18, y, p.w - 18, y)
        y += 5 * MM
    p.fill_rgb(1, 1, 1)
    p.rect(30, top - 190, p.w - 60, 170, fill=True)
    p.fill_rgb(0, 0, 0)
    p.text(40, top - 45, 18, "Write anywhere with Apple Pencil", bold=True)
    p.text_ladder(40, top - 75, [12, 9, 6, 4, 3, 2])
    return p


def page_a4_landscape_ruled() -> Page:
    p = Page(297 * MM, 210 * MM, "Page 2 - A4 landscape - 8 mm ruled")
    p.stroke_rgb(0.6, 0.7, 0.9)
    p.width(0.4)
    y = p.h - 70
    while y > 30:
        p.line(40, y, p.w - 30, y)
        y -= 8 * MM
    p.stroke_rgb(0.9, 0.45, 0.45)
    p.width(0.6)
    p.line(70, 30, 70, p.h - 50)
    return p


def page_letter_detail() -> Page:
    p = Page(612, 792, "Page 3 - US Letter - fine detail for zoom")
    cx, cy = p.w / 2, p.h / 2 + 60
    p.width(0.1)
    for i in range(1, 60):
        p.stroke_rgb(0.1, 0.1, 0.1) if i % 5 else p.stroke_rgb(0.85, 0.2, 0.2)
        p.circle(cx, cy, i * 3)
    p.stroke_rgb(0, 0, 0)
    for i in range(0, 360, 6):
        a = math.radians(i)
        p.line(cx, cy, cx + math.cos(a) * 180, cy + math.sin(a) * 180)
    p.text(40, 200, 10, "Hairlines (0.1 pt) and tiny text: zoom in, they should stay crisp.", bold=True)
    p.text_ladder(40, 180, [6, 4, 3, 2, 1.5, 1])
    return p


def page_b5_dots() -> Page:
    p = Page(182 * MM, 257 * MM, "Page 4 - B5 - dot grid")
    p.fill_rgb(0.55, 0.55, 0.6)
    y = 40.0
    while y < p.h - 50:
        x = 24.0
        while x < p.w - 20:
            p.circle(x, y, 0.6, fill=True)
            x += 5 * MM
        y += 5 * MM
    return p


def page_square_shapes() -> Page:
    p = Page(500, 500, "Page 5 - square - shapes to trace")
    colors = [(0.9, 0.3, 0.3), (0.2, 0.6, 0.3), (0.2, 0.4, 0.85), (0.85, 0.6, 0.1)]
    p.width(1.2)
    for i, (r, g, b) in enumerate(colors):
        p.stroke_rgb(r, g, b)
        p.circle(120 + (i % 2) * 260, 340 - (i // 2) * 220, 80)
        p.rect(80 + (i % 2) * 260, 300 - (i // 2) * 220, 80, 80)
    return p


def page_a5_boxes() -> Page:
    p = Page(148 * MM, 210 * MM, "Page 6 - A5 - practice boxes")
    p.stroke_rgb(0.5, 0.5, 0.5)
    p.width(0.5)
    size = 14 * MM
    y = p.h - 70 - size
    while y > 40:
        x = 24.0
        while x + size < p.w - 20:
            p.rect(x, y, size, size)
            x += size + 3 * MM
        y -= size + 3 * MM
    return p


def build_pdf(pages: list[Page]) -> bytes:
    objects: list[bytes] = []

    def add(body: bytes) -> int:
        objects.append(body)
        return len(objects)

    catalog = add(b"")  # placeholder, filled in below
    pages_obj = add(b"")
    font_regular = add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    font_bold = add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>")
    kids = []
    for page in pages:
        data = page.content()
        stream = add(b"<< /Length %d >>\nstream\n" % len(data) + data + b"\nendstream")
        kids.append(
            add(
                (
                    f"<< /Type /Page /Parent {pages_obj} 0 R /MediaBox [0 0 {page.w:.2f} {page.h:.2f}] "
                    f"/Resources << /Font << /F1 {font_regular} 0 R /F2 {font_bold} 0 R >> >> "
                    f"/Contents {stream} 0 R >>"
                ).encode()
            )
        )
    objects[catalog - 1] = f"<< /Type /Catalog /Pages {pages_obj} 0 R >>".encode()
    objects[pages_obj - 1] = (
        f"<< /Type /Pages /Kids [{' '.join(f'{k} 0 R' for k in kids)}] /Count {len(kids)} >>".encode()
    )

    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f"{number} 0 obj\n".encode() + body + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for offset in offsets:
        out += f"{offset:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objects) + 1} /Root {catalog} 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    return bytes(out)


def main() -> None:
    pages = [
        page_a4_grid(),
        page_a4_landscape_ruled(),
        page_letter_detail(),
        page_b5_dots(),
        page_square_shapes(),
        page_a5_boxes(),
    ]
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(build_pdf(pages))
    print(f"wrote {OUT} ({len(pages)} pages)")


if __name__ == "__main__":
    main()
