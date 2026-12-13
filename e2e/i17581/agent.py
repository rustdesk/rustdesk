"""Runs in the controller's RDP session and carries out fdrive.py's commands there.

fdrive.py writes cmd-<n>.json into the shared folder; this writes res-<n>.json back. Commands:
launch (start a process), window (find, maximize and focus RustDesk's largest window), shot
(screenshot of this session), move (absolute pointer move), keys (a key chord), ps (run a PowerShell
script, waiting for it or leaving it running), kill (end the processes ps left running), quit.
usage: agent.py <shared dir>
"""
import ctypes
import ctypes.wintypes as wt
import json
import os
import subprocess
import sys
import time
import traceback


user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))

ULONG_PTR = ctypes.c_size_t


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wt.LONG), ("dy", wt.LONG), ("mouseData", wt.DWORD), ("dwFlags", wt.DWORD),
                ("time", wt.DWORD), ("dwExtraInfo", ULONG_PTR)]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wt.WORD), ("wScan", wt.WORD), ("dwFlags", wt.DWORD), ("time", wt.DWORD),
                ("dwExtraInfo", ULONG_PTR)]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [("uMsg", wt.DWORD), ("wParamL", wt.WORD), ("wParamH", wt.WORD)]


class _U(ctypes.Union):
    _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("hi", HARDWAREINPUT)]


class INPUT(ctypes.Structure):
    _fields_ = [("type", wt.DWORD), ("u", _U)]


def send(*inputs):
    arr = (INPUT * len(inputs))(*inputs)
    n = user32.SendInput(len(inputs), arr, ctypes.sizeof(INPUT))
    if n != len(inputs):
        raise OSError(f"SendInput sent {n}/{len(inputs)}, error {ctypes.get_last_error()}")


def key(vk, up=False):
    ki = KEYBDINPUT(vk, user32.MapVirtualKeyW(vk, 0), 2 if up else 0, 0, 0)
    return INPUT(1, _U(ki=ki))


def move(x, y):
    left, top = user32.GetSystemMetrics(76), user32.GetSystemMetrics(77)
    w, h = user32.GetSystemMetrics(78), user32.GetSystemMetrics(79)
    nx = int(round((x - left) * 65535 / max(1, w - 1)))
    ny = int(round((y - top) * 65535 / max(1, h - 1)))
    # MOVE | ABSOLUTE | VIRTUALDESK
    send(INPUT(0, _U(mi=MOUSEINPUT(nx, ny, 0, 0x0001 | 0x8000 | 0x4000, 0, 0))))
    pt = wt.POINT()
    user32.GetCursorPos(ctypes.byref(pt))
    return [pt.x, pt.y]


def image_name(pid):
    h = kernel32.OpenProcess(0x1000, False, pid)
    if not h:
        return ""
    try:
        buf = ctypes.create_unicode_buffer(1024)
        size = wt.DWORD(1024)
        if kernel32.QueryFullProcessImageNameW(h, 0, buf, ctypes.byref(size)):
            return os.path.basename(buf.value).lower()
        return ""
    finally:
        kernel32.CloseHandle(h)


def rustdesk_windows():
    found = []

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def cb(hwnd, _):
        if not user32.IsWindowVisible(hwnd):
            return True
        pid = wt.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if image_name(pid.value) != "rustdesk.exe":
            return True
        r = wt.RECT()
        user32.GetWindowRect(hwnd, ctypes.byref(r))
        title = ctypes.create_unicode_buffer(512)
        user32.GetWindowTextW(hwnd, title, 512)
        found.append({"hwnd": hwnd, "pid": pid.value, "title": title.value,
                      "rect": [r.left, r.top, r.right, r.bottom],
                      "area": (r.right - r.left) * (r.bottom - r.top)})
        return True

    user32.EnumWindows(cb, 0)
    return sorted(found, key=lambda w: -w["area"])


def click(x, y):
    pos = move(x, y)
    time.sleep(0.1)
    send(INPUT(0, _U(mi=MOUSEINPUT(0, 0, 0, 0x0002, 0, 0))))
    time.sleep(0.05)
    send(INPUT(0, _U(mi=MOUSEINPUT(0, 0, 0, 0x0004, 0, 0))))
    return pos


def focus(hwnd):
    user32.ShowWindow(hwnd, 3)
    user32.BringWindowToTop(hwnd)
    user32.SetForegroundWindow(hwnd)
    time.sleep(0.3)
    if user32.GetForegroundWindow() != hwnd:
        # A lone Alt tap would lift the foreground lock but leaves the window in menu mode, where it
        # gets no mouse moves; click the empty part of its tab bar instead.
        r = wt.RECT()
        user32.GetWindowRect(hwnd, ctypes.byref(r))
        click(r.right - 400, max(r.top, 0) + 12)
        time.sleep(0.3)
    return user32.GetForegroundWindow() == hwnd


def explorer_window(name):
    found = []

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def cb(hwnd, _):
        c = ctypes.create_unicode_buffer(128)
        t = ctypes.create_unicode_buffer(256)
        user32.GetClassNameW(hwnd, c, 128)
        user32.GetWindowTextW(hwnd, t, 256)
        # Explorer hides known extensions in titles: bundle.zip shows as bundle.
        names = {name, os.path.splitext(name)[0]}
        if user32.IsWindowVisible(hwnd) and c.value == "CabinetWClass" and any(
                t.value == n or t.value.startswith(n + " - ") for n in names):
            found.append(hwnd)
        return True

    user32.EnumWindows(cb, 0)
    return found[0] if found else None


