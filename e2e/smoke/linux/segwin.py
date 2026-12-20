# segwin.py <steps.log> <mon.log> [regex]: per "== " scenario: Windows peer key sequence, foreground changes, keys down at the end.
import sys, re
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
names = {0x5B:'LWin',0x5C:'RWin',0xA2:'LCtrl',0xA3:'RCtrl',0xA0:'LShift',0xA1:'RShift',0xA4:'LAlt',0xA5:'RAlt',0x1B:'Esc',0x0D:'Ret',0x20:'Sp',0xFF:'FF',0x08:'BS'}
def nm(v):
    if v in names: return names[v]
    if 0x30 <= v <= 0x5A: return chr(v)
    return '0x%02X' % v
steps = [l.rstrip('\n') for l in open(sys.argv[1]) if len(l) > 12 and l[2] == ':']
ev = []
for l in open(sys.argv[2]):
    m = re.match(r'(\S+) key vk=0x(\w+) sc=0x(\w+) (down|up)', l)
    if m: ev.append((t(m.group(1)), 'k', nm(int(m.group(2), 16)), m.group(4) == 'down'))
    elif ' fg ' in l:
        f = l.split(' fg ', 1)[1]; ev.append((t(l.split()[0]), 'f', f[:30], None))
filt = sys.argv[3] if len(sys.argv) > 3 else ''
marks = [(t(l[:12]), l[13:]) for l in steps if l[13:].startswith('== ')]
down = set(); j = 0
for i, (x0, lab) in enumerate(marks):
    x1 = marks[i + 1][0] if i + 1 < len(marks) else 1e9
    while j < len(ev) and ev[j][0] < x0:
        if ev[j][1] == 'k': (down.add if ev[j][3] else down.discard)(ev[j][2])
        j += 1
    seq = []; fgs = []
    while j < len(ev) and ev[j][0] < x1:
        e = ev[j]
        if e[1] == 'k':
            (down.add if e[3] else down.discard)(e[2]); seq.append(e[2] + ('↓' if e[3] else '↑'))
        else:
            fgs.append(e[2].split(' ')[0]); seq.append('[' + e[2].split(' ')[0] + ']')
        j += 1
    if filt and not re.search(filt, lab): continue
    print(f"{lab[3:75]:75} end_down={sorted(down) or '-'}")
    print('    ' + ' '.join(seq)[:400])
