"""Print the `run:` block of the named step of a workflow file, dedented, exactly as committed."""
import sys

path, name = sys.argv[1], sys.argv[2]
lines = open(path, encoding="utf-8").read().splitlines()
start = next(i for i, l in enumerate(lines) if l.strip() == f"- name: {name}")
step_indent = len(lines[start]) - len(lines[start].lstrip())
run_at = None
for i in range(start + 1, len(lines)):
    l = lines[i]
    ind = len(l) - len(l.lstrip())
    if l.strip() and ind <= step_indent:
        break
    if l.strip().startswith("if:"):
        print(f"# {l.strip()}", file=sys.stderr)
    if l.strip() == "run: |":
        run_at = i
        break
if run_at is None:
    sys.exit("no run block")
key_indent = len(lines[run_at]) - len(lines[run_at].lstrip())
body = []
for l in lines[run_at + 1:]:
    if l.strip() and len(l) - len(l.lstrip()) <= key_indent:
        break
    body.append(l)
while body and not body[-1].strip():
    body.pop()
block_indent = min(len(l) - len(l.lstrip()) for l in body if l.strip())
print("\n".join(l[block_indent:] for l in body))
