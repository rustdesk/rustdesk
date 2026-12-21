# keyprobe.py <steps.log> <keyprobe.log>: per scenario/mode, dispatch gaps, call durations and completion inversions.
import sys, re, collections, statistics, datetime
def t(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)
marks = [(t(l[:12]), l[13:].strip()) for l in open(sys.argv[1]) if len(l) > 12 and l[2] == ':' and l[13:].startswith('== ')]
ev = []
for l in open(sys.argv[2]):
    p = l.split(None, 5)
    if len(p) < 5: continue
    seq, mode, t0, t1, t2 = int(p[0]), p[1], int(p[2]), int(p[3]), int(p[4])
    d = datetime.datetime.fromtimestamp(t0 / 1e6, datetime.timezone.utc)
    sod = d.hour * 3600 + d.minute * 60 + d.second + d.microsecond / 1e6
    ev.append((seq, mode, t0, t1, t2, sod, p[5].strip() if len(p) > 5 else ''))
ev.sort()
groups = collections.defaultdict(list)
for i, (x0, lab) in enumerate(marks):
    if not lab.startswith('== FT'): continue
    x1 = marks[i + 1][0] if i + 1 < len(marks) else 1e9
    k = re.search(r'\[(\w+)-(\w+)-(\w+)-', lab)
    key = (k.group(1) + '-' + k.group(2), k.group(3))
    groups[key].append([e for e in ev if x0 <= e[5] < x1])
def pct(v, q): v = sorted(v); return v[min(len(v) - 1, int(len(v) * q))] if v else 0
for key in sorted(groups):
    gaps, durs, inv, worst, calls, slow = [], [], 0, [], 0, collections.Counter()
    for es in groups[key]:
        calls += len(es)
        for a, b in zip(es, es[1:]): gaps.append((b[2] - a[2]) / 1000)
        for e in es:
            dur = (e[4] - e[3]) / 1000; durs.append(dur)
            if dur > 5: slow[e[6].split()[0] if e[6] else '?'] += 1
        for i in range(len(es)):
            for j in range(i + 1, len(es)):
                if es[i][4] > es[j][4]:
                    inv += 1
                    worst.append(((es[j][2] - es[i][2]) / 1000, (es[i][4] - es[i][3]) / 1000, es[i][6], es[j][6]))
    print(f"{key[0]:12} {key[1]:4} passes={len(groups[key])} calls={calls} "
          f"gap_ms p10={pct(gaps, .1):.2f} med={statistics.median(gaps) if gaps else 0:.2f} "
          f"dur_ms med={statistics.median(durs) if durs else 0:.2f} p99={pct(durs, .99):.2f} max={max(durs) if durs else 0:.2f} "
          f">5ms={dict(slow)} inversions={inv}")
    for w in sorted(worst, key=lambda w: -w[0])[:4]:
        print(f"    overtaken: dispatched {w[0]:.2f} ms apart, earlier call took {w[1]:.2f} ms  [{w[2]}] then [{w[3]}]")
