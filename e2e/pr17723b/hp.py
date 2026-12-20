# Run in the VM: hold the root service (SIGSTOP) across the next kernel DRM uevent, give the
# compositor hold_ms to re-probe the connector as DRM master, then resume (SIGCONT, always).
# Real HPD hardware updates the connector before the kernel sends the uevent. virtio-gpu sends
# the uevent first, and only a master's probe updates the connector. Without the hold, the
# service's first look can read the pre-hotplug state, which no real monitor produces.
import datetime, glob, os, select, signal, subprocess, sys, time
hold = float(sys.argv[1]) / 1000
tmo = float(sys.argv[2])
pid = int(subprocess.run(["systemctl", "show", "-p", "MainPID", "--value", "rustdesk"],
                         capture_output=True, text=True).stdout.strip())
def now():
    return datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3]
def st():
    out = []
    for c in sorted(glob.glob("/sys/class/drm/card*-Virtual-*")):
        s = open(c + "/status").read().strip()
        e = open(c + "/enabled").read().strip()
        out.append(f"{os.path.basename(c).split('-', 1)[1]}={s}/{e}")
    return " ".join(out)
p = subprocess.Popen(["udevadm", "monitor", "-k", "-s", "drm"], stdout=subprocess.PIPE, text=True, bufsize=1)
time.sleep(0.3)
os.kill(pid, signal.SIGSTOP)
print(now(), "stopped", flush=True)
try:
    end = time.time() + tmo
    got = None
    while time.time() < end:
        r, _, _ = select.select([p.stdout], [], [], 0.05)
        if r and "KERNEL[" in p.stdout.readline():
            got = now()
            break
    print(got or now(), "uevent" if got else "no-uevent", st(), flush=True)
    if got:
        time.sleep(hold)
finally:
    os.kill(pid, signal.SIGCONT)
print(now(), "resumed", st(), flush=True)
p.kill()
