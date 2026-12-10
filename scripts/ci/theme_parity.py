#!/usr/bin/env python3
"""Write a theme.json that gives every themed colour the value it had at an older commit.

    python3 scripts/ci/theme_parity.py --base <commit> --out theme.json [--repo .]

The app reads each colour as `ThemeColor.color("KEY", plain)`. This script finds those sites in
the current tree (`static var NAME: UIColor { ThemeColor.color("KEY", ...) }`), looks up
`static let NAME = <expr>` in the same file at <base>, and evaluates <expr>. Sites that were
inline literals (or had another name) at <base> are listed in OVERRIDES. With the theme loaded,
the app should look exactly as it did at <base>.

No colour values live here except the system colours below; everything else is read from git.
Exits non-zero (listing them) if any key cannot be resolved, or if two sites disagree.
"""

import argparse
import json
import os
import re
import subprocess
import sys

# System colours (sRGB, light appearance) that the old sources used by name.
SYSTEM = {
    "systemBlue": (0x00, 0x7A, 0xFF, 1.0),
    "systemRed": (0xFF, 0x3B, 0x30, 1.0),
    "black": (0, 0, 0, 1.0),
    "white": (255, 255, 255, 1.0),
    "systemOrange": (0xFF, 0x95, 0x00, 1.0),
    "systemGray2": (0xAE, 0xAE, 0xB2, 1.0),
    "secondarySystemBackground": (0xF2, 0xF2, 0xF7, 1.0),
    "systemFill": (0x78, 0x78, 0x80, 0.2),
    "tertiarySystemFill": (0x76, 0x76, 0x80, 0.12),
}

# key -> ("system", name) | (path, regex whose group 1 is the old expression at <base>)
OVERRIDES = {
    "chrome.action": ("system", "systemBlue"),
    "app.tint": ("system", "systemBlue"),
    "pull.label": ("system", "systemBlue"),
    "home.sidebar.selectedIcon": ("system", "systemBlue"),
    "home.tabbar.selectedIcon": ("system", "systemBlue"),
    # Home colours whose plain value changed: before, the system's (light appearance).
    "home.sidebar.background": ("system", "secondarySystemBackground"),
    "home.sidebar.selected": ("system", "systemFill"),
    "home.tabbar.selected": ("system", "systemFill"),
    "home.newButton": ("system", "systemBlue"),
    "home.selectionCircle": ("system", "systemBlue"),
    "home.star": ("system", "systemOrange"),
    "home.folder": ("system", "systemGray2"),
    "home.menu.nameField": ("system", "tertiarySystemFill"),
    "check.glass": ("FlowNote/App/PagePanel.swift",
                    r"tint\.backgroundColor = (UIColor\([^)]*\))"),
    "check.ring": ("FlowNote/App/PagePanel.swift",
                   r"ring\.strokeColor = isChecked \?[^\n]*\n\s*: (UIColor\([^)]*\))"),
    "pen.chevron": ("FlowNote/App/PenSubBar.swift",
                    r"penChevron\.tintColor = (UIColor\([^)]*\))"),
    "pen.preview": ("FlowNote/App/PenSubBar.swift",
                    r"preview\.strokeColor = (UIColor\([^)]*\))"),
    "export.pdf": ("FlowNote/App/ExportScreen.swift", r"\.pdf: Look\(.*?color: (UIColor\([^)]*\))"),
    "export.pdfFill": ("FlowNote/App/ExportScreen.swift", r"\.pdf: Look\(.*?fill: (UIColor\([^)]*\))"),
    "export.image": ("FlowNote/App/ExportScreen.swift", r"\.image: Look\(.*?color: (UIColor\([^)]*\))"),
    "export.imageFill": ("FlowNote/App/ExportScreen.swift", r"\.image: Look\(.*?fill: (UIColor\([^)]*\))"),
    "export.flownote": ("FlowNote/App/ExportScreen.swift", r"\.flownote: Look\(.*?color: (UIColor\([^)]*\))"),
    "export.flownoteFill": ("FlowNote/App/ExportScreen.swift", r"\.flownote: Look\(.*?fill: (UIColor\([^)]*\))"),
}

SITE = re.compile(r'static var (\w+): UIColor \{ ThemeColor\.color\("([\w.]+)"')
NUM = r"([0-9]*\.?[0-9]+)(?:\s*/\s*255)?"
RGBA = re.compile(r"^UIColor\(red:\s*" + NUM + r",\s*green:\s*" + NUM + r",\s*blue:\s*" + NUM
                  + r",\s*alpha:\s*([0-9]*\.?[0-9]+)\)$")
WHITE = re.compile(r"^UIColor\(white:\s*" + NUM + r",\s*alpha:\s*([0-9]*\.?[0-9]+)\)$")


