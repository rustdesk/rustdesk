"""Pasting files from the clipboard into a folder, in this session.

explorer: opens the folder in Explorer and presses Ctrl+V there, as a user does.
ole: reads the clipboard's data object directly, as Explorer's copy engine does: the file group
descriptor, then each file's FileContents stream through IStream::Read.
desktop: shows the desktop, right-clicks an empty spot and picks Paste, as the report does; the
folder is the desktop folder the files land in.
usage: paste.py <explorer|ole|desktop> <folder>   (prints one JSON line)
"""
import ctypes
import ctypes.wintypes as wt
import json
import os
import subprocess
import sys
import time

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
ole32 = ctypes.WinDLL("ole32")
user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
kernel32.GlobalLock.restype = ctypes.c_void_p
kernel32.GlobalLock.argtypes = [ctypes.c_void_p]
kernel32.GlobalUnlock.argtypes = [ctypes.c_void_p]
kernel32.GlobalSize.restype = ctypes.c_size_t
kernel32.GlobalSize.argtypes = [ctypes.c_void_p]
ULONG_PTR = ctypes.c_size_t


def windows():
    out = []

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def cb(hwnd, _):
        if user32.IsWindowVisible(hwnd):
            t = ctypes.create_unicode_buffer(256)
            c = ctypes.create_unicode_buffer(128)
            user32.GetWindowTextW(hwnd, t, 256)
            user32.GetClassNameW(hwnd, c, 128)
            r = wt.RECT()
            user32.GetWindowRect(hwnd, ctypes.byref(r))
            out.append({"hwnd": hwnd, "title": t.value, "class": c.value,
                        "rect": [r.left, r.top, r.right, r.bottom]})
        return True

    user32.EnumWindows(cb, 0)
    return out


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wt.LONG), ("dy", wt.LONG), ("mouseData", wt.DWORD), ("dwFlags", wt.DWORD),
                ("time", wt.DWORD), ("dwExtraInfo", ULONG_PTR)]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wt.WORD), ("wScan", wt.WORD), ("dwFlags", wt.DWORD), ("time", wt.DWORD),
                ("dwExtraInfo", ULONG_PTR)]


class _U(ctypes.Union):
    _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("pad", ctypes.c_byte * 32)]


class INPUT(ctypes.Structure):
    _fields_ = [("type", wt.DWORD), ("u", _U)]


def send(*inputs):
    arr = (INPUT * len(inputs))(*inputs)
    user32.SendInput(len(inputs), arr, ctypes.sizeof(INPUT))


def key(vk, up=False):
    return INPUT(1, _U(ki=KEYBDINPUT(vk, user32.MapVirtualKeyW(vk, 0), 2 if up else 0, 0, 0)))


def click(x, y):
    left, top = user32.GetSystemMetrics(76), user32.GetSystemMetrics(77)
    w, h = user32.GetSystemMetrics(78), user32.GetSystemMetrics(79)
    nx = int(round((x - left) * 65535 / max(1, w - 1)))
    ny = int(round((y - top) * 65535 / max(1, h - 1)))
    send(INPUT(0, _U(mi=MOUSEINPUT(nx, ny, 0, 0x0001 | 0x8000 | 0x4000, 0, 0))))
    time.sleep(0.1)
    send(INPUT(0, _U(mi=MOUSEINPUT(0, 0, 0, 0x0002, 0, 0))))
    send(INPUT(0, _U(mi=MOUSEINPUT(0, 0, 0, 0x0004, 0, 0))))


def right_click(x, y):
    left, top = user32.GetSystemMetrics(76), user32.GetSystemMetrics(77)
    w, h = user32.GetSystemMetrics(78), user32.GetSystemMetrics(79)
    nx = int(round((x - left) * 65535 / max(1, w - 1)))
    ny = int(round((y - top) * 65535 / max(1, h - 1)))
    send(INPUT(0, _U(mi=MOUSEINPUT(nx, ny, 0, 0x0001 | 0x8000 | 0x4000, 0, 0))))
    time.sleep(0.1)
    send(INPUT(0, _U(mi=MOUSEINPUT(0, 0, 0, 0x0008, 0, 0))))
    send(INPUT(0, _U(mi=MOUSEINPUT(0, 0, 0, 0x0010, 0, 0))))


