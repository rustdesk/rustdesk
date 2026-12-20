"""Throwaway probe: which reader makes Windows hand out a shifted CF_DIB for a CF_BITMAP clipboard
(PrtSc, or a program that places only an HBITMAP)?

Every reader writes its decoded image to a file; the reference is the original CF_BITMAP read with
GetDIBits. A "shift" of k means the reader's pixels are the reference moved k pixels later in
bottom-up memory order (k=3 is what 12 extra bytes before the pixels look like).

  python exp.py run                 all scenarios
  python exp.py rawv5only           read CF_DIBV5 once in this process (a trigger)
"""
import ctypes
import ctypes.wintypes as wt
import json
import os
import struct
import subprocess
import sys
import time

import numpy as np

u32 = ctypes.WinDLL("user32", use_last_error=True)
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
g32 = ctypes.WinDLL("gdi32", use_last_error=True)
V = ctypes.c_void_p


def sig(f, res, *args):
    f.restype = res
    f.argtypes = list(args)
    return f


OpenClipboard = sig(u32.OpenClipboard, wt.BOOL, V)
CloseClipboard = sig(u32.CloseClipboard, wt.BOOL)
EmptyClipboard = sig(u32.EmptyClipboard, wt.BOOL)
EnumClipboardFormats = sig(u32.EnumClipboardFormats, wt.UINT, wt.UINT)
GetClipboardFormatNameW = sig(u32.GetClipboardFormatNameW, ctypes.c_int, wt.UINT, wt.LPWSTR, ctypes.c_int)
GetClipboardData = sig(u32.GetClipboardData, V, wt.UINT)
SetClipboardData = sig(u32.SetClipboardData, V, wt.UINT, V)
GetClipboardSequenceNumber = sig(u32.GetClipboardSequenceNumber, wt.DWORD)
GetDC = sig(u32.GetDC, V, V)
ReleaseDC = sig(u32.ReleaseDC, ctypes.c_int, V, V)
keybd_event = sig(u32.keybd_event, None, wt.BYTE, wt.BYTE, wt.DWORD, ctypes.c_size_t)
GlobalLock = sig(k32.GlobalLock, V, V)
GlobalUnlock = sig(k32.GlobalUnlock, wt.BOOL, V)
GlobalSize = sig(k32.GlobalSize, ctypes.c_size_t, V)
GlobalAlloc = sig(k32.GlobalAlloc, V, wt.UINT, ctypes.c_size_t)
CreateDIBitmap = sig(g32.CreateDIBitmap, V, V, ctypes.c_char_p, wt.DWORD, ctypes.c_char_p, ctypes.c_char_p, wt.UINT)
GetObjectW = sig(g32.GetObjectW, ctypes.c_int, V, ctypes.c_int, V)
GetDIBits = sig(g32.GetDIBits, ctypes.c_int, V, V, wt.UINT, wt.UINT, V, V, wt.UINT)

CF_BITMAP, CF_DIB, CF_DIBV5 = 2, 8, 17
STD = {1: "CF_TEXT", 2: "CF_BITMAP", 3: "CF_METAFILEPICT", 7: "CF_OEMTEXT", 8: "CF_DIB", 9: "CF_PALETTE",
       13: "CF_UNICODETEXT", 14: "CF_ENHMETAFILE", 16: "CF_LOCALE", 17: "CF_DIBV5"}
MASKS = (0x00FF0000, 0x0000FF00, 0x000000FF)
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "out.bin")
W, H, SEED = 64, 32, 5


def open_cb():
    for _ in range(250):
        if OpenClipboard(None):
            return
        time.sleep(0.02)
    raise RuntimeError("OpenClipboard failed")


def fmt_name(f):
    if f in STD:
        return STD[f]
    buf = ctypes.create_unicode_buffer(256)
    n = GetClipboardFormatNameW(f, buf, 256)
    return f'"{buf.value}"' if n else str(f)


def formats():
    open_cb()
    out, f = [], 0
    while True:
        f = EnumClipboardFormats(f)
        if not f:
            break
        out.append(fmt_name(f))
    CloseClipboard()
    return out


