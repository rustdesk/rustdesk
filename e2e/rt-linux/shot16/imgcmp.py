"""imgcmp.py REF.png GOT.png: compare a screenshot with the reference, pixel by pixel (RGB), and report alpha."""
import sys
from PIL import Image, ImageChops

ref = Image.open(sys.argv[1]).convert("RGB")
raw = Image.open(sys.argv[2])
got = raw.convert("RGB")
res = {"ref_size": ref.size, "got_size": got.size, "got_mode": raw.mode}
if raw.mode == "RGBA":
    res["alpha_min_max"] = raw.getchannel("A").getextrema()
if ref.size == got.size:
    diff = ImageChops.difference(ref, got)
    res["pixels"] = ref.size[0] * ref.size[1]
    res["pixels_differing"] = sum(1 for p in diff.getdata() if p != (0, 0, 0))
    res["max_channel_diff"] = max(e[1] for e in diff.getextrema())
w, h = got.size
res["bar_centres"] = [got.getpixel((int((i + 0.5) * w / 8), h // 4)) for i in range(8)]
res["grey_ramp_mid"] = got.getpixel((w // 2, h * 55 // 100 + 5))
print(res)
