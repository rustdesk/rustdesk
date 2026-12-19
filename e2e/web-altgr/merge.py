# merge.py <timeline> <keystate.log> <hotkeys.log> [from] [to]: interleave controller steps and peer events by UTC time.
import sys
def load(p, tag):
    out = []
    for l in open(p, encoding="utf-8", errors="replace"):
        l = l.strip()
        if len(l) > 12 and l[2] == ":" and l[5] == ":":
            out.append((l[:12], tag, l[13:]))
    return out
tl = load(sys.argv[1], "ctl"); ks = load(sys.argv[2], "PEER"); hk = load(sys.argv[3], "PEER")
lo = sys.argv[4] if len(sys.argv) > 4 else tl[0][0]; hi = sys.argv[5] if len(sys.argv) > 5 else tl[-1][0]
for t, tag, m in sorted(tl + ks + hk):
    if lo <= t <= hi:
        if tag == "ctl" and m.startswith("=="): print()
        print(f"{t} {tag:4} {m}")
