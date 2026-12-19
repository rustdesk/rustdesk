import ctypes
x = ctypes.CDLL("libX11.so.6"); x.XOpenDisplay.restype = ctypes.c_void_p; x.XOpenDisplay.argtypes = [ctypes.c_char_p]
x.XQueryKeymap.argtypes = [ctypes.c_void_p, ctypes.c_char * 32]
d = x.XOpenDisplay(None); b = (ctypes.c_char * 32)(); x.XQueryKeymap(d, b)
down = [i * 8 + j for i in range(32) for j in range(8) if b.raw[i] >> j & 1]
print("held:", " ".join({133: "Super_L", 134: "Super_R", 37: "Control_L", 50: "Shift_L", 64: "Alt_L"}.get(k, str(k)) for k in down) or "none")