class Unresolved(Exception):
    pass


def git_show(repo, base, path, cache):
    if path not in cache:
        try:
            cache[path] = subprocess.run(["git", "-C", repo, "show", f"{base}:{path}"], check=True,
                                         capture_output=True).stdout.decode("utf-8")
        except subprocess.CalledProcessError:
            cache[path] = None
    return cache[path]


def channel(text, whole):
    """A channel from the source: `N / 255` (whole is True) is N; a bare number <= 1 is a fraction."""
    value = float(text)
    if whole or value > 1:
        return value
    return value * 255


def evaluate(expr, source, depth=0):
    """(r, g, b, a) with r, g, b in 0...255 for an old colour expression."""
    expr = expr.strip()
    if depth > 8:
        raise Unresolved(f"alias loop at {expr!r}")
    m = RGBA.match(expr)
    if m:
        parts = re.findall(r"(red|green|blue):\s*([0-9]*\.?[0-9]+)(\s*/\s*255)?", expr)
        rgb = [channel(v, bool(div)) for _, v, div in parts]
        return (*rgb, float(m.group(4)))
    m = WHITE.match(expr)
    if m:
        whole = "/" in expr.split(",")[0]
        w = channel(m.group(1), whole)
        return (w, w, w, float(m.group(2)))
    m = re.match(r"^(?:UIColor)?\.(\w+)$", expr)
    if m and m.group(1) in SYSTEM:
        return SYSTEM[m.group(1)]
    m = re.match(r"^(?:(\w+)\.)?(\w+)$", expr)
    if m and source is not None:
        # An alias: another static in the same file (`name` or `Type.name`).
        inner = find_static(source, m.group(2))
        if inner is not None:
            return evaluate(inner, source, depth + 1)
    raise Unresolved(f"cannot evaluate {expr!r}")


def find_static(source, name):
    m = re.search(r"static let " + re.escape(name) + r"(?:\s*:\s*UIColor)?\s*=\s*([^\n]+)", source)
    return m.group(1).strip() if m else None


def hex_of(rgba):
    r, g, b, a = rgba
    out = "#" + "".join(f"{max(0, min(255, round(c))):02X}" for c in (r, g, b))
    if abs(a - 1) > 1e-9:
        out += f"{max(0, min(255, round(a * 255))):02X}"
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--repo", default=".")
    args = parser.parse_args()

    # Sites in the current tree: key -> [(path, name)].
    sites = {}
    root = os.path.join(args.repo, "FlowNote")
    for folder, _, files in os.walk(root):
        for f in files:
            if not f.endswith(".swift"):
                continue
            full = os.path.join(folder, f)
            path = os.path.relpath(full, args.repo).replace(os.sep, "/")
            with open(full, encoding="utf-8") as handle:
                for name, key in SITE.findall(handle.read()):
                    sites.setdefault(key, []).append((path, name))
    for key in OVERRIDES:
        sites.setdefault(key, [])

    cache = {}
    colors, problems = {}, []
    for key in sorted(sites):
        values = set()
        try:
            if key in OVERRIDES:
                spec = OVERRIDES[key]
                if spec[0] == "system":
                    values.add(hex_of(SYSTEM[spec[1]]))
                else:
                    source = git_show(args.repo, args.base, spec[0], cache)
                    m = re.search(spec[1], source or "", re.S)
                    if not m:
                        raise Unresolved(f"{spec[0]}: pattern not found at {args.base}")
                    values.add(hex_of(evaluate(m.group(1), source)))
            else:
                for path, name in sites[key]:
                    source = git_show(args.repo, args.base, path, cache)
                    if source is None:
                        raise Unresolved(f"{path} not at {args.base}")
                    expr = find_static(source, name)
                    if expr is None:
                        raise Unresolved(f"{path}: no `static let {name}` at {args.base}")
                    values.add(hex_of(evaluate(expr, source)))
        except Unresolved as error:
            problems.append(f"{key}: {error}")
            continue
        if len(values) != 1:
            problems.append(f"{key}: sites disagree: {sorted(values)}")
            continue
        colors[key] = values.pop()

    if problems:
        print("theme_parity: unresolved keys:", file=sys.stderr)
        for p in problems:
            print("  " + p, file=sys.stderr)
        sys.exit(1)

    theme = {"format": 1, "name": "parity", "icons": {}, "colors": colors}
    with open(args.out, "w", encoding="utf-8") as handle:
        json.dump(theme, handle, indent=2, sort_keys=True)
        handle.write("\n")
    for key, value in colors.items():
        print(f"{key} {value}")


if __name__ == "__main__":
    main()
