# segxi.py <dir> [regex]: per "== " scenario: the peer's raw XI2 key/button sequence (Ctrl=37 Shift=50 Alt=64).
import sys, re, os
d = sys.argv[1]; filt = sys.argv[2] if len(sys.argv) > 2 else ''
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
nm = {'37': 'Ctrl', '50': 'Shift', '64': 'Alt', '58': 'm', '36': 'Ret'}
st = [(t(l[:12]), l[13:].rstrip()) for l in open(os.path.join(d, 'steps.log')) if len(l) > 12 and l[2] == ':']
xi = []
for l in open(os.path.join(d, 'xi2.log')):
    p = l.split()
    if len(p) == 3: xi.append((t(p[0]), p[1], p[2]))
marks = [(x, m) for x, m in st if m.startswith('== ')]
for i, (x0, m) in enumerate(marks):
    x1 = marks[i + 1][0] if i + 1 < len(marks) else 1e9
    if filt and not re.search(filt, m): continue
    seq = []
    for x, ev, det in xi:
        if x0 <= x < x1:
            if 'Button' in ev: seq.append(('B' + det) + ('↓' if 'Press' in ev else '↑'))
            else: seq.append(nm.get(det, det) + ('↓' if 'Press' in ev else '↑'))
    print(f"{m[3:80]:80}\n    {' '.join(seq)}")
