# Run in the VM: print each kernel DRM uevent with wall-clock time and, right then, the connector
# state (current encoder; 0 = not driven) modetest reads for each Virtual-N output.
import datetime, select, subprocess, sys, time
dur = float(sys.argv[1])
p = subprocess.Popen(["udevadm", "monitor", "-k", "-s", "drm"], stdout=subprocess.PIPE, text=True, bufsize=1)
end = time.time() + dur
while time.time() < end:
    r, _, _ = select.select([p.stdout], [], [], 0.2)
    if not r:
        continue
    line = p.stdout.readline()
    if not line:
        break
    if "KERNEL[" not in line:
        continue
    t = datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3]
    m = subprocess.run(["modetest", "-M", "virtio_gpu", "-c"], capture_output=True, text=True).stdout
    rows = [l.split() for l in m.splitlines() if "Virtual-" in l]
    st = " ".join(f"{x[3]}:{x[2]}:enc{x[1]}" for x in rows if len(x) > 3)
    t2 = datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3]
    print(t, line.split("]", 1)[-1].strip(), "|", st, "| read", t2, flush=True)
p.kill()
