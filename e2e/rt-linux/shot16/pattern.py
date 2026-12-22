"""pattern.py W H LABEL OUT: test pattern. Top 55%: 8 colour bars whose colours are exact in RGB565
(white yellow cyan green magenta red blue black); then grey, red, green and blue ramps; label bottom left."""
import sys
from PIL import Image, ImageDraw

w, h, label, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4]
bars = [(255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0), (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0)]
img = Image.new("RGB", (w, h))
px = img.load()
top = h * 55 // 100
ramp_h = (h - top) // 5
for y in range(h):
    for x in range(w):
        if y < top:
            px[x, y] = bars[x * 8 // w]
        else:
            v = x * 255 // (w - 1)
            r = (y - top) // ramp_h
            px[x, y] = [(v, v, v), (v, 0, 0), (0, v, 0), (0, 0, v), (40, 40, 40)][min(r, 4)]
ImageDraw.Draw(img).text((10, h - 20), f"{label} {w}x{h} depth16", fill=(255, 255, 255))
img.save(out)
