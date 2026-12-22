"""Prints the measurements of a library of 1570 notes (LargeLibraryTiming.swift), a line per step.

main = the main thread's own processor time in a display frame, wall = the time it was awake
(other work on the CI machine included): median / top 1 % / longest, in milliseconds.
"""
import json
import os
import sys

bad = False
for path in sys.argv[1:]:
    if not os.path.exists(path):
        print(f"::error::{path} is missing")
        continue
    rows = json.load(open(path))
    label = os.path.basename(path)[6:-5]
    merged = {}
    for r in rows:
        merged.setdefault(r["step"], []).append(r)
    for step, rs in merged.items():
        def worst(key, i):
            return max(r[key][i] for r in rs)

        def middle(key):
            values = sorted(r[key][0] for r in rs)
            return values[len(values) // 2]

        def total(key):
            return sum(r[key] for r in rs)

        print(f"LARGE {label} {step}: main {middle('cpu'):.1f} / {worst('cpu', 1):.1f} / {worst('cpu', 2):.1f} ms, "
              f"wall {middle('wall'):.1f} / {worst('wall', 1):.1f} / {worst('wall', 2):.1f} ms, "
              f"over 8.3 ms: main {total('over8cpu')} wall {total('over8wall')} of {total('frames')} frames, "
              f"dropped {total('dropped')}, longest gap {max(r['longestGapMs'] for r in rs):.0f} ms, "
              f"memory {max(r['memoryMB'] for r in rs):.0f} MB, reading in {total('framesReading')} frames, {total('pagesRead')} pages read")
        # Reading handwriting belongs to a still screen ("idle") only.
        if not step.endswith("idle") and total("framesReading") > 0:
            bad = True
            print(f"::error::handwriting was read during {label} {step}")
        work = {}
        for r in rs:
            for name, v in r.get("work", {}).items():
                w = work.setdefault(name, [0, 0, 0, 0, 0])
                work[name] = [w[0] + v[0], w[1] + v[1], max(w[2], v[2]), w[3] + v[3], max(w[4], v[4])]
        for name, v in sorted(work.items(), key=lambda kv: -kv[1][3]):
            print(f"LARGE WORK {label} {step} | {name}: {v[0]:.0f} times, {v[1]:.0f} ms in all (longest {v[2]:.0f}), "
                  f"on the main thread {v[3]:.0f} ms (longest {v[4]:.1f})")
if bad:
    sys.exit(1)
