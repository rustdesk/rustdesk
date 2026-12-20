"""Log every EV_KEY event of the "RustDesk UInput Keyboard" device with its kernel timestamp."""
import fcntl
import glob
import struct
import sys
import time

path = None
for _ in range(100):
    for nf in glob.glob("/sys/class/input/event*/device/name"):
        if open(nf).read().strip() == "RustDesk UInput Keyboard":
            path = "/dev/input/" + nf.split("/")[4]
    if path:
        break
    time.sleep(0.1)
if not path:
    print("no RustDesk UInput Keyboard; devices:", [open(n).read().strip() for n in glob.glob("/sys/class/input/event*/device/name")])
    sys.exit(1)
print("device", path, flush=True)
fmt = "llHHi"
size = struct.calcsize(fmt)
EVIOCGKEY = (2 << 30) | (96 << 16) | (ord("E") << 8) | 0x18
t0 = None
with open(path, "rb", buffering=0) as f:
    while True:
        sec, usec, typ, code, value = struct.unpack(fmt, f.read(size))
        if typ == 1:
            t = sec + usec / 1e6
            t0 = t0 or t
            buf = bytearray(96)
            fcntl.ioctl(f.fileno(), EVIOCGKEY, buf, True)
            held = [c for c in (29, 35, 23, 42) if buf[c // 8] & (1 << (c % 8))]
            print(f"+{t - t0:8.3f}s key {code} {('up', 'down', 'repeat')[value] if value < 3 else value}"
                  f"  EVIOCGKEY now: {held}", flush=True)
