"""LCtrl state on the host right after the keyboard permission went off, against what each build
should do. base (master): released only when the cursor service loses its last subscriber
(default case); pr: always released, also when another controller holds it (other case)."""
import json
import sys

EXPECT_DOWN = {
    "base": {"default": False, "cursor": True, "second": True, "other": True},
    "pr": {"default": False, "cursor": False, "second": False, "other": False},
}

summary = json.load(open(sys.argv[1]))
host, case = sys.argv[2], summary["case"]
c = summary["checks"]
ok = c["control_down"]["lctrl_down"] and not c["control_up"]["lctrl_down"] and c["held"]["lctrl_down"]
got = c["after_revoke"]["lctrl_down"]
want = EXPECT_DOWN[host][case]
for name in ("held", "after_revoke", "after_up_while_revoked", "after_restore", "after_restore_20s",
             "after_long_wait", "after_disconnect"):
    if name in c:
        print(f"{name:24} t={c[name]['t']:8} LCtrl {'DOWN' if c[name]['lctrl_down'] else 'up'}")
if "released_after_s" in c:
    print(f"released {c['released_after_s']} s after the held down")
print(f"host={host} case={case}: control {'ok' if ok else 'FAILED'}; after revoke LCtrl "
      f"{'DOWN' if got else 'up'}, expected {'DOWN' if want else 'up'}")
sys.exit(0 if ok and got == want else 1)
