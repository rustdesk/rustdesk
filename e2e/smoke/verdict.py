"""Smoke verdict for every summary-*.json in a directory. Prints one line per case and exits 1 if
any case misses its expectation."""
import json
import os
import sys

# check -> expected LCtrl state (True = DOWN)
COMMON = {"baseline": False, "control_down": True, "control_up": False, "held": True,
          "after_disconnect": False, "after_disconnect_20s": False}
EXPECT = {
    "default": {"after_revoke": False},
    "cursor": {"after_revoke": False},
    "second": {"after_revoke": False},
    "drop": {"after_drop": False},
    "dropsecond": {"after_drop": False},
    "dropidle": {"after_drop": True, "after_drop_20s": True, "after_holder_up": False},
    # #17702 known limit 1: B's held key is released when A, which typed, drops.
    "dropother": {"after_drop": False, "after_holder_up": False},
}

d = sys.argv[1]
bad = 0
rows = []
for f in sorted(os.listdir(d)):
    if not (f.startswith("summary-") and f.endswith(".json")):
        continue
    s = json.load(open(os.path.join(d, f)))
    c, case = s["checks"], s["case"]
    want = dict(COMMON, **EXPECT.get(case, {}))
    miss = []
    for k, v in want.items():
        if k not in c:
            miss.append(f"{k} missing")
        elif c[k]["lctrl_down"] != v:
            miss.append(f"{k} {'DOWN' if c[k]['lctrl_down'] else 'up'}")
    t = s.get("typing") or {}
    if not t.get("ok"):
        miss.append(f"typing {t.get('seen')} left {t.get('still_down')}")
    drop_t = c.get("after_drop", c.get("after_revoke", {})).get("t")
    rel = c.get("released_after_s")
    ok = not miss
    bad += not ok
    line = (f"{f[8:-5]:28} {'PASS' if ok else 'FAIL'}  typing={'ok' if t.get('ok') else 'BAD'}"
            f"  key-check@{drop_t}s" + (f"  released_after_s={rel}" if rel is not None else "")
            + (f"  misses: {'; '.join(miss)}" if miss else ""))
    rows.append(line)
    print(line)
summary = os.environ.get("GITHUB_STEP_SUMMARY")
if summary:
    with open(summary, "a") as fh:
        fh.write("```\n" + "\n".join(rows) + "\n```\n")
sys.exit(1 if bad or not rows else 0)
