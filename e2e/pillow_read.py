import struct
import sys

from PIL import ImageGrab

im = ImageGrab.grabclipboard()
if im is None or isinstance(im, list):
    print("pillow:", im)
    sys.exit()
mode = im.mode
im = im.convert("RGB")
with open(sys.argv[1], "wb") as f:
    f.write(b"RGB3" + struct.pack("<II", im.width, im.height) + im.tobytes())
print(f"pillow: {im.width}x{im.height} mode {mode} format {getattr(im, 'format', None)}")
