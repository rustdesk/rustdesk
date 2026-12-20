# mergewin.py <controller timeline> <peer dir>: per "== " scenario, peer typed text, XI2 shift/delete order, held keys at end.
import sys
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
def load(p):
    out = []
    for l in open(p, errors='replace'):
        l = l.rstrip('\r\n')
        if len(l) > 12 and l[2] == ':' and l[5] == ':': out.append((t(l[:12]), l[13:]))
    return out
tl = load(sys.argv[1]); d = sys.argv[2]
ty = load(d + '/typed.log'); ks = load(d + '/keystate.log'); xi = load(d + '/xi2.log')
names = {'50': 'LShift', '62': 'RShift', '119': 'Del', '58': 'm', '36': 'Ret'}
marks = [(x, m) for x, m in tl if m.startswith('== ') or m.startswith('session [')]
for i, (x0, m) in enumerate(marks):
    x1 = marks[i + 1][0] if i + 1 < len(marks) else x0 + 15
    typed = ''.join(eval(s.split(' ', 1)[1]) for x, s in ty if x0 <= x < x1)
    seq = [f"{names.get(s.split()[1], s.split()[1])}{'↓' if 'Press' in s else '↑'}" for x, s in xi if x0 <= x < x1 and 'Key' in s and s.split()[1] in names]
    end = [s for x, s in ks if x < x1]
    print(f"{m[:72]:72} typed={typed!r} end={end[-1] if end else '?'}\n    xi2: {' '.join(seq)}")
