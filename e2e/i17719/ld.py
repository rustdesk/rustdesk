# In the VM: "mark" remembers the size of every RustDesk log file; "show [a|b|c]" prints the lines
# added since, optionally only those containing one of the |-separated substrings.
import glob, json, os, sys
roots = ['/root/.local/share/logs/RustDesk', '/home/alice/.local/share/logs/RustDesk']
state = '/root/e2e/ld.json'
def files():
    return sorted(p for r in roots for p in glob.glob(r + '/**/*.log', recursive=True))
if sys.argv[1] == 'mark':
    json.dump({p: os.path.getsize(p) for p in files()}, open(state, 'w'))
    sys.exit(0)
m = json.load(open(state)) if os.path.exists(state) else {}
keys = sys.argv[2].split('|') if len(sys.argv) > 2 else None
for p in files():
    off = m.get(p, 0)
    if os.path.getsize(p) < off:
        off = 0
    with open(p, 'rb') as f:
        f.seek(off)
        lines = f.read().decode('utf-8', 'replace').splitlines()
    lines = [l for l in lines if keys is None or any(k in l for k in keys)]
    if lines:
        print('## ' + p)
        print('\n'.join(lines))
