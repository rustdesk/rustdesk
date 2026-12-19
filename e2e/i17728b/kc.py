# Raw XTest key events by keycode: kc.py 133:d 10:t 133:u s:0.4
import ctypes, sys, time
x = ctypes.CDLL('libX11.so.6'); t = ctypes.CDLL('libXtst.so.6')
x.XOpenDisplay.restype = ctypes.c_void_p; x.XOpenDisplay.argtypes = [ctypes.c_char_p]
x.XSync.argtypes = [ctypes.c_void_p, ctypes.c_int]
t.XTestFakeKeyEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]
d = x.XOpenDisplay(None)
for a in sys.argv[1:]:
    code, op = a.split(':')
    if code == 's':
        time.sleep(float(op)); continue
    c = int(code)
    if op in ('d', 't'):
        t.XTestFakeKeyEvent(d, c, 1, 0); x.XSync(d, 0)
    if op == 't':
        time.sleep(0.04)
    if op in ('u', 't'):
        t.XTestFakeKeyEvent(d, c, 0, 0); x.XSync(d, 0)
