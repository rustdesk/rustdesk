"""Write an opaque 7680x4320 image whose upper FRACTION is random pixels (the rest a gradient), so
its PNG weighs about FRACTION of its RGBA: a photo-like 8K copy, sent as RGBA + PNG in one message."""
import os
import sys

from PIL import Image

W, H = 7680, 4320
frac = float(sys.argv[2]) if len(sys.argv) > 2 else 1.0
img = Image.linear_gradient("L").resize((W, H)).convert("RGB")
nh = int(H * frac)
img.paste(Image.frombytes("RGB", (W, nh), os.urandom(W * nh * 3)), (0, 0))
img.putalpha(255)
img.save(sys.argv[1], compress_level=1)