def run(cmd, state):
    op = cmd["op"]
    if op == "quit":
        return {}
    if op == "launch":
        state["proc"] = subprocess.Popen(cmd["argv"])
        return {"pid": state["proc"].pid}
    if op == "window":
        wins = rustdesk_windows()
        want = [w for w in wins if cmd.get("title", "") in w["title"]] or wins
        if not want or want[0]["area"] < 200 * 200:
            return {"found": False, "windows": [{k: w[k] for k in ("title", "rect")} for w in wins]}
        w = want[0]
        state["hwnd"] = w["hwnd"]
        ok = focus(w["hwnd"])
        r = wt.RECT()
        user32.GetWindowRect(w["hwnd"], ctypes.byref(r))
        return {"found": True, "title": w["title"], "foreground": ok,
                "rect": [r.left, r.top, r.right, r.bottom],
                "windows": [{k: v[k] for k in ("title", "rect")} for v in wins]}
    if op == "ps":
        argv = ["powershell", "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-File"] + cmd["args"]
        if cmd.get("detach"):
            state.setdefault("kept", []).append(subprocess.Popen(argv))
            return {"pid": state["kept"][-1].pid}
        r = subprocess.run(argv, capture_output=True, text=True, timeout=cmd.get("timeout", 60))
        return {"code": r.returncode, "out": r.stdout[-4000:], "err": r.stderr[-4000:]}
    if op == "run":
        r = subprocess.run(cmd["argv"], capture_output=True, text=True, timeout=cmd.get("timeout", 170))
        return {"code": r.returncode, "out": r.stdout[-8000:], "err": r.stderr[-4000:]}
    if op == "explorer_copy":
        # A user's copy: open the folder in Explorer, select everything, Ctrl+C.
        subprocess.Popen(["explorer.exe", cmd["folder"]])
        name = os.path.basename(cmd["folder"])
        hwnd, deadline = None, time.time() + 25
        while time.time() < deadline and not hwnd:
            time.sleep(0.5)
            hwnd = explorer_window(name)
        if not hwnd:
            return {"found": False}
        user32.SetForegroundWindow(hwnd)
        time.sleep(0.5)
        r = wt.RECT()
        user32.GetWindowRect(hwnd, ctypes.byref(r))
        # The empty part of the file list, below the few files: focuses the list without opening anything.
        click((r.left + r.right) // 2, r.bottom - 60)
        time.sleep(0.5)
        if user32.GetForegroundWindow() != hwnd:
            # The session's first Explorer window can open behind; activate it and click again.
            user32.ShowWindow(hwnd, 9)
            user32.SetForegroundWindow(hwnd)
            time.sleep(1)
            user32.GetWindowRect(hwnd, ctypes.byref(r))
            click((r.left + r.right) // 2, r.bottom - 60)
            time.sleep(0.5)
        fg = user32.GetForegroundWindow() == hwnd
        for mods, vk in (([0x11], 0x41), ([0x11], 0x43)):
            seq = [key(m) for m in mods] + [key(vk), key(vk, True)] + [key(m, True) for m in reversed(mods)]
            for i in seq:
                send(i)
                time.sleep(0.05)
            time.sleep(0.5)
        time.sleep(1)
        user32.PostMessageW(hwnd, 0x10, 0, 0)
        return {"found": True, "foreground": fg}
    if op == "kill":
        for p in state.pop("kept", []):
            p.kill()
        return {}
    if op == "shot":
        from PIL import ImageGrab
        img = ImageGrab.grab(all_screens=True)
        img.save(cmd["path"])
        return {"size": list(img.size)}
    if op == "move":
        return {"pos": move(cmd["x"], cmd["y"])}
    if op == "click":
        return {"pos": click(cmd["x"], cmd["y"])}
    if op == "keys":
        hwnd = state.get("hwnd")
        fg = (user32.GetForegroundWindow() == hwnd or focus(hwnd)) if hwnd else None
        mods = cmd["mods"]
        seq = [key(m) for m in mods] + [key(cmd["vk"]), key(cmd["vk"], True)] + [key(m, True) for m in reversed(mods)]
        for i in seq:
            send(i)
            time.sleep(0.03)
        return {"foreground": fg}
    raise ValueError(f"unknown op {op}")


def main():
    shared = sys.argv[1]
    with open(os.path.join(shared, "agent-ready.json"), "w") as f:
        json.dump({"pid": os.getpid(), "session": os.environ.get("SESSIONNAME", "")}, f)
    state, n = {}, 1
    deadline = time.time() + 3600
    while time.time() < deadline:
        path = os.path.join(shared, f"cmd-{n}.json")
        if not os.path.exists(path):
            time.sleep(0.05)
            continue
        with open(path) as f:
            cmd = json.load(f)
        try:
            res = {"ok": True, **run(cmd, state)}
        except Exception:
            res = {"ok": False, "error": traceback.format_exc()}
        tmp = os.path.join(shared, f"res-{n}.tmp")
        with open(tmp, "w") as f:
            json.dump(res, f)
        os.replace(tmp, os.path.join(shared, f"res-{n}.json"))
        n += 1
        if cmd["op"] == "quit":
            break


if __name__ == "__main__":
    main()
