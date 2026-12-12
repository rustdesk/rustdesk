"""Runs the #17567 cases against the installed RustDesk and checks what the controller is told.

Each case is one session that turns privacy mode 2 on, then off. Activation runs on the
connection's 1 s timer; at 1 fps the capture loop checks a pending refresh (set by the peer info
of the plugged-in virtual display) once a second, at a phase set by the login time. Delaying the
login by 0..950 ms sweeps that check across the activation, so some cases land it while
activation holds the privacy lock.
usage: drive.py <pr|base> <out dir>
"""
import json
import os
import subprocess
import sys

import disp

HERE = os.path.dirname(os.path.abspath(__file__))
VIRTUAL = "1920x1080"
CASES = ([("warmup", 0, 0)] + [(f"fps1-d{d:03d}", 1, d) for d in range(0, 1000, 50)]
         + [(f"fps30-{i}", 0, 0) for i in range(1, 3)])


def run_case(name, fps, delay, out_dir):
    p = subprocess.run([sys.executable, os.path.join(HERE, "probe.py"), name, out_dir, str(fps),
                        str(delay)],
                       capture_output=True, text=True, timeout=600)
    print(p.stderr, file=sys.stderr)
    line = [l for l in p.stdout.splitlines() if l.startswith("{")][-1]
    with open(os.path.join(out_dir, f"{name}.json"), "w") as f:
        f.write(line)
    print(f"--- case {name}\n{line}", flush=True)
    return json.loads(line)


def switched(events, size):
    return [e for e in events or [] if e.get("display") == 0 and e.get("switch_display", "").startswith(size + "@")]


def last_told(events):
    told = None
    for e in events or []:
        if e.get("display") == 0 and "switch_display" in e:
            told = e["switch_display"].split("@")[0]
        elif e.get("peer_info"):
            told = e["peer_info"][0].split("@")[0]
    return told


def main():
    variant, out_dir = sys.argv[1:3]
    os.makedirs(out_dir, exist_ok=True)
    checks = []

    def check(ok, what):
        checks.append((bool(ok), what))
        print(f"{'PASS' if ok else 'FAIL'} {what}", flush=True)

    start = disp.state()
    print("host at start:", json.dumps(start), flush=True)
    phys = next(d for d in start if d.get("primary") and not d.get("amyuni"))["mode"]
    print("physical mode:", phys, flush=True)

    for name, fps, delay in CASES:
        r = run_case(name, fps, delay, out_dir)
        on = r.get("privacy_on")
        ok_on = isinstance(on, list) and any(p["state"] == "PrvOnSucceeded" for p in on)
        check(ok_on, f"{name}: privacy mode 2 turned on ({on})")
        if not ok_on:
            continue
        ev_on = r.get("events_on")
        check(r.get("frame_on") == VIRTUAL, f"{name}: controller frame {r.get('frame_on')}, expected {VIRTUAL}")
        check(switched(ev_on, VIRTUAL),
              f"{name}: SwitchDisplay {VIRTUAL} for display 0 after turning on (events {ev_on})")
        print(f"INFO {name}: last display-0 size told after on: {last_told(ev_on)}", flush=True)
        off = r.get("privacy_off")
        ok_off = isinstance(off, list) and any(p["state"] == "PrvOffSucceeded" for p in off)
        check(ok_off, f"{name}: privacy mode 2 turned off ({off})")
        if not ok_off:
            continue
        ev_off = r.get("events_off")
        check(r.get("frame_off") == phys, f"{name}: controller frame after off {r.get('frame_off')}, expected {phys}")
        check(switched(ev_off, phys),
              f"{name}: SwitchDisplay {phys} for display 0 after turning off (events {ev_off})")

    failed = [w for ok, w in checks if not ok]
    print(f"\n==== {variant}: {len(checks) - len(failed)}/{len(checks)} checks passed", flush=True)
    for w in failed:
        print("FAILED:", w)
    with open(os.path.join(out_dir, "summary.json"), "w") as f:
        json.dump({"variant": variant, "checks": checks, "physical": phys}, f)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
