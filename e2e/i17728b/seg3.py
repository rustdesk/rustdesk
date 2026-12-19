import sys,re
steps=[l.rstrip('\n') for l in open(sys.argv[1])]
mon=[l.rstrip('\n') for l in open(sys.argv[2])]
filt=sys.argv[3] if len(sys.argv)>3 else ''
def t(s):
    h,m,x=s.split(':'); return int(h)*3600+int(m)*60+float(x)
names={0x5B:'LWin',0x5C:'RWin',0xA2:'LCtrl',0xA3:'RCtrl',0x1B:'Esc',0x41:'A',0x42:'B',0x20:'Sp',0xA0:'LShift',0xA4:'LAlt',0x31:'1',0x53:'S',0x35:'5',0x37:'7',0x30:'0',0x57:'W',0xFF:'FF'}
ev=[]
for l in mon:
    m=re.match(r'(\S+) key vk=0x(\w+) sc=0x(\w+) (down|up)',l)
    if m: ev.append((t(m.group(1)), names.get(int(m.group(2),16),'0x'+m.group(2)), '↓' if m.group(4)=='down' else '↑'))
    elif ' fg ' in l:
        f=l.split(' fg ',1)[1]
        if 'notepad' not in f.lower(): ev.append((t(l.split()[0]),'[fg:'+f[:40]+']',''))
marks=[(t(l.split()[0]), l.split(' ',1)[1]) for l in steps if ' == ' in l]
for i,(ts,label) in enumerate(marks):
    end=marks[i+1][0] if i+1<len(marks) else 1e9
    if filt and not re.search(filt,label): continue
    seq=[a+b for (x,a,b) in ev if ts<=x<end]
    print(label[:75]); print('   ', ' '.join(seq)[:500])
