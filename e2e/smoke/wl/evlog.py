"""Log every EV_KEY event of the "RustDesk UInput Keyboard" device with its kernel timestamp."""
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
with open(path, "rb") as f:
    while True:
        sec, usec, typ, code, value = struct.unpack(fmt, f.read(size))
        if typ == 1:
            print(f"{sec}.{usec:06d} key {code} {('up', 'down', 'repeat')[value] if value < 3 else value}", flush=True)
