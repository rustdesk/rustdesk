"""Report-only: a controller holding Left Ctrl drops (drop: alone; dropsecond: an idle second
controller stays connected). Fails only when the control press/release did not reach the host."""
import json
import sys

summary = json.load(open(sys.argv[1]))
host, case = sys.argv[2], summary["case"]
c = summary["checks"]
ok = c["control_down"]["lctrl_down"] and not c["control_up"]["lctrl_down"] and c["held"]["lctrl_down"]
for name in ("baseline", "held", "after_drop", "after_drop_20s", "after_holder_up", "after_long_wait",
             "after_disconnect", "after_disconnect_20s"):
    if name in c:
        print(f"{name:24} t={c[name]['t']:8} LCtrl {'DOWN' if c[name]['lctrl_down'] else 'up'}")
if "released_after_s" in c:
    print(f"released {c['released_after_s']} s after the held down")
print(f"host={host} case={case}: control {'ok' if ok else 'FAILED'}; after drop LCtrl "
      f"{'DOWN' if c.get('after_drop', {}).get('lctrl_down') else 'up'}")
sys.exit(0 if ok else 1)
