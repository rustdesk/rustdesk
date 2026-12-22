"""Compare the pixels of two images (decoded to RGBA)."""
import hashlib
import sys

from PIL import Image

a, b = (Image.open(p).convert("RGBA") for p in sys.argv[1:3])
ha, hb = (hashlib.sha256(i.tobytes()).hexdigest() for i in (a, b))
print("size", a.size, b.size, "pixels_equal", a.size == b.size and ha == hb)
