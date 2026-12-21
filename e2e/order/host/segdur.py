# segdur.py <steps.log> <typed.log>: per scenario/variant, median and p90 time from a pass's first typed char to its Return.
import sys, re, collections, statistics
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
marks = [(t(l[:12]), l[13:].strip()) for l in open(sys.argv[1]) if len(l) > 12 and l[2] == ':' and l[13:].startswith('== ')]
ty = [(t(l[:12]), eval(l.split(' typed ', 1)[1])) for l in open(sys.argv[2], errors='replace') if ' typed ' in l]
d = collections.defaultdict(list)
for i, (x0, lab) in enumerate(marks):
    if not lab.startswith('== FT'): continue
    x1 = marks[i + 1][0] if i + 1 < len(marks) else 1e9
    ev = [(x, s) for x, s in ty if x0 <= x < x1]
    if not ev: continue
    end = next((x for x, s in ev if '\r' in s or '\n' in s), ev[-1][0])
    k = re.search(r'\[(\w+)-(\w+)-(\w+)-', lab)
    d[(k.group(1) + '-' + k.group(2), k.group(3))].append((end - ev[0][0]) * 1000)
for k in sorted(d):
    v = sorted(d[k]); print(f"{k[0]:14} {k[1]:4} n={len(v)} median={statistics.median(v):.0f}ms p90={v[int(len(v) * 0.9) - 1]:.0f}ms")
