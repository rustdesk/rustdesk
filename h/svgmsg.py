"""One MultiClipboards message: a compressed SVG of SIZE bytes followed by compressed text of SIZE
bytes. Writes the SVG to argv[2] and prints the host's RSS before and after."""
import json
import os
import sys
import time

import zstandard

sys.path.insert(0, "/h")
from rdproto import Conn, frame, login, mem, pb  # noqa: E402

PID, OUT = int(sys.argv[1]), sys.argv[2]
SIZE = int(os.environ.get("SIZE", str(100 << 20)))
head, tail = b'<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><!--', b'--><rect width="10" height="10"/></svg>'
svg = head + b"A" * (SIZE - len(head) - len(tail)) + tail
open(OUT, "wb").write(svg)
z = zstandard.ZstdCompressor(level=3, write_content_size=True)
clips = [pb.Clipboard(compress=True, content=z.compress(svg), format=pb.ImageSvg),
         pb.Clipboard(compress=True, content=z.compress(b"B" * SIZE), format=pb.Text)]
del svg
wire = frame(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=clips)).SerializeToString())
conn = Conn()
lr = login(conn, "Linux")
assert lr.WhichOneof("union") != "error", lr.error
time.sleep(3)
base = mem(PID)
conn.send_raw(wire)
time.sleep(10)
after = mem(PID)
print(json.dumps({"entry_MiB": SIZE >> 20, "base_rss": round(base["VmRSS"], 1),
                  "hwm_delta": round(after["VmHWM"] - base["VmRSS"], 1),
                  "rss_after_10s": round(after["VmRSS"], 1)}), flush=True)