def raw(fmt):
    open_cb()
    s0 = GetClipboardSequenceNumber()
    h = GetClipboardData(fmt)
    data = None
    if h:
        p = GlobalLock(h)
        n = GlobalSize(h)
        data = ctypes.string_at(p, n)
        GlobalUnlock(h)
    s1 = GetClipboardSequenceNumber()
    CloseClipboard()
    return data, (s0, s1)


def color_pattern(w, h, seed):
    y, x = np.mgrid[0:h, 0:w]
    r = (x * 37 + 11 + seed * 7) % 256
    g = (y * 59 + 23 + seed * 13) % 256
    b = ((x + y) * 17 + 101 + seed * 29) % 256
    return np.stack([r, g, b], axis=-1).astype(np.uint8)  # top-down RGB


def info_header(w, h, bpp, comp, size_image, hsize=40):
    return struct.pack("<IiiHHIIiiII", hsize, w, h, 1, bpp, comp, size_image, 0, 0, 0, 0)


def bottom_up_bgra(rgb):
    h, w, _ = rgb.shape
    a = np.full((h, w, 1), 255, np.uint8)
    return np.concatenate([rgb[:, :, ::-1], a], axis=-1)[::-1].tobytes()


def v5_header(w, h, size_image, comp=3):
    b = bytearray(info_header(w, h, 32, comp, size_image, 124))
    b += struct.pack("<IIIII", *MASKS, 0xFF000000, 0x73524742)
    b += bytes(36 + 12)
    b += struct.pack("<IIII", 4, 0, 0, 0)
    assert len(b) == 124
    return bytes(b)


def place_global(fmt, data):
    open_cb()
    EmptyClipboard()
    hg = GlobalAlloc(0x0042, len(data))
    p = GlobalLock(hg)
    ctypes.memmove(p, data, len(data))
    GlobalUnlock(hg)
    ok = SetClipboardData(fmt, hg)
    CloseClipboard()
    return bool(ok)


def place(src):
    rgb = color_pattern(W, H, SEED)
    px = bottom_up_bgra(rgb)
    masks = struct.pack("<III", *MASKS)
    if src == "bitmap":
        bih = info_header(W, H, 32, 0, len(px))
        open_cb()
        EmptyClipboard()
        hdc = GetDC(None)
        hbm = CreateDIBitmap(hdc, bih, 4, px, bih, 0)
        ReleaseDC(None, hdc)
        ok = bool(hbm) and bool(SetClipboardData(CF_BITMAP, hbm))
        CloseClipboard()
        return f"CF_BITMAP {W}x{H} placed={ok}"
    if src == "prtsc":
        s0 = GetClipboardSequenceNumber()
        keybd_event(0x2C, 0, 0, 0)
        keybd_event(0x2C, 0, 2, 0)
        t = time.time()
        while GetClipboardSequenceNumber() == s0 and time.time() - t < 8:
            time.sleep(0.05)
        last, stable = GetClipboardSequenceNumber(), time.time()
        while time.time() - stable < 1.0 and time.time() - t < 12:
            time.sleep(0.05)
            if GetClipboardSequenceNumber() != last:
                last, stable = GetClipboardSequenceNumber(), time.time()
        return f"PrtSc: sequence {s0} -> {last}"
    if src == "v5spec":
        return f"CF_DIBV5 spec placed={place_global(CF_DIBV5, v5_header(W, H, len(px)) + px)}"
    if src == "v5repeat":
        return f"CF_DIBV5 repeated masks placed={place_global(CF_DIBV5, v5_header(W, H, len(px)) + masks + px)}"
    if src == "dibbf":
        return f"CF_DIB BI_BITFIELDS placed={place_global(CF_DIB, info_header(W, H, 32, 3, len(px)) + masks + px)}"
    if src == "dibrgb":
        return f"CF_DIB BI_RGB placed={place_global(CF_DIB, info_header(W, H, 32, 0, len(px)) + px)}"
    raise ValueError(src)


