#!/usr/bin/env python3
"""Sums up a Time Profiler trace (xctrace export of the time-profile table, XML).

Usage: profile_summary.py <export.xml> [label]

Prints, per thread, the samples; for the main thread: the functions on top of the stack (self
time) and the app's own functions anywhere on the stack (inclusive time), most first.
"""
import collections
import sys
import xml.etree.ElementTree as ET


def main() -> None:
    path = sys.argv[1]
    label = sys.argv[2] if len(sys.argv) > 2 else path
    root = ET.parse(path).getroot()
    by_id = {}
    for el in root.iter():
        i = el.get("id")
        if i is not None:
            by_id[i] = el

    def real(el):
        while el is not None and el.get("ref") is not None:
            el = by_id.get(el.get("ref"))
        return el

    def weight_ms(row):
        w = real(row.find("weight"))
        if w is None or w.text is None:
            return 1.0
        try:
            return int(w.text) / 1e6  # nanoseconds
        except ValueError:
            return 1.0

    threads = collections.Counter()
    self_main = collections.Counter()
    incl_main = collections.Counter()
    main_total = 0.0
    rows = root.iter("row")
    first = None
    for row in rows:
        if first is None:
            first = ET.tostring(row, encoding="unicode")[:600]
        thread = real(row.find("thread"))
        name = thread.get("fmt", "?") if thread is not None else "?"
        ms = weight_ms(row)
        threads[name.split("(")[0].strip()[:60]] += ms
        if "Main Thread" not in name:
            continue
        main_total += ms
        bt = real(row.find("backtrace"))
        if bt is None:
            continue
        frames = [real(f) for f in bt.findall("frame")]
        frames = [f for f in frames if f is not None]
        if not frames:
            continue
        self_main[frames[0].get("name", "?")[:110]] += ms
        seen = set()
        for f in frames:
            binary = real(f.find("binary"))
            # The app (a debug build for the simulator: FlowNote.debug.dylib).
            if binary is None or not binary.get("name", "").startswith("FlowNote"):
                continue
            n = f.get("name", "?")[:110]
            if n not in seen:
                seen.add(n)
                incl_main[n] += ms

    print(f"PROFILE {label}: main thread {main_total:.0f} ms sampled")
    if first is None:
        print(f"PROFILE {label}: no samples")
        return
    for name, ms in threads.most_common(8):
        print(f"PROFILE {label} thread: {ms:7.0f} ms  {name}")
    for name, ms in self_main.most_common(25):
        print(f"PROFILE {label} main self: {ms:7.0f} ms  {name}")
    for name, ms in incl_main.most_common(25):
        print(f"PROFILE {label} main app (incl.): {ms:7.0f} ms  {name}")


if __name__ == "__main__":
    main()
