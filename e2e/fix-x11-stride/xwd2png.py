"""xwd2png.py IN.xwd OUT.png: convert an xwd dump of a TrueColor screen (16 or 32 bits per pixel) to an RGB PNG.
Channels narrower than 8 bits are expanded by bit replication (the formula of libyuv RGB565ToARGB).
Prints the dump's format."""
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
assert bpp in (16, 32), "unsupported dump"
B = bpp // 8


def chan(mask):
    shift = (mask & -mask).bit_length() - 1
    bits = bin(mask).count("1")
    return shift, bits


chans = [chan(m) for m in (rm, gm, bm)]


def expand(v, bits):
    out, n = 0, 0
    while n < 8:
        out = (out << bits) | v
        n += bits
    return out >> (n - 8)


out = Image.new("RGB", (w, h))
px = out.load()
for y in range(h):
    row = d[off + y * bpl: off + y * bpl + B * w]
    for x in range(w):
        p = int.from_bytes(row[B * x: B * x + B], "little" if le else "big")
        px[x, y] = tuple(expand((p >> s) & ((1 << n) - 1), n) for s, n in chans)
out.save(sys.argv[2])
