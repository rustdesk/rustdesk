import sys, re
steps, mon, lo, hi = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
def t(s):
    h, m, x = s.split(':'); return int(h)*3600 + int(m)*60 + float(x)
VK = {0x5B:'LWin',0x5C:'RWin',0xA2:'LCtrl',0xA3:'RCtrl',0xA0:'LShift',0xA1:'RShift',0xA4:'LAlt',0xA5:'RAlt',0x1B:'Esc',0x20:'Spc'}
ev=[]
for line in open(mon, encoding='utf-8', errors='replace'):
    p=line.split(None,1)
    if len(p)<2: continue
    try: ts=t(p[0])
    except ValueError: continue
    m=re.match(r'key vk=0x(\S+) sc=\S+ (down|up)', p[1])
    if m:
        v=int(m.group(1),16); k=VK.get(v, chr(v) if 0x30<=v<=0x5A else hex(v))
        ev.append((ts, k+('↓' if m.group(2)=='down' else '↑')))
    elif p[1].startswith('fg '):
        ev.append((ts,'['+p[1][3:].split(' ')[0]+']'))
st=[]
for line in open(steps):
    m=re.match(r'(\S+) (.*)', line.strip())
    if m and t(lo)<=t(m.group(1))<=t(hi): st.append((t(m.group(1)), m.group(2)))
for i,(s,name) in enumerate(st):
    e=st[i+1][0] if i+1<len(st) else t(hi)+3
    seq=[x for ts,x in ev if s-0.3<=ts<e-0.3]
    if seq or '==' in name or 'crossing' in name or 'Super' in name: print(f"  {name[:60]:60} {' '.join(seq)}")
