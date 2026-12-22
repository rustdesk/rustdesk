"""L4: send MSGS MultiClipboards messages back to back, each with ENTRIES compressed clipboards that
decompress to SIZE bytes, and sample the host's RSS every 5 ms. FMT=rgba-bad uses ImageRgba with
dimensions that do not match, so the data is dropped right after decompression (isolates the
decompression); FMT=text goes on to set the host clipboard."""
import json
import os
import sys
import threading
import time

import zstandard

sys.path.insert(0, "/h")
from rdproto import Conn, frame, login, mem, pb  # noqa: E402

PID, MSGS, ENTRIES, FMT = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
SIZE = int(os.environ.get("SIZE", str(200 << 20)))
raw = (b"\0" if FMT == "rgba-bad" else b"A") * SIZE
comp = zstandard.ZstdCompressor(level=3).compress(raw)
del raw
if FMT == "rgba-bad":
    clip = pb.Clipboard(compress=True, content=comp, format=pb.ImageRgba, width=16, height=16)
else:
    clip = pb.Clipboard(compress=True, content=comp, format=pb.Text)
wire = frame(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[clip] * ENTRIES)).SerializeToString()) * MSGS

conn = Conn()
lr = login(conn, "Linux")
assert lr.WhichOneof("union") != "error", lr.error
time.sleep(3)
base = mem(PID)
samples = []
stop = threading.Event()


def sampler():
    while not stop.is_set():
        try:
            samples.append((time.time(), mem(PID)["VmRSS"]))
        except FileNotFoundError:
            break
        time.sleep(0.005)


th = threading.Thread(target=sampler)
th.start()
t0 = time.time()
conn.send_raw(wire)
time.sleep(15)
stop.set()
th.join()
after = mem(PID)
peak_t, peak = max(samples, key=lambda s: s[1])
over = [s for s in samples if s[1] > base["VmRSS"] + 50]
print(json.dumps({
    "msgs": MSGS, "entries": ENTRIES, "fmt": FMT, "decompressed_per_entry_MiB": SIZE >> 20,
    "compressed_per_entry_B": len(comp), "wire_B": len(wire),
    "base_rss": round(base["VmRSS"], 1), "base_hwm": round(base["VmHWM"], 1),
    "peak_sampled_rss": round(peak, 1), "peak_at_s": round(peak_t - t0, 3),
    "hwm_after": round(after["VmHWM"], 1), "rss_after_15s": round(after["VmRSS"], 1),
    "hwm_delta": round(after["VmHWM"] - base["VmRSS"], 1),
    "above_base+50MiB_window_s": [round(over[0][0] - t0, 3), round(over[-1][0] - t0, 3)] if over else None,
    "samples": len(samples)}), flush=True)
