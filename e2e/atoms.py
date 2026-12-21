"""Validates the two ways of counting registered clipboard formats, before RustDesk runs.

  python atoms.py validate          drift with nothing happening, then K local registrations
  python atoms.py check FILE        are the names listed in FILE (JSON list) still registered?
"""
import json
import sys
import time
import uuid

import wclip


def measure(action):
    before = wclip.snapshot()
    p0 = wclip.probe()
    action()
    p1 = wclip.probe()
    after = wclip.snapshot()
    new = {i: n for i, n in after.items() if i not in before}
    return {
        "probe_delta": p1 - p0 - 1,
        "enum_new": len(new),
        "enum_new_without_probes": sum(1 for n in new.values() if not wclip.is_probe(n)),
        "new_names": new,
        "in_use_after": len(after),
        "free_after": wclip.LAST - wclip.FIRST + 1 - len(after),
    }


def validate():
    res = measure(lambda: time.sleep(10))
    print(f"validate-drift-10s: probe_delta={res['probe_delta']} enum_new_without_probes="
          f"{res['enum_new_without_probes']} in_use={res['in_use_after']} free={res['free_after']} "
          f"others={sorted(n for n in res['new_names'].values() if not wclip.is_probe(n))[:10]}", flush=True)
    for k in (50, 200):
        names = [f"r17407val-{uuid.uuid4().hex[:8]}-{i:03d}" for i in range(k)]
        ids = []
        res = measure(lambda: ids.extend(wclip.RegisterClipboardFormatW(n) for n in names))
        ours = sum(1 for n in res["new_names"].values() if n in set(names))
        contiguous = max(ids) - min(ids) + 1 == k
        print(f"validate-register-{k}: expected={k} probe_delta={res['probe_delta']} "
              f"enum_new_without_probes={res['enum_new_without_probes']} ours_seen={ours} "
              f"ids_contiguous={contiguous} id_range={min(ids):#x}-{max(ids):#x}", flush=True)
        again = []
        res = measure(lambda: again.extend(wclip.RegisterClipboardFormatW(n) for n in names))
        print(f"validate-reregister-same-{k}: expected=0 probe_delta={res['probe_delta']} "
              f"enum_new_without_probes={res['enum_new_without_probes']} same_ids={again == ids}", flush=True)


def check(path):
    with open(path) as f:
        names = set(json.load(f))
    snap = wclip.snapshot()
    present = sum(1 for n in snap.values() if n in names)
    print(f"persist-check: {present}/{len(names)} names still registered in session {wclip.my_session()}; "
          f"in_use={len(snap)} free={wclip.LAST - wclip.FIRST + 1 - len(snap)}", flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "validate":
        validate()
    else:
        check(sys.argv[2])
