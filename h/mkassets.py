"""Write the legitimate test content: an opaque 7680x4320 image (gradients plus a noise block, so
its PNG is not trivially small) and rich text (plain text + the same text as HTML)."""
import hashlib
import sys

from PIL import Image

out = sys.argv[1]
W, H = 7680, 4320
r = Image.linear_gradient("L").rotate(90).resize((W, H))
g = Image.linear_gradient("L").resize((W, H))
b = Image.new("L", (W, H), 96)
b.paste(Image.effect_noise((1920, 1080), 64), (2880, 1620))
img = Image.merge("RGBA", (r, g, b, Image.new("L", (W, H), 255)))
img.save(f"{out}/img8k.png", compress_level=6)
print("img8k rgba sha256", hashlib.sha256(img.tobytes()).hexdigest())
lines = [f"Zeile {i}: grüße, 你好, café — item {i * 7 % 1000}" for i in range(3000)]
open(f"{out}/rich.txt", "w", encoding="utf-8").write("\n".join(lines))
html = "<html><body><h1>Report</h1><table>" + "".join(
    f"<tr><td><b>{i}</b></td><td style=\"color:#{i % 4096:03x}\">{line}</td></tr>"
    for i, line in enumerate(lines)) + "</table></body></html>"
open(f"{out}/rich.html", "w", encoding="utf-8").write(html)
