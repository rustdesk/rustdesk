import ctypes, time, datetime, sys
x = ctypes.CDLL("libX11.so.6"); x.XOpenDisplay.restype = ctypes.c_void_p; x.XOpenDisplay.argtypes = [ctypes.c_char_p]
x.XQueryKeymap.argtypes = [ctypes.c_void_p, ctypes.c_char * 32]
names = {64: "Alt_L", 108: "AltGr(108)", 37: "Control_L", 105: "Control_R", 50: "Shift_L", 62: "Shift_R", 133: "Super_L", 134: "Super_R"}
d = x.XOpenDisplay(None); b = (ctypes.c_char * 32)(); last = None
out = open(sys.argv[1], "a", buffering=1)
while True:
    x.XQueryKeymap(d, b)
    down = [i * 8 + j for i in range(32) for j in range(8) if b.raw[i] >> j & 1]
    s = " ".join(names.get(k, str(k)) for k in down) or "none"
    if s != last:
        out.write(datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%S.%f")[:-3] + " held: " + s + "\n"); last = s
    time.sleep(0.02)
