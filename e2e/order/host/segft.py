# segft.py <steps.log> <typed.log|mon.log> <expected text>: per "== FT" pass, what the peer typed vs the expected text.
import sys, re, collections
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
exp = sys.argv[3]
marks = [(t(l[:12]), l[13:].strip()) for l in open(sys.argv[1]) if len(l) > 12 and l[2] == ':' and l[13:].startswith('== ')]
src = open(sys.argv[2], errors='replace').read().splitlines()
ev = []
XK = dict(zip([38,56,54,40,26,41,42,43,31,44,45,46,58,57,32,33,24,27,39,28,30,55,25,53,29,52], 'abcdefghijklmnopqrstuvwxyz'))
if any(' RawKey' in l for l in src[:50]):
    shift = False
    for l in src:
        p = l.split()
        if len(p) != 3 or not p[1].startswith('RawKey'): continue
        code, down = int(p[2]), p[1] == 'RawKeyPress'
        if code in (50, 62): shift = down
        elif down and code in XK: ev.append((t(p[0]), XK[code].upper() if shift else XK[code]))
        elif down and code == 36: ev.append((t(p[0]), '\n'))
elif any(' typed ' in l for l in src[:50]):
    for l in src:
        if ' typed ' in l: ev.append((t(l[:12]), eval(l.split(' typed ', 1)[1])))
else:
    shift = False
    for l in src:
        m = re.match(r'(\S+) key vk=0x(\w+) sc=0x\w+ (down|up)', l)
        if not m: continue
        vk, down = int(m.group(2), 16), m.group(3) == 'down'
        if vk in (0xA0, 0xA1, 0x10): shift = down
        elif down and 0x41 <= vk <= 0x5A: ev.append((t(m.group(1)), chr(vk) if shift else chr(vk).lower()))
        elif down and vk == 0x0D: ev.append((t(m.group(1)), '\n'))
tot = collections.Counter()
for i, (x0, lab) in enumerate(marks):
    if not lab.startswith('== FT'): continue
    x1 = marks[i + 1][0] if i + 1 < len(marks) else 1e9
    got = ''.join(c for x, c in ev if x0 <= x < x1).replace('\r', '\n').split('\n')[0]
    key = re.search(r'\[(\w+)-(\w+)-(\w+)-', lab); k = (key.group(1) + '-' + key.group(2), key.group(3)) if key else ('?', '?')
    case = sum(1 for a, b in zip(got, exp) if a != b and a.lower() == b.lower())
    other = sum(1 for a, b in zip(got, exp) if a.lower() != b.lower()) + abs(len(got) - len(exp))
    tot[k + ('passes',)] += 1; tot[k + ('case',)] += case; tot[k + ('other',)] += other; tot[k + ('bad',)] += (got != exp)
    if got != exp: print(f"{lab[6:]:28} got={got!r}")
for k in sorted({k[:2] for k in tot}):
    print(f"{k[0]:12} {k[1]:4} passes={tot[k + ('passes',)]} bad_passes={tot[k + ('bad',)]} case_flips={tot[k + ('case',)]} other={tot[k + ('other',)]}")