def desktop(folder):
    user32.GetMenuItemRect.argtypes = [wt.HWND, wt.HMENU, wt.UINT, ctypes.POINTER(wt.RECT)]
    user32.GetMenuStringW.argtypes = [wt.HMENU, wt.UINT, wt.LPWSTR, ctypes.c_int, wt.UINT]
    user32.SendMessageW.restype = ctypes.c_void_p
    user32.SendMessageW.argtypes = [wt.HWND, wt.UINT, wt.WPARAM, wt.LPARAM]
    # Win+D: every window out of the way, the desktop in front.
    for i in (key(0x5B), key(0x44), key(0x44, True), key(0x5B, True)):
        send(i)
        time.sleep(0.05)
    time.sleep(1.5)
    sw, sh = user32.GetSystemMetrics(0), user32.GetSystemMetrics(1)
    # Icons fill the desktop from the top left; this spot is empty and above the taskbar.
    x, y = sw - 150, sh - 150
    right_click(x, y)
    time.sleep(1.5)
    how = None
    menu = user32.FindWindowW("#32768", None)
    if menu:
        hmenu = user32.SendMessageW(menu, 0x01E1, 0, 0)  # MN_GETHMENU
        items = []
        for i in range(user32.GetMenuItemCount(hmenu) if hmenu else 0):
            buf = ctypes.create_unicode_buffer(128)
            user32.GetMenuStringW(hmenu, i, buf, 128, 0x400)
            items.append(buf.value)
            if buf.value.replace("&", "").split("\t")[0] == "Paste":
                r = wt.RECT()
                if user32.GetMenuItemRect(None, hmenu, i, ctypes.byref(r)):
                    click((r.left + r.right) // 2, (r.top + r.bottom) // 2)
                    how = "context menu Paste"
                break
        if not how:
            send(key(0x1B), key(0x1B, True))
            time.sleep(0.5)
            how = f"no Paste in {items}"
    if not how or how.startswith("no Paste"):
        # The new context menu has no Win32 menu window: Ctrl+V on the selected desktop does the
        # same paste.
        click(x, y)
        time.sleep(0.5)
        for i in (key(0x11), key(0x56), key(0x56, True), key(0x11, True)):
            send(i)
            time.sleep(0.05)
        how = (how or "no menu window") + "; Ctrl+V"
    time.sleep(12)
    return {"ok": True, "how": how}


def explorer(folder):
    # Folder windows of earlier cases would keep the focus and take the Ctrl+V.
    for w in windows():
        if w["class"] == "CabinetWClass":
            user32.PostMessageW(w["hwnd"], 0x10, 0, 0)
    time.sleep(1.5)
    before = {w["hwnd"] for w in windows()}
    subprocess.Popen(["explorer.exe", folder])
    name = os.path.basename(folder)
    win, deadline = None, time.time() + 20
    while time.time() < deadline and not win:
        time.sleep(0.5)
        win = next((w for w in windows() if w["class"] == "CabinetWClass"
                    and (w["title"] == name or w["title"].startswith(name + " - "))), None)
    if not win:
        # Titles of other windows can carry the RustDesk ID: list Explorer's only.
        return {"ok": False, "error": "no Explorer window",
                "explorer": [w["title"] for w in windows() if w["class"] == "CabinetWClass"]}
    hwnd = win["hwnd"]
    user32.ShowWindow(hwnd, 3)
    user32.SetForegroundWindow(hwnd)
    time.sleep(1)
    r = wt.RECT()
    user32.GetWindowRect(hwnd, ctypes.byref(r))
    # The empty part of the file list.
    click((r.left + r.right) // 2, r.top + (r.bottom - r.top) * 2 // 3)
    time.sleep(0.5)
    for _ in range(3):
        if user32.GetForegroundWindow() == hwnd:
            break
        user32.ShowWindow(hwnd, 6)
        time.sleep(0.5)
        user32.ShowWindow(hwnd, 3)
        user32.SetForegroundWindow(hwnd)
        time.sleep(1)
        user32.GetWindowRect(hwnd, ctypes.byref(r))
        click((r.left + r.right) // 2, r.top + (r.bottom - r.top) * 2 // 3)
        time.sleep(0.5)
    fg = user32.GetForegroundWindow() == hwnd
    if not fg:
        return {"ok": False, "error": "Explorer window not in the foreground; no Ctrl+V sent", "hwnd": hwnd}
    for i in (key(0x11), key(0x56), key(0x56, True), key(0x11, True)):
        send(i)
        time.sleep(0.05)
    time.sleep(12)
    new = [{"title": w["title"] if w["class"] in ("CabinetWClass", "OperationStatusWindow", "#32770") else "",
            "class": w["class"], "rect": w["rect"]} for w in windows() if w["hwnd"] not in before]
    return {"ok": True, "foreground": fg, "new_windows": new, "hwnd": hwnd}


class FORMATETC(ctypes.Structure):
    _fields_ = [("cfFormat", wt.WORD), ("ptd", ctypes.c_void_p), ("dwAspect", wt.DWORD),
                ("lindex", wt.LONG), ("tymed", wt.DWORD)]


class STGMEDIUM(ctypes.Structure):
    _fields_ = [("tymed", wt.DWORD), ("handle", ctypes.c_void_p), ("pUnkForRelease", ctypes.c_void_p)]


class FILEDESCRIPTORW(ctypes.Structure):
    _fields_ = [("dwFlags", wt.DWORD), ("clsid", ctypes.c_byte * 16), ("sizel", wt.LONG * 2),
                ("pointl", wt.LONG * 2), ("dwFileAttributes", wt.DWORD), ("ftCreationTime", wt.DWORD * 2),
                ("ftLastAccessTime", wt.DWORD * 2), ("ftLastWriteTime", wt.DWORD * 2),
                ("nFileSizeHigh", wt.DWORD), ("nFileSizeLow", wt.DWORD), ("cFileName", wt.WCHAR * 260)]


def vcall(obj, index, restype, argtypes, *args):
    """Calls method `index` of a COM interface pointer."""
    vtbl = ctypes.cast(obj, ctypes.POINTER(ctypes.c_void_p))[0]
    fn = ctypes.WINFUNCTYPE(restype, ctypes.c_void_p, *argtypes)(ctypes.cast(vtbl, ctypes.POINTER(ctypes.c_void_p))[index])
    return fn(obj, *args)


GETDATA = [ctypes.POINTER(FORMATETC), ctypes.POINTER(STGMEDIUM)]
READ = [ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong)]


def ole(folder):
    ole32.OleInitialize(None)
    obj = ctypes.c_void_p()
    hr = ole32.OleGetClipboard(ctypes.byref(obj))
    if hr:
        return {"ok": False, "error": f"OleGetClipboard 0x{hr & 0xffffffff:08x}"}
    fgd = user32.RegisterClipboardFormatW("FileGroupDescriptorW")
    fc = user32.RegisterClipboardFormatW("FileContents")
    fe = FORMATETC(fgd, None, 1, -1, 1)
    med = STGMEDIUM()
    t0 = time.time()
    hr = vcall(obj, 3, ctypes.c_long, GETDATA, ctypes.byref(fe), ctypes.byref(med))
    if hr:
        return {"ok": False, "error": f"GetData(FileGroupDescriptorW) 0x{hr & 0xffffffff:08x}"}
    p = kernel32.GlobalLock(med.handle)
    count = ctypes.c_uint.from_address(p).value
    descs = (FILEDESCRIPTORW * count).from_address(p + 4)
    files = [{"name": d.cFileName, "flags": d.dwFlags, "attrs": d.dwFileAttributes,
              "size": (d.nFileSizeHigh << 32) | d.nFileSizeLow} for d in descs]
    kernel32.GlobalUnlock(med.handle)
    out = {"ok": True, "descriptor_ms": int((time.time() - t0) * 1000), "files": files, "read": []}
    for i, f in enumerate(files):
        if f["attrs"] & 0x10:
            os.makedirs(os.path.join(folder, f["name"]), exist_ok=True)
            continue
        os.makedirs(os.path.dirname(os.path.join(folder, f["name"])), exist_ok=True)
        fe = FORMATETC(fc, None, 1, i, 4)  # TYMED_ISTREAM
        med = STGMEDIUM()
        hr = vcall(obj, 3, ctypes.c_long, GETDATA, ctypes.byref(fe), ctypes.byref(med))
        if hr:
            out["read"].append({"name": f["name"], "error": f"GetData(FileContents) 0x{hr & 0xffffffff:08x}"})
            continue
        stream = ctypes.c_void_p(med.handle)
        buf = ctypes.create_string_buffer(1 << 20)
        got = ctypes.c_ulong()
        total, last_hr = 0, 0
        with open(os.path.join(folder, f["name"]), "wb") as w:
            while True:
                got.value = 0
                last_hr = vcall(stream, 3, ctypes.c_long, READ, ctypes.cast(buf, ctypes.c_void_p), len(buf), ctypes.byref(got))
                if got.value:
                    w.write(buf.raw[:got.value])
                    total += got.value
                if last_hr != 0 or got.value == 0:
                    break
        vcall(stream, 2, ctypes.c_ulong, [])
        out["read"].append({"name": f["name"], "bytes": total, "last_hr": f"0x{last_hr & 0xffffffff:08x}"})
    return out


if __name__ == "__main__":
    mode, folder = sys.argv[1], sys.argv[2]
    try:
        res = {"explorer": explorer, "ole": ole, "desktop": desktop}[mode](folder)
    except Exception as e:
        res = {"ok": False, "error": repr(e)}
    print(json.dumps(res))
