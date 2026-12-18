#!/usr/bin/env python3
# Throwaway e2e helper for #17703: timeline of the xdg_toplevel maximize traffic
# in a WAYLAND_DEBUG trace, with the harness's E2E-MARK lines in between.
#   analyze.py <trace>
# libwayland prints configure states only as array[n]: n/4 states. Hyprland sends
# 6 for a tiled window (maximized, activated, 4 x tiled) and 5 without maximized.
import re
import sys

RE_REQ = re.compile(r"->\s+xdg_toplevel[#@](\d+)\.(set_maximized|unset_maximized|set_title|set_app_id)\((.*)\)")
RE_CFG = re.compile(r"xdg_toplevel[#@](\d+)\.configure\((-?\d+), (-?\d+), array\[(\d+)\]\)")
RE_MARK = re.compile(r"E2E-MARK (.*)")

titles = {}
counts = {}
out = []
for line in open(sys.argv[1], errors="replace"):
    m = RE_MARK.search(line)
    if m:
        out.append(f"--- {m.group(1)}")
        continue
    m = RE_REQ.search(line)
    if m:
        tid, req, arg = m.groups()
        if req == "set_title":
            titles[tid] = arg.strip('"')
            continue
        if req == "set_app_id":
            continue
        counts[(tid, req)] = counts.get((tid, req), 0) + 1
        out.append(f"    toplevel {tid} ({titles.get(tid, '?')}): -> {req}")
        continue
    m = RE_CFG.search(line)
    if m:
        tid, w, h, n = m.groups()
        out.append(f"    toplevel {tid} ({titles.get(tid, '?')}): configure {w}x{h}, {int(n) // 4} states")
print("\n".join(out))
print()
for (tid, req), c in sorted(counts.items()):
    print(f"total toplevel {tid} ({titles.get(tid, '?')}): {req} x{c}")
