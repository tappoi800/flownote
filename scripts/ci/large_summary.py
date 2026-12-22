"""Prints the measurements of a library of 1570 notes (LargeLibraryTiming.swift), a line per step.

main = the main thread's own processor time in a display frame, wall = the time it was awake
(other work on the CI machine included): median / top 1 % / longest, in milliseconds.
"""
import json
import os
import sys
import unicodedata

bad = False
args = sys.argv[1:]
cut = args.index("--steps") if "--steps" in args else len(args)
starts, steps = args[1:cut], args[cut + 1:]


def start_rows(path):
    """The start of the app (large-start-*.json): times from the app's process, by case."""
    global bad
    groups = {}
    for r in json.load(open(path)):
        groups.setdefault(r["name"], []).append(r)
    for name, rs in groups.items():
        def middle(key):
            values = sorted(r[key] for r in rs)
            return values[len(values) // 2]

        print(f"START {name}: home {middle('homeMs'):.0f} ms, note {middle('noteMs'):.0f} ms, spinner {middle('spinnerMs'):.0f} ms "
              f"(first screen {middle('firstScreenMs'):.0f} ms; home each {[round(r['homeMs']) for r in rs]}, note each {[round(r['noteMs']) for r in rs]}, "
              f"spinner each {[round(r['spinnerMs']) for r in rs]}; main thread's longest frame {max(r['cpu'][2] for r in rs):.0f} ms)")
        for r in rs:
            left, now = r["left"], r["now"]
            for t in (left, now):  # the same name, its marks in one character or two
                t["titles"] = [unicodedata.normalize("NFC", x) for x in t["titles"]]
            same = left["titles"] == now["titles"] and left["selected"] == now["selected"] and left["page"] == now["page"] \
                and abs(left["y"] - now["y"]) <= 1
            if not same:
                bad = True
                print(f"::error::START {name}: the tabs are not as they were left: {left} -> {now}")


def first_rows(path):
    """The 20 seconds after the app opened (large-first20.json), by case."""
    groups = {}
    for r in json.load(open(path)):
        groups.setdefault(r["name"], []).append(r)
    for name, rs in groups.items():
        print(f"FIRST20 {name}: over 8.3 ms: main {[r['over8cpu'] for r in rs]} wall {[r['over8wall'] for r in rs]} of {rs[0]['frames']} frames, "
              f"longest main {[round(r['cpu'][2]) for r in rs]} wall {[round(r['wall'][2]) for r in rs]} ms, dropped {[r['dropped'] for r in rs]}, "
              f"memory {[round(r['memoryMB']) for r in rs]} MB, notes {rs[0]['library']}, without a cover {[r['coversMissing'] for r in rs]}, pages read {[r['pagesRead'] for r in rs]}")
        for r in rs:
            for work, v in sorted(r["work"].items(), key=lambda kv: -kv[1][1]):
                print(f"FIRST20 WORK {name} | {work}: {v[0]:.0f} times, {v[1]:.0f} ms in all (longest {v[2]:.0f}), on the main thread {v[3]:.0f} ms (longest {v[4]:.1f})")


if args[0] == "--first20":
    first_rows(args[1])
    sys.exit(0)
for path in starts:
    if os.path.exists(path):
        start_rows(path)
    else:
        bad = True
        print(f"::error::{path} is missing")
for path in steps:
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
        # Reading handwriting belongs to a still screen ("idle") only; the tap that begins a step
        # stops it (Vision lets go after some 50 ms).
        if not step.endswith("idle") and total("framesReading") > 9:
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
