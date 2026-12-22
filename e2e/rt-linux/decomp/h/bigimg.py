"""Ordinary large copy: one MultiClipboards message with an image as ImageRgba and as ImagePng, the
formats a Linux or macOS sender sends together; like the sender, each entry is compressed only when
that makes it smaller. Default 9000x8000 gradient (RGBA 288 MB, over the 256 MiB entry limit);
NOISE=1 fills it with random pixels so the PNG is about as large as the RGBA. Writes the PNG to
argv[2] and prints the host's RSS before and after."""
import json
import os
import sys
import time

import zstandard
from PIL import Image

sys.path.insert(0, "/h")
from rdproto import Conn, frame, login, mem, pb  # noqa: E402

PID, PNG = int(sys.argv[1]), sys.argv[2]
W, H = int(os.environ.get("IMG_W", "9000")), int(os.environ.get("IMG_H", "8000"))
if os.environ.get("NOISE") == "1":
    img = Image.frombytes("RGB", (W, H), os.urandom(W * H * 3))
    img.putalpha(255)
else:
    img = Image.linear_gradient("L").resize((W, H)).convert("RGBA")
img.save(PNG, compress_level=1)
png = open(PNG, "rb").read()
raw = img.tobytes()
del img


def entry(data, fmt):
    z = zstandard.ZstdCompressor(level=3, write_content_size=True).compress(data)
    small = len(z) < len(data)
    return pb.Clipboard(compress=small, content=z if small else data, format=fmt, width=W, height=H)


clips = [entry(raw, pb.ImageRgba), entry(png, pb.ImagePng)]
rgba = clips[0].content
del raw
wire = frame(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=clips)).SerializeToString())
conn = Conn()
lr = login(conn, "Linux")
assert lr.WhichOneof("union") != "error", lr.error
time.sleep(3)
base = mem(PID)
conn.send_raw(wire)
time.sleep(10)
after = mem(PID)
print(json.dumps({"rgba_B": W * H * 4, "rgba_sent_B": len(rgba), "rgba_compressed": clips[0].compress, "png_B": len(png),
                  "base_rss": round(base["VmRSS"], 1), "hwm_delta": round(after["VmHWM"] - base["VmRSS"], 1),
                  "rss_after_10s": round(after["VmRSS"], 1)}), flush=True)
