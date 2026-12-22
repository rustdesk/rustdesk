"""L4 budget case on macOS, sizes as in refs/e2e/fix-decomp-harness h/clipflood.py: MSGS
MultiClipboards messages back to back, each with ENTRIES text entries that each decompress to
200 MiB. The receiver's memory is sampled every 5 ms, and the general pasteboard is read before and
after to see whether the message was written.

  clipflood.py host <server pid> <msgs> <entries>   a protocol controller sends to `RustDesk --server`
  clipflood.py ctl <pid file> <msgs> <entries>      a fake host on 127.0.0.1:21128 sends to a real
                                                    controller (`RustDesk --connect`), whose pid the
                                                    job writes to <pid file> after launching it
"""
import hashlib
import json
import os
import sys
import time

import zstandard

from rd import Conn, FakeHost, Sampler, frame, login, mem, pb, pb_find, pb_list, r1

SIDE, WHO, MSGS, ENTRIES = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
SIZE = 200 << 20
comp = zstandard.ZstdCompressor(level=3).compress(b"A" * SIZE)
clip = pb.Clipboard(compress=True, content=comp, format=pb.Text)
wire = frame(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[clip] * ENTRIES)).SerializeToString()) * MSGS

if SIDE == "host":
    pid = int(WHO)
    conn = Conn.connect("127.0.0.1", 21118)
    lr = login(conn, "Linux")
    assert lr.WhichOneof("union") != "error", lr.error
else:
    fh = FakeHost(21128)
    print("listening", flush=True)
    fh.accept_and_login()
    conn = fh.conn
    for _ in range(100):
        if os.path.exists(WHO) and open(WHO).read().strip():
            break
        time.sleep(0.1)
    pid = int(open(WHO).read().strip())
time.sleep(8)
before = pb_list()
base = mem(pid)
s = Sampler(pid).start()
t0 = time.time()
conn.send_raw(wire)
time.sleep(15)
s.stop()
after = mem(pid)
pba = pb_list()
txt = pb_find(pba, "public.utf8-plain-text")
over = [x for x in s.samples if x[1]["footprint"] > base["footprint"] + 50]
print(json.dumps({
    "side": SIDE, "msgs": MSGS, "entries": ENTRIES, "decompressed_per_entry_MiB": SIZE >> 20,
    "compressed_per_entry_B": len(comp), "wire_B": len(wire), "conn_alive": conn.closed is None,
    "base_rss": r1(base["rss"]), "base_footprint": r1(base["footprint"]), "base_peak_footprint": r1(base["peak_footprint"]),
    "peak_footprint_after": r1(after["peak_footprint"]),
    "peak_footprint_delta": r1(after["peak_footprint"] - base["footprint"]),
    "peak_footprint_rise": r1(after["peak_footprint"] - base["peak_footprint"]),
    "sampled_peak_rss_delta": r1(s.peak("rss") - base["rss"]),
    "sampled_peak_footprint_delta": r1(s.peak("footprint") - base["footprint"]),
    "rss_after_15s_delta": r1(after["rss"] - base["rss"]),
    "footprint_after_15s_delta": r1(after["footprint"] - base["footprint"]),
    "above_base+50MiB_window_s": [round(over[0][0] - t0, 2), round(over[-1][0] - t0, 2)] if over else None,
    "samples": len(s.samples),
    "pasteboard_changed": pba.get("changeCount") != before.get("changeCount"),
    "pasteboard_text_B": txt["size"] if txt else None,
    "pasteboard_text_is_A*200MiB": bool(txt) and txt["sha256"] == hashlib.sha256(b"A" * SIZE).hexdigest(),
}), flush=True)
