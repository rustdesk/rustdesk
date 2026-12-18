source $HOME/w/src/e2e/stuckkeys/wl/common.sh
python3 - $W/out > $W/out/results.md <<'PY'
import json, os, sys
d = sys.argv[1]
order = ["baseline", "control_down", "control_up", "held", "after_revoke", "after_up_while_revoked", "after_restore",
         "after_restore_20s", "after_drop", "after_drop_20s", "after_close", "after_close_10s", "after_long_wait",
         "after_disconnect", "after_disconnect_20s"]
print("| run | " + " | ".join(order) + " | released after |")
print("|" + "---|" * (len(order) + 2))
for f in sorted(os.listdir(d)):
    if not f.endswith(".json") or f.startswith("summary"):
        continue
    c = json.load(open(os.path.join(d, f))).get("checks", {})
    cells = [("DOWN" if c[k]["lctrl_down"] else "up") if k in c else "" for k in order]
    print(f"| {f[:-5]} | " + " | ".join(cells) + f" | {c.get('released_after_s', '')} |")
PY
cat $W/out/results.md
