"""Write the ordinary copies into <dir>, as in refs/e2e/fix-decomp-harness (h/mkassets.py,
h/mknoise.py): plain text; rich text (plain + the same as HTML); a 1280x720 image; the 7680x4320
image of the two-peer test (gradients plus a noise block); and the heaviest 8K copy (random pixels,
so its PNG is about as large as its RGBA)."""
import json
import os
import sys

from PIL import Image

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
lines = [f"Zeile {i}: grüße, 你好, café — item {i * 7 % 1000}" for i in range(3000)]
open(f"{out}/text.txt", "w", encoding="utf-8").write("\n".join(lines[:1000]))
open(f"{out}/rich.txt", "w", encoding="utf-8").write("\n".join(lines))
html = "<html><body><h1>Report</h1><table>" + "".join(
    f"<tr><td><b>{i}</b></td><td style=\"color:#{i % 4096:03x}\">{line}</td></tr>"
    for i, line in enumerate(lines)) + "</table></body></html>"
open(f"{out}/rich.html", "w", encoding="utf-8").write(html)

W, H = 7680, 4320
r = Image.linear_gradient("L").rotate(90).resize((W, H))
g = Image.linear_gradient("L").resize((W, H))
b = Image.new("L", (W, H), 96)
b.paste(Image.effect_noise((1920, 1080), 64), (2880, 1620))
img = Image.merge("RGBA", (r, g, b, Image.new("L", (W, H), 255)))
img.save(f"{out}/img8k.png", compress_level=6)
img.resize((1280, 720)).save(f"{out}/img720.png", compress_level=6)
del img, r, g, b

noise = Image.frombytes("RGB", (W, H), os.urandom(W * H * 3))
noise.putalpha(255)
noise.save(f"{out}/noise8k.png", compress_level=1)
print(json.dumps({f: os.path.getsize(f"{out}/{f}") for f in sorted(os.listdir(out))}))
