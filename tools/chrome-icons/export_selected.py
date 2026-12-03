"""Run: python tools/chrome-icons/export_selected.py

Coloured versions of the six middle tool icons (selected look, as Goodnotes).
Same paths as the white SVGs in FlowNote/Assets.xcassets/ChromeIcons; colours sRGB, measured
on Goodnotes screenshots (Display P3 converted to sRGB)."""
import pathlib, re
here = pathlib.Path(__file__).parent
icons = here.parent.parent / "FlowNote" / "Assets.xcassets" / "ChromeIcons"

INK = "#1E1B1B"
C = dict(
    lasso="#B9F4FE", white="#FFFFFF",
    barrel="#00C2DF", tip="#E2D58D",
    eraser="#E1DDDC", cap="#45BFDA",
    textbox="#45BFDA",
    sky="#B2C7DC", hill="#C1D36F", sun="#FDDE39",
    laser="#726E6E", hole="#ABAFB3", red="#E50109",
)

def white(name):
    s = (icons / f"chrome-{name}.imageset" / f"chrome-{name}.svg").read_text()
    width = re.search(r'stroke-width="([\d.]+)"', s).group(1)
    body = re.search(r'stroke-linejoin="round">(.*)</g>', s).group(1)
    return width, body

def svg(width, fills, strokes, defs=""):
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 30 30" width="30" height="30">'
            + (f"<defs>{defs}</defs>" if defs else "")
            + f'<g stroke="none">{fills}</g>'
            + f'<g fill="none" stroke="{INK}" stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round">{strokes}</g></svg>')

out = {}

# Lasso: the dashed outline's inside light cyan, the arrow white.
w, body = white("lasso")
paths = re.findall(r'<path d="([^"]+)"/>', body)
arrow = paths[0]
lasso_fill = ("M5.981 5.650 Q7.366 3.869 9.381 4.300 L11.916 5.059 Q14.413 6.197 15.631 6.344 L18.156 6.522"
              " Q21.875 6.375 21.900 7.250 L23.103 9.438 Q23.488 12.137 23.262 13.500 L18.000 19.000"
              " L13.594 22.528 Q11.906 22.844 9.547 22.894 L7.056 22.584 Q4.431 21.663 5.544 19.656"
              " L7.337 17.803 Q8.788 16.203 7.981 14.122 L6.775 11.725 Q5.681 10.137 5.238 8.169 Z")
# The arrow has a white rim over the cyan (about 1 pt beyond its line).
halo = (f'<path d="{arrow}" fill="{C["white"]}" stroke="{C["white"]}" stroke-width="3" stroke-linejoin="round"'
        ' clip-path="url(#lasso)"/>')
out["lasso"] = svg(w, f'<path d="{lasso_fill}" fill="{C["lasso"]}"/>{halo}<path d="{arrow}" fill="{C["white"]}"/>', body,
                   f'<clipPath id="lasso"><path d="{lasso_fill}"/></clipPath>')

# Pen: barrel cyan, the sharpened part beige.
w, body = white("pen")
barrel = "M12.566 21.996 L24.004 10.420 A2.820 2.820 0 0 0 19.991 6.456 L8.554 18.032 Z"
tip = "M8.554 18.032 L12.566 21.996 L6.782 24.361 Q5.545 24.867 6.083 23.644 Z"
out["pen"] = svg(w, f'<path d="{barrel}" fill="{C["barrel"]}"/><path d="{tip}" fill="{C["tip"]}"/>', body)

# Eraser: body light grey, the cap (beyond the line) cyan.
w, body = white("eraser")
eraser = re.findall(r'<path d="([^"]+)"/>', body)[0]
defs = '<clipPath id="cap"><path d="M-0.28 -4.66 L35.30 30.11 L40 -10 L0 -20 Z"/></clipPath>'
out["eraser"] = svg(w, f'<path d="{eraser}" fill="{C["eraser"]}"/><path d="{eraser}" fill="{C["cap"]}" clip-path="url(#cap)"/>',
                    body, defs)

# Text box: the box cyan, the corner circles white.
w, body = white("textbox")
circles = "".join(f'<circle cx="{x}" cy="{y}" r="1.531" fill="{C["white"]}"/>' for x, y in
                  [(6.016, 7), (6.016, 23), (23.969, 7), (23.969, 23)])
out["textbox"] = svg(w, f'<path d="M6.016 7 L23.969 7 L23.969 23 L6.016 23 Z" fill="{C["textbox"]}"/>{circles}', body)

# Image: sky blue-grey, sun yellow, hills yellow-green (inside the frame).
w, body = white("image")
frame = re.findall(r'<path d="([^"]+)"/>', body)[0]
defs = f'<clipPath id="frame"><path d="{frame}"/></clipPath>'
hills = (f'<g clip-path="url(#frame)" fill="{C["hill"]}">'
         '<path d="M17.250 17.750 L20.205 14.795 Q21.000 14.000 21.790 14.801 L25.188 18.250 L27 27 L10 27 Z"/>'
         '<path d="M7.141 23.875 L14.205 16.796 Q15.000 16.000 15.795 16.795 L22.188 23.188 L26 27 L4 27 Z"/></g>')
out["image"] = svg(w, f'<path d="{frame}" fill="{C["sky"]}"/>{hills}<circle cx="10.984" cy="12.000" r="2.016" fill="{C["sun"]}"/>',
                   body, defs)

# Laser: body grey, its window light grey, the light red (no dark outline).
w, body = white("laser")
parts = re.findall(r'<(?:path d="[^"]+"|circle [^/]+)/>', body)
case, window, dot, rays = parts[0], parts[1], parts[2], parts[3:]
case_d = re.search(r'd="([^"]+)"', case).group(1)
red = (f'<g stroke="{C["red"]}">' + dot.replace("/>", f' fill="{C["red"]}"/>') + "".join(rays) + "</g>")
out["laser"] = svg(w, f'<path d="{case_d}" fill="{C["laser"]}"/>' + window.replace("/>", f' fill="{C["hole"]}" stroke="none"/>'),
                   case + window + red)

for name, s in out.items():
    (icons / f"chrome-{name}-selected.imageset" / f"chrome-{name}-selected.svg").write_text(s, encoding="utf8", newline=chr(10))
    print("wrote", name)