def ref_bitmap():
    open_cb()
    try:
        hbm = GetClipboardData(CF_BITMAP)
        if not hbm:
            return None
        bm = ctypes.create_string_buffer(32)
        if not GetObjectW(hbm, 32, bm):
            return None
        _, w, h = struct.unpack_from("<iii", bm.raw)
        bmi = ctypes.create_string_buffer(info_header(w, -h, 32, 0, 0) + bytes(16))
        px = ctypes.create_string_buffer(w * h * 4)
        hdc = GetDC(None)
        n = GetDIBits(hdc, hbm, 0, h, px, bmi, 0)
        ReleaseDC(None, hdc)
        if n != h:
            return None
        a = np.frombuffer(px.raw, np.uint8).reshape(h, w, 4)
        return a[:, :, 2::-1].copy()
    finally:
        CloseClipboard()


def describe(data):
    if data is None:
        return "absent"
    hsize, w, h, _, bpp, comp, simg, _, _, clrused, _ = struct.unpack_from("<IiiHHIIiiII", data)
    stride = (abs(w) * bpp + 31) // 32 * 4
    pixels = stride * abs(h)
    extra = 12 if hsize == 40 and comp == 3 else 16 if hsize == 40 and comp == 6 else 0
    s = f"hdr={hsize} {w}x{h} {bpp}bpp comp={comp} sizeimage={simg} clrused={clrused} global={len(data)}"
    s += f" spare={len(data) - hsize - extra - pixels}"
    if comp == 3:
        after = data[hsize + extra:hsize + extra + 12]
        s += f" next12_are_masks={after == struct.pack('<III', *MASKS)}"
    return s


def decode(data):
    hsize, w, h, _, bpp, comp, _, _, _, clrused, _ = struct.unpack_from("<IiiHHIIiiII", data)
    if bpp not in (24, 32):
        return None
    off = hsize + (12 if hsize == 40 and comp == 3 else 16 if hsize == 40 and comp == 6 else 0)
    aw, ah = abs(w), abs(h)
    stride = (aw * bpp + 31) // 32 * 4
    buf = np.frombuffer(data, np.uint8, count=stride * ah, offset=off).reshape(ah, stride)
    px = buf[:, :aw * bpp // 8].reshape(ah, aw, bpp // 8)[:, :, 2::-1]
    return px[::-1].copy() if h > 0 else px.copy()


def compare(got, ref):
    if got is None:
        return "no image"
    if ref is None:
        return "no reference"
    if got.shape != ref.shape:
        return f"size {got.shape[1]}x{got.shape[0]} vs reference {ref.shape[1]}x{ref.shape[0]}"
    n = ref.shape[0] * ref.shape[1]
    exact = int(np.all(got == ref, axis=-1).sum())
    g = got[::-1].reshape(-1, 3)
    r = ref[::-1].reshape(-1, 3)
    best = (0, exact, n)
    for k in range(-6, 7):
        if k == 0:
            continue
        a, b = (g[k:], r[:n - k]) if k > 0 else (g[:n + k], r[-k:])
        m = int(np.all(a == b, axis=-1).sum())
        if m * best[2] > best[1] * (n - abs(k)):
            best = (k, m, n - abs(k))
    s = f"match={exact}/{n}"
    if best[0]:
        s += f" best_shift={best[0]} ({best[1]}/{best[2]})"
    return s


def read_out():
    with open(OUT, "rb") as f:
        b = f.read()
    tag = b[:4]
    w, h = struct.unpack_from("<II", b, 4)
    px = np.frombuffer(b, np.uint8, offset=12)
    if tag == b"RGB3":
        return px.reshape(h, w, 3)
    if tag == b"RGBA":
        return px.reshape(h, w, 4)[:, :, :3]
    if tag == b"BGRA":
        return px.reshape(h, w, 4)[:, :, 2::-1]
    raise ValueError(tag)


def run_reader(name):
    if os.path.exists(OUT):
        os.remove(OUT)
    if name == "rawdib":
        d, seq = raw(CF_DIB)
        return (decode(d) if d else None), f"{describe(d)} seq={seq}"
    if name == "rawv5":
        d, seq = raw(CF_DIBV5)
        return (decode(d) if d else None), f"{describe(d)} seq={seq}"
    cmd = {
        "chrome": [sys.executable, os.path.join(HERE, "chrome_read.py"), OUT],
        "winforms": ["powershell.exe", "-NoProfile", "-STA", "-File", os.path.join(HERE, "winforms_read.ps1"), OUT],
        "qt": [sys.executable, os.path.join(HERE, "qt_read.py"), OUT],
        "pillow": [sys.executable, os.path.join(HERE, "pillow_read.py"), OUT],
        "arboard": [os.environ.get("ARBOARD_DUMP", "arboard_dump.exe"), OUT],
        "arboardfix": [os.environ.get("ARBOARD_FIX_DUMP", "arboard_dump.exe"), OUT],
        "arboard15fix": [os.environ.get("ARBOARD15_FIX_DUMP", "arboard_dump.exe"), OUT],
        "v5proc": [sys.executable, os.path.abspath(__file__), "rawv5only"],
    }[name]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=90)
        log = (p.stdout + p.stderr).strip().replace("\n", " | ")[-300:]
    except Exception as e:  # noqa: BLE001
        return None, f"failed: {e!r}"
    img = read_out() if os.path.exists(OUT) else None
    return img, log


