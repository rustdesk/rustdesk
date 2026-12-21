# seglin.py <dir> [regex]: per "== " scenario: chars the peer typed, peer hotkeys, peer key-state changes, held at end.
import sys, re, os
d = sys.argv[1]; filt = sys.argv[2] if len(sys.argv) > 2 else ''
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
def load(f):
    out = []
    p = os.path.join(d, f)
    if not os.path.exists(p): return out
    for l in open(p, errors='replace'):
        l = l.rstrip('\n')
        if len(l) > 12 and l[2] == ':' and l[5] == ':': out.append((t(l[:12]), l[13:]))
    return out
st = load('steps.log'); ty = load('typed.log'); ks = load('keystate.log'); hk = load('peer-hotkeys.log')
marks = [(x, m) for x, m in st if m.startswith('== ')]
for i, (x0, m) in enumerate(marks):
    x1 = marks[i + 1][0] if i + 1 < len(marks) else 1e9
    if filt and not re.search(filt, m): continue
    typed = ''.join(eval(s.split(' ', 1)[1]) for x, s in ty if x0 <= x < x1)
    keys = [s.replace('held: ', '') for x, s in ks if x0 <= x < x1]
    end = [s for x, s in ks if x < x1]; end = end[-1].replace('held: ', '') if end else '?'
    hot = [s.split(' ', 1)[1] for x, s in hk if x0 <= x < x1]
    print(f"{m[3:78]:78} typed={typed!r} hot={hot} end={end}")
