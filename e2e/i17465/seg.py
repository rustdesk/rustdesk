import sys, re
steps, mon = sys.argv[1], sys.argv[2]
def t(s):
    h, m, x = s.split(':'); return int(h)*3600 + int(m)*60 + float(x)
segs = []
for line in open(steps):
    m = re.match(r'(\S+) == (.*)', line.strip())
    if m: segs.append((t(m.group(1)), m.group(2)))
VK = {0x5B:'LWin',0x5C:'RWin',0xA2:'LCtrl',0xA3:'RCtrl',0x11:'Ctrl',0xA0:'LShift',0xA1:'RShift',0x10:'Shift',
      0xA4:'LAlt',0xA5:'RAlt',0x12:'Alt',0x1B:'Esc',0x14:'Caps',0x25:'Left',0x27:'Right',0x0D:'Enter',0x20:'Spc',0x73:'F4'}
ev = []
for line in open(mon, encoding='utf-8', errors='replace'):
    p = line.split(None, 1)
    if len(p) < 2 or ':' not in p[0]: continue
    try: ts = t(p[0])
    except ValueError: continue
    body = p[1].strip()
    m = re.match(r'key vk=0x(\S+) sc=\S+ (down|up)( injected)?', body)
    if m:
        v = int(m.group(1), 16)
        k = VK.get(v, chr(v) if 0x30 <= v <= 0x5A else hex(v))
        ev.append((ts, f"{k}{'↓' if m.group(2)=='down' else '↑'}"))
    elif body.startswith('fg '):
        f = body[3:]
        name = f.split(' ')[0]
        caps = re.search(r'caps=(\d)', f)
        ev.append((ts, f"[{name}{' caps' if caps and caps.group(1)=='1' else ''}]"))
for i, (st, name) in enumerate(segs):
    end = segs[i+1][0] if i + 1 < len(segs) else 1e12
    seq = [e for ts, e in ev if st - 0.5 <= ts < end - 0.5]
    start = any(('SearchApp' in e or 'StartMenu' in e or 'SearchHost' in e) for e in seq)
    print(f"{'START ' if start else ''}{name}: {' '.join(seq)}")