def scenario(src, steps):
    placed = place(src)
    fm0 = formats()
    # Reading CF_BITMAP is only free when CF_BITMAP is the original format.
    ref = ref_bitmap() if src in ("bitmap", "prtsc") else color_pattern(W, H, SEED)
    lines = [f"  place: {placed}", f"  formats after place: {', '.join(fm0)}"]
    if src == "bitmap":
        lines.append(f"  reference equals the placed pattern: {compare(ref, color_pattern(W, H, SEED))}")
    for step in steps:
        img, log = run_reader(step)
        lines.append(f"  {step:9s} {compare(img, ref):42s} {log}")
    lines.append(f"  formats at end: {', '.join(formats())}")
    return lines


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "rawv5only":
        d, seq = raw(CF_DIBV5)
        print(f"read CF_DIBV5: {describe(d)} seq={seq}")
        return
    avail = set(os.environ.get("READERS", "rawdib,rawv5,chrome,winforms,qt,pillow,arboard").split(","))
    victims = [v for v in ("rawdib", "chrome", "winforms", "pillow", "qt", "arboard") if v in avail]
    plan = []
    for src in ("bitmap", "prtsc"):
        for v in victims:
            plan.append((f"{src}: {v} alone", src, [v]))
        for v in ("rawdib", "chrome", "winforms", "pillow"):
            if v in avail:
                plan.append((f"{src}: CF_DIBV5 read in another process, then {v}", src, ["v5proc", v]))
        for trig in ("qt", "arboard"):
            if trig in avail:
                plan.append((f"{src}: {trig} first, then rawdib", src, [trig, "rawdib"]))
        plan.append((f"{src}: rawdib, rawv5, rawdib", src, ["rawdib", "rawv5", "rawdib"]
                     + (["chrome"] if "chrome" in avail else [])))
        plan.append((f"{src}: rawv5, rawdib, rawv5", src, ["rawv5", "rawdib", "rawv5"]))
    for src in ("v5spec", "v5repeat", "dibbf", "dibrgb"):
        plan.append((f"{src}: rawdib, rawv5", src, ["rawdib", "rawv5"]))
        plan.append((f"{src}: rawv5, rawdib", src, ["rawv5", "rawdib"]))
    # Candidate fix: arboard renders CF_DIB before CF_DIBV5.
    for src in ("bitmap", "prtsc"):
        for fix in ("arboardfix", "arboard15fix"):
            if fix not in avail:
                continue
            for v in ("rawdib", "chrome", "pillow"):
                if v in avail:
                    plan.append((f"{src}: {fix} first, then {v}", src, [fix, v]))
    for src in ("v5spec", "v5repeat", "dibbf", "dibrgb"):
        for fix in ("arboard", "arboardfix", "arboard15fix"):
            if fix in avail:
                plan.append((f"{src}: {fix}, rawdib", src, [fix, "rawdib"]))
    for title, src, steps in plan:
        print(f"=== {title}", flush=True)
        try:
            for line in scenario(src, steps):
                print(line, flush=True)
        except Exception as e:  # noqa: BLE001
            print(f"  ERROR {e!r}", flush=True)


if __name__ == "__main__":
    main()
