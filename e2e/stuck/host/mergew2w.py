# mergew2w.py <controller timeline> <peermon.txt>: per scenario, what the Windows peer got.
import sys
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
def load(p):
    out = []
    for l in open(p, encoding='utf-8-sig', errors='replace'):
        l = l.rstrip('\r\n')
        if len(l) > 12 and l[2] == ':' and l[5] == ':': out.append((t(l[:12]), l[13:]))
    return out
tl = load(sys.argv[1]); pm = load(sys.argv[2])
vk = {'A0': 'LShift', 'A1': 'RShift', '10': 'Shift', '2E': 'Del', '4D': 'm', '0D': 'Ret', '00': 'vk0'}
marks = [(x, m) for x, m in tl if m.startswith('== ') or m.startswith('session [')]
for i, (x0, m) in enumerate(marks):
    x1 = marks[i + 1][0] if i + 1 < len(marks) else x0 + 15
    seg = [(x, s) for x, s in pm if x0 <= x < x1]
    ll = []
    for x, s in seg:
        if s.startswith('ll '):
            f = dict(p.split('=') for p in s.split()[1:4])
            ext = 'e' if int(f['fl'], 16) & 1 else ''
            inj = '' if int(f['fl'], 16) & 0x10 else '(real)'
            ll.append(f"{vk.get(f['vk'], f['vk'])}/{f['sc']}{ext}{inj}{'↑' if s.endswith('up') else '↓'}")
    chars = ''.join(s[5:] if s[5:] != '\\x0d' else '⏎' for x, s in seg if s.startswith('char '))
    other = [s for x, s in seg if s.startswith(('Shift+Delete', 'dialog', 'form down M', 'form activated'))]
    st = [s for x, s in pm if x < x1 and s.startswith('state ')]
    print(f"{m[:70]}\n    ll: {' '.join(ll)}\n    chars={chars!r} end: {st[-1][6:] if st else '?'}")
    for o in other: print(f"    {o}")
