"""Writes the tool bar / tab strip icons (FlowNote/Assets.xcassets/ChromeIcons) from their
measured shapes: `icons.py` draws each icon as stroked line art from numbers (screenshot pixels,
2 px = 1 pt) and `params.json` holds the numbers fitted to Goodnotes' icons. Each SVG is a 30 x
30 pt square centred on the icon, white strokes (used as a template: any colour, any size).
The pen (chrome-pen.svg) was made the same way earlier and is kept as it is.

    python tools/chrome-icons/export_svgs.py
"""
import json, pathlib, sys
here = pathlib.Path(__file__).parent
sys.path.insert(0, str(here))
import icons

params = json.loads((here / "params.json").read_text())
boxes = json.loads((here / "boxes.json").read_text())
boxes["lasso"] = [651, 167, 697, 206]
out = here.parent.parent / "FlowNote" / "Assets.xcassets" / "ChromeIcons"
for name, (draw, _) in icons.ICONS.items():
    x0, y0, x1, y1 = boxes[name]
    cx, cy = (x0 + x1 + 1) / 2, (y0 + y1 + 1) / 2
    icons.MAP[:] = [cx - 30, cy - 30, 0.5]
    p = params[name]
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 30 30" width="30" height="30">'
           f'<g fill="none" stroke="#fff" stroke-width="{p["w"] * 0.5:.3f}" stroke-linecap="round" stroke-linejoin="round">'
           f'{draw(p)}</g></svg>')
    (out / f"chrome-{name}.imageset" / f"chrome-{name}.svg").write_text(svg)
    icons.MAP[:] = [0.0, 0.0, 1.0]
    print("wrote", name)
