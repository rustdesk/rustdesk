#!/usr/bin/env python3
# Attribute keyboard-shortcuts-inhibitor requests in a WAYLAND_DEBUG trace to
# the toplevel (by title) whose wl_surface they name.
#   analyze.py <trace>  -> one line per toplevel: title, inhibit requests,
#                          active events, keyboard enters
import re
import sys
from collections import defaultdict

xdg_surface_of = {}   # xdg_surface id -> wl_surface id
toplevel_surface = {}  # xdg_toplevel id -> wl_surface id
title = {}            # wl_surface id -> last title
inhibits = defaultdict(int)
inhibitor_surface = {}  # inhibitor id -> wl_surface id
active = defaultdict(int)
enters = defaultdict(int)

for line in open(sys.argv[1], errors="replace"):
    if m := re.search(r"get_xdg_surface\(new id xdg_surface[#@](\d+), wl_surface[#@](\d+)\)", line):
        xdg_surface_of[m[1]] = m[2]
    elif m := re.search(r"xdg_surface[#@](\d+)\.get_toplevel\(new id xdg_toplevel[#@](\d+)\)", line):
        toplevel_surface[m[2]] = xdg_surface_of.get(m[1], "?")
    elif m := re.search(r'xdg_toplevel[#@](\d+)\.set_title\("(.*)"\)', line):
        title[toplevel_surface.get(m[1], "?")] = m[2]
    elif m := re.search(
        r"inhibit_shortcuts\(new id zwp_keyboard_shortcuts_inhibitor_v1[#@](\d+), wl_surface[#@](\d+)", line
    ):
        inhibits[m[2]] += 1
        inhibitor_surface[m[1]] = m[2]
    elif m := re.search(r"zwp_keyboard_shortcuts_inhibitor_v1[#@](\d+)\.active\(\)", line):
        active[inhibitor_surface.get(m[1], "?")] += 1
    elif m := re.search(r"wl_keyboard[#@]\d+\.enter\(\d+, wl_surface[#@](\d+)", line):
        enters[m[1]] += 1

surfaces = set(title) | set(inhibits) | set(enters)
for s in sorted(surfaces, key=lambda x: int(x) if x.isdigit() else 0):
    print(
        f"surface#{s}\ttitle={title.get(s, '')!r}\tinhibit_shortcuts={inhibits[s]}"
        f"\tactive={active[s]}\tkeyboard_enter={enters[s]}"
    )
print(f"TOTAL\tinhibit_shortcuts={sum(inhibits.values())}\tactive={sum(active.values())}")
