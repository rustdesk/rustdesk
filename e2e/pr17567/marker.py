"""Full-screen marker on the host's primary display: white, a red square centred at 75%/75% and a
blue one at 25%/25% of the display, so the controller can find them in its picture of the host.
usage: marker.py <x> <y> <width> <height>
"""
import ctypes
import sys
import tkinter as tk

ctypes.windll.user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
x, y, w, h = (int(v) for v in sys.argv[1:5])
SIDE = 160
root = tk.Tk()
root.overrideredirect(True)
root.geometry(f"{w}x{h}+{x}+{y}")
root.attributes("-topmost", True)
c = tk.Canvas(root, width=w, height=h, bg="white", highlightthickness=0)
c.pack()
for fx, fy, colour in ((0.75, 0.75, "#ff0000"), (0.25, 0.25, "#0000ff")):
    cx, cy = int(w * fx), int(h * fy)
    c.create_rectangle(cx - SIDE // 2, cy - SIDE // 2, cx + SIDE // 2, cy + SIDE // 2, fill=colour, outline=colour)
root.mainloop()
