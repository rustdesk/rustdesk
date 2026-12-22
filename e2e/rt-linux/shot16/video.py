"""video.py WIN.png: the controller's rendering of the host. Along a row through the colour bars, list the runs of
near-constant colour that are at least 20 px wide, and check that the 8 bars appear in order."""
import sys
from PIL import Image

img = Image.open(sys.argv[1]).convert("RGB")
w, h = img.size
bars = [(255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0), (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0)]
names = ["white", "yellow", "cyan", "green", "magenta", "red", "blue", "black"]


def near(a, b, t=40):
    return all(abs(x - y) <= t for x, y in zip(a, b))


best = None
for y in range(h // 6, h * 3 // 4, 10):
    row = [img.getpixel((x, y)) for x in range(w)]
    seq = []
    for x, p in enumerate(row):
        k = next((i for i, b in enumerate(bars) if near(p, b)), None)
        if seq and seq[-1][0] == k:
            seq[-1][2] = x
        else:
            seq.append([k, x, x])
    runs = [(names[k], a, b) for k, a, b in seq if k is not None and b - a >= 20]
    order = [r[0] for r in runs]
    ok = all(n in order for n in names[:7]) and [n for n in order if n in names[:7]][:7] == names[:7]
    if ok:
        best = (y, runs)
        break
print({"window": (w, h), "bars_in_order": best is not None, "row": best[0] if best else None,
       "runs": best[1] if best else None})
