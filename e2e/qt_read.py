import struct
import sys

from PySide6.QtGui import QGuiApplication, QImage

app = QGuiApplication(sys.argv)
img = QGuiApplication.clipboard().image()
if img.isNull():
    print("qt6: NULL")
    sys.exit()
src = img.format()
img = img.convertToFormat(QImage.Format_RGBA8888)
w, h, bpl = img.width(), img.height(), img.bytesPerLine()
bits = bytes(img.constBits())
with open(sys.argv[1], "wb") as f:
    f.write(b"RGBA" + struct.pack("<II", w, h))
    for y in range(h):
        f.write(bits[y * bpl:y * bpl + w * 4])
print(f"qt6: {w}x{h} source format {src}")
