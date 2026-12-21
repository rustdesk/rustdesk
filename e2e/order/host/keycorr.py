# keycorr.py <steps.log> <keyprobe.log> <segft output>: per base pass, Shift-involving completion inversions vs typed errors.
import sys, re, datetime, collections
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
marks = [(t(l[:12]), l[13:].strip()) for l in open(sys.argv[1]) if len(l) > 12 and l[2] == ':' and l[13:].startswith('== ')]
ev = []
for l in open(sys.argv[2]):
    p = l.split(None, 5)
    if len(p) < 6: continue
    d = datetime.datetime.fromtimestamp(int(p[2]) / 1e6, datetime.timezone.utc)
    ev.append((int(p[0]), int(p[4]), d.hour * 3600 + d.minute * 60 + d.second + d.microsecond / 1e6, p[5].split()))
ev.sort()
bad = {}
for l in open(sys.argv[3]):
    m = re.match(r'\s*\S+\s+\[([^\]]+)\]\s+got=', l)
    if m: bad[m.group(1)] = 1
tab = collections.Counter()
for i, (x0, lab) in enumerate(marks):
    m = re.search(r'\[([^\]]+)\]', lab)
    if not lab.startswith('== FT') or not m or '-base-' not in m.group(1): continue
    x1 = marks[i + 1][0] if i + 1 < len(marks) else 1e9
    es = [e for e in ev if x0 <= e[2] < x1]
    sh = sum(1 for a in range(len(es)) for b in range(a + 1, len(es))
             if es[a][1] > es[b][1] and '50' in (es[a][3][1], es[b][3][1]) and es[a][3][1] != es[b][3][1])
    key = m.group(1).rsplit('-', 3)[0]
    tab[(key, bad.get(m.group(1), -1) > 0, sh > 0)] += 1
for k in sorted({k[0] for k in tab}):
    print(f"{k:10} bad&shift-inv={tab[(k, True, True)]} bad&none={tab[(k, True, False)]} "
          f"ok&shift-inv={tab[(k, False, True)]} ok&none={tab[(k, False, False)]}")
