"""Sample VmRSS of a pid every 20 ms for N seconds; print baseline, peak and final RSS in MiB."""
import json
import sys
import time

pid, secs = int(sys.argv[1]), float(sys.argv[2])


def rss():
    with open(f"/proc/{pid}/status") as f:
        for line in f:
            if line.startswith("VmRSS:"):
                return int(line.split()[1]) / 1024
    return 0.0


base = rss()
peak = base
end = time.time() + secs
while time.time() < end:
    peak = max(peak, rss())
    time.sleep(0.02)
print(json.dumps({"pid_rss_base": round(base, 1), "peak": round(peak, 1), "final": round(rss(), 1),
                  "peak_delta": round(peak - base, 1)}), flush=True)
