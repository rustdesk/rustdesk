"""Win32 helpers: the session's registered clipboard formats, and plain clipboard writes/reads.

Registered clipboard format names live in the session's user atom table, ids 0xC000-0xFFFF.
Two ways to count what was added between two moments:
  - snapshot(): every id whose GetClipboardFormatNameW succeeds (no registration, exact names);
  - probe():    RegisterClipboardFormatW of a fresh name returns the next free id.
"""
import ctypes
import ctypes.wintypes as wt
import os
import time
import uuid

import numpy as np

u32 = ctypes.WinDLL("user32", use_last_error=True)
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
V = ctypes.c_void_p


def sig(f, res, *args):
    f.restype = res
    f.argtypes = list(args)
    return f


RegisterClipboardFormatW = sig(u32.RegisterClipboardFormatW, wt.UINT, wt.LPCWSTR)
GetClipboardFormatNameW = sig(u32.GetClipboardFormatNameW, ctypes.c_int, wt.UINT, wt.LPWSTR, ctypes.c_int)
OpenClipboard = sig(u32.OpenClipboard, wt.BOOL, V)
CloseClipboard = sig(u32.CloseClipboard, wt.BOOL)
EmptyClipboard = sig(u32.EmptyClipboard, wt.BOOL)
EnumClipboardFormats = sig(u32.EnumClipboardFormats, wt.UINT, wt.UINT)
GetClipboardData = sig(u32.GetClipboardData, V, wt.UINT)
SetClipboardData = sig(u32.SetClipboardData, V, wt.UINT, V)
GetClipboardSequenceNumber = sig(u32.GetClipboardSequenceNumber, wt.DWORD)
GlobalLock = sig(k32.GlobalLock, V, V)
GlobalUnlock = sig(k32.GlobalUnlock, wt.BOOL, V)
GlobalSize = sig(k32.GlobalSize, ctypes.c_size_t, V)
GlobalAlloc = sig(k32.GlobalAlloc, V, wt.UINT, ctypes.c_size_t)
ProcessIdToSessionId = sig(k32.ProcessIdToSessionId, wt.BOOL, wt.DWORD, ctypes.POINTER(wt.DWORD))

CF_UNICODETEXT, CF_DIB, CF_HDROP = 13, 8, 15
STD = {1: "CF_TEXT", 2: "CF_BITMAP", 7: "CF_OEMTEXT", 8: "CF_DIB", 13: "CF_UNICODETEXT", 15: "CF_HDROP",
       16: "CF_LOCALE", 17: "CF_DIBV5"}
FIRST, LAST = 0xC000, 0xFFFF


def snapshot():
    buf = ctypes.create_unicode_buffer(300)
    out = {}
    for i in range(FIRST, LAST + 1):
        if GetClipboardFormatNameW(i, buf, 300):
            out[i] = buf.value
    return out


def probe():
    return RegisterClipboardFormatW(f"r17407probe-{uuid.uuid4().hex}")


def is_probe(name):
    return name.startswith("r17407probe-")


def session_of(pid):
    s = wt.DWORD()
    return s.value if ProcessIdToSessionId(pid, ctypes.byref(s)) else None


def open_cb():
    for _ in range(250):
        if OpenClipboard(None):
            return
        time.sleep(0.02)
    raise RuntimeError(f"OpenClipboard failed ({ctypes.get_last_error()})")


def fmt_name(f):
    if f in STD:
        return STD[f]
    buf = ctypes.create_unicode_buffer(256)
    return buf.value if GetClipboardFormatNameW(f, buf, 256) else str(f)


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


def place(fmt, data):
    open_cb()
    EmptyClipboard()
    hg = GlobalAlloc(0x0042, len(data))
    p = GlobalLock(hg)
    ctypes.memmove(p, data, len(data))
    GlobalUnlock(hg)
    ok = bool(SetClipboardData(fmt, hg))
    CloseClipboard()
    return ok


def place_text(text):
    return place(CF_UNICODETEXT, text.encode("utf-16-le") + b"\0\0")


def photo_like_dib(w, h, seed):
    """A 32-bit BI_RGB CF_DIB: smooth colour bands plus per-pixel noise (compresses like a photo)."""
    rng = np.random.default_rng(seed)
    xs = (np.arange(w, dtype=np.uint32) * 37 // 64 % 256).astype(np.uint8)
    ys = (np.arange(h, dtype=np.uint32) * 59 // 64 % 256).astype(np.uint8)
    img = np.empty((h, w, 4), np.uint8)
    img[:, :, 0] = np.add.outer(ys, xs)
    img[:, :, 1] = ys[:, None]
    img[:, :, 2] = xs[None, :]
    img[:, :, 3] = 255
    img[:, :, :3] ^= rng.integers(0, 32, size=(h, w, 3), dtype=np.uint8)
    import struct
    px = img[::-1].tobytes()
    head = struct.pack("<IiiHHIIiiII", 40, w, h, 1, 32, 0, len(px), 0, 0, 0, 0)
    return head + px


def read_format(fmt):
    """GetClipboardData(fmt): returns (handle_ok, size)."""
    open_cb()
    try:
        h = GetClipboardData(fmt)
        size = GlobalSize(h) if h else 0
        return bool(h), size, ctypes.get_last_error()
    finally:
        CloseClipboard()


def read_text():
    """CF_UNICODETEXT of the clipboard, or None."""
    open_cb()
    try:
        h = GetClipboardData(CF_UNICODETEXT)
        if not h:
            return None
        p = GlobalLock(h)
        try:
            return ctypes.wstring_at(p)
        finally:
            GlobalUnlock(h)
    finally:
        CloseClipboard()


def read_dib_size():
    """(width, height) from the clipboard's CF_DIB header, or None."""
    import struct
    open_cb()
    try:
        h = GetClipboardData(CF_DIB)
        if not h:
            return None
        p = GlobalLock(h)
        try:
            _, w, hh = struct.unpack("<Iii", ctypes.string_at(p, 12))
            return w, abs(hh)
        finally:
            GlobalUnlock(h)
    finally:
        CloseClipboard()


def my_session():
    return session_of(os.getpid())
