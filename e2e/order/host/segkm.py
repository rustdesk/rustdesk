# segkm.py <steps.log> <keymon.txt> <session-regex>: controller LL-hook key sequence per "== " scenario of one session.
import sys, re
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
names = {0xA0:'LShift',0xA1:'RShift',0xA2:'LCtrl',0xA3:'RCtrl',0xA4:'LAlt',0xA5:'RAlt',0x10:'Shift',0x11:'Ctrl',0x12:'Alt',0x1B:'Esc',0x0D:'Ret',0x27:'Right',0xE5:'PROCESSKEY',0xE7:'PACKET'}
nm = lambda v: names.get(v, chr(v) if 0x30 <= v <= 0x5A else '0x%02X' % v)
steps = [(t(l[:12]), l[13:].rstrip('\n')) for l in open(sys.argv[1], errors='replace') if len(l) > 12 and l[2] == ':']
sess = sys.argv[3]
start = [(x, int(s.split()[-1])) for x, s in steps if s.startswith('keymon start tick')]
idx = [i for i, (x, s) in enumerate(steps) if s.startswith('session [') and re.search(sess, s)]
if not idx: sys.exit('no session')
i0 = idx[0]
st = [p for p in start if p[0] > steps[i0][0]][0]
ev = []
for l in open(sys.argv[2], errors='replace'):
    p = l.split()
    if len(p) < 6: continue
    x = st[0] + (int(p[0]) - st[1]) / 1000.0
    vk, sc, fl, extra = int(p[1], 16), int(p[2], 16), int(p[3], 16), p[4]
    tag = nm(vk) + ('↓' if p[5] == 'down' else '↑') + ('*' if fl & 0x10 else '') + ('e' if fl & 1 else '')
    ev.append((x, tag))
nexts = [x for x, s in steps if s.startswith('session [') and x > steps[i0][0]]
end = nexts[0] if nexts else 1e9
marks = [(x, s) for x, s in steps if s.startswith('== ') and steps[i0][0] < x < end]
ime = [(x, s) for x, s in steps if s.startswith('ime ')]
for k, (x0, lab) in enumerate(marks):
    x1 = marks[k + 1][0] if k + 1 < len(marks) else end
    seq = [tg for x, tg in ev if x0 <= x < x1]
    im = [s.split(' fg=')[0][4:] + ':' + s.split('conv=')[-1] for x, s in ime if x0 <= x < x1]
    print(f"{lab[3:80]}\n    hook: {' '.join(seq)}\n    ime: {' | '.join(im)}")
