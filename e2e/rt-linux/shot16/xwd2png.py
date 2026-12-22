"""xwd2png.py IN.xwd OUT.png: convert an xwd dump of a 16-bit TrueColor screen to RGB PNG, expanding each
5/6/5-bit channel by bit replication (the formula of libyuv RGB565ToARGB). Prints the dump's format."""
import struct
import sys
from PIL import Image

d = open(sys.argv[1], "rb").read()
f = struct.unpack(">25I", d[:100])
(hsize, ver, fmt, depth, w, h, xoff, border, bunit, bbo, bpad, bpp, bpl, vclass, rm, gm, bm, bprgb, cmapent, ncolors) = f[:20]
off = hsize + ncolors * 12
le = border == 0
print(f"xwd: {w}x{h} depth={depth} bits_per_pixel={bpp} bytes_per_line={bpl} masks={rm:#x}/{gm:#x}/{bm:#x} "
      f"byte_order={'LSB' if le else 'MSB'} visual_class={vclass}")
assert depth == 16 and bpp == 16, "not a 16-bit dump"
out = Image.new("RGB", (w, h))
px = out.load()
for y in range(h):
    row = d[off + y * bpl: off + y * bpl + 2 * w]
    for x in range(w):
        p = int.from_bytes(row[2 * x: 2 * x + 2], "little" if le else "big")
        r, g, b = p >> 11, (p >> 5) & 0x3F, p & 0x1F
        px[x, y] = ((r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2))
out.save(sys.argv[2])
