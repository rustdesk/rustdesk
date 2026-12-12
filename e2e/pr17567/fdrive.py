"""Real-controller #17567 cases: a Flutter RustDesk in the second (RDP) session controls this host.

Each attempt turns privacy mode 2 on with the controller's keyboard shortcut, shows a marker on the
host's display, finds the marker's red and blue squares in a screenshot of the controller, puts the
controller's pointer on each, and reads where the host cursor landed. A controller that maps the
pointer with a stale display size puts the host cursor away from the squares, which is the drift
reported in #17567. The controller runs at 1 fps (peer option), so the capture restart can straddle
activation as in the probe sweep.
usage: fdrive.py <pr|base> <out dir> <shared dir> <attempts>
"""
import ctypes
import ctypes.wintypes as wt
import datetime
import glob
import json
import os
import random
import re
import subprocess
import sys
import threading
import time

from PIL import Image

import disp

HERE = os.path.dirname(os.path.abspath(__file__))
user32 = ctypes.windll.user32
kernel32 = ctypes.windll.kernel32
user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
# RustDesk injects pointer moves with SendInput and this dwExtraInfo (enigo's ENIGO_INPUT_EXTRA_VALUE).
ENIGO_EXTRA = 100
TOLERANCE = 40
VK_CONTROL, VK_MENU, VK_SHIFT, VK_V = 0x11, 0x12, 0x10, 0x56
LOG_DIR = r"C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\log"
# The controller window's client area in its session, below the tab bar; set once it is maximized.
VIEW = [0, 100, 0, 0]


class Agent:
    def __init__(self, shared):
        self.shared, self.n = shared, 0

    def __call__(self, op, timeout=30, **kw):
        self.n += 1
        tmp = os.path.join(self.shared, f"cmd-{self.n}.tmp")
        with open(tmp, "w") as f:
            json.dump({"op": op, **kw}, f)
        os.replace(tmp, os.path.join(self.shared, f"cmd-{self.n}.json"))
        res = os.path.join(self.shared, f"res-{self.n}.json")
        deadline = time.time() + timeout
        while not os.path.exists(res):
            if time.time() > deadline:
                raise TimeoutError(f"agent: no reply to {op}")
            time.sleep(0.05)
        with open(res) as f:
            r = json.load(f)
        if not r.get("ok"):
            raise RuntimeError(f"agent {op}: {r.get('error')}")
        return r


def now():
    return datetime.datetime.now(datetime.timezone.utc)


def active():
    return [d for d in disp.devices() if d.get("mode")]


def wait_layout(pred, timeout=25):
    deadline = time.time() + timeout
    while time.time() < deadline:
        a = active()
        if pred(a):
            return a
        time.sleep(0.2)
    return None


class MSLLHOOKSTRUCT(ctypes.Structure):
    _fields_ = [("pt", wt.POINT), ("mouseData", wt.DWORD), ("flags", wt.DWORD), ("time", wt.DWORD),
                ("dwExtraInfo", ctypes.c_size_t)]


HOOKPROC = ctypes.WINFUNCTYPE(ctypes.c_ssize_t, ctypes.c_int, wt.WPARAM, wt.LPARAM)
user32.SetWindowsHookExW.argtypes = [ctypes.c_int, HOOKPROC, wt.HINSTANCE, wt.DWORD]
user32.SetWindowsHookExW.restype = ctypes.c_void_p
user32.CallNextHookEx.argtypes = [ctypes.c_void_p, ctypes.c_int, wt.WPARAM, wt.LPARAM]
user32.CallNextHookEx.restype = ctypes.c_ssize_t
kernel32.GetModuleHandleW.restype = ctypes.c_void_p
INJECTED = {"pt": None, "n": 0, "t": 0.0}


def watch_injected_moves():
    """The loopback RDP client sits in this session and moves its cursor to follow the controller
    session's pointer, so GetCursorPos is not RustDesk's doing. Record RustDesk's own moves instead."""
    ready = threading.Event()

    def run():
        @HOOKPROC
        def proc(code, wparam, lparam):
            if code == 0 and wparam == 0x0200:
                m = ctypes.cast(lparam, ctypes.POINTER(MSLLHOOKSTRUCT)).contents
                if m.dwExtraInfo == ENIGO_EXTRA:
                    INJECTED["pt"] = [m.pt.x, m.pt.y]
                    INJECTED["n"] += 1
                    INJECTED["t"] = time.time()
            return user32.CallNextHookEx(None, code, wparam, lparam)

        run.proc = proc
        run.hook = user32.SetWindowsHookExW(14, proc, kernel32.GetModuleHandleW(None), 0)
        ready.set()
        msg = wt.MSG()
        while user32.GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
            user32.TranslateMessage(ctypes.byref(msg))
            user32.DispatchMessageW(ctypes.byref(msg))

    threading.Thread(target=run, daemon=True).start()
    ready.wait(5)
    if not run.hook:
        raise OSError("SetWindowsHookExW(WH_MOUSE_LL) failed")


def settled_injected(before):
    """RustDesk's last injected position once no new move has come for a second (6 s at most), or
    None if none came."""
    start, last_n, last_change = time.time(), INJECTED["n"], time.time()
    while time.time() - start < 6:
        time.sleep(0.2)
        if INJECTED["n"] != last_n:
            last_n, last_change = INJECTED["n"], time.time()
        if last_n > before and time.time() - last_change >= 1.0:
            break
    return INJECTED["pt"] if INJECTED["n"] > before else None


def host_cursor():
    pt = wt.POINT()
    user32.GetCursorPos(ctypes.byref(pt))
    return [pt.x, pt.y]


def find_button(img):
    """Centre of a dialog's blue button (the controller's accent colour) in the view, or None."""
    px = img.convert("RGB").load()
    w, h = img.size
    pts = [(x, y) for y in range(max(0, VIEW[1]), min(h, VIEW[3]), 2)
           for x in range(max(0, VIEW[0]), min(w, VIEW[2]), 2)
           if px[x, y][0] <= 12 and 101 <= px[x, y][1] <= 125 and px[x, y][2] >= 243]
    if len(pts) < 100:
        return None
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    if max(xs) - min(xs) > 200 or max(ys) - min(ys) > 80:
        return None
    return [(min(xs) + max(xs)) // 2, (min(ys) + max(ys)) // 2]


def dismiss_dialogs(agent, out_dir, name, timeout=6):
    """Click OK on the controller's privacy mode message boxes; returns how many were closed."""
    closed, deadline = 0, time.time() + timeout
    while time.time() < deadline:
        shot = os.path.join(out_dir, f"{name}-dialog.png")
        agent("shot", path=shot)
        with Image.open(shot) as img:
            at = find_button(img)
        # It shows the host's desktop before the marker is up; keep nothing of it in the artifacts.
        os.remove(shot)
        if at:
            agent("click", x=at[0], y=at[1])
            closed += 1
            time.sleep(0.8)
            continue
        if closed:
            break
        time.sleep(0.5)
    return closed


def find(img, colour):
    """Centroid of the colour's pixels inside the controller's view, or None."""
    px = img.convert("RGB").load()
    w, h = img.size
    xs = ys = n = 0
    x0, y0, x1, y1 = w, h, 0, 0
    for y in range(max(0, VIEW[1]), min(h, VIEW[3]), 2):
        for x in range(max(0, VIEW[0]), min(w, VIEW[2]), 2):
            r, g, b = px[x, y]
            hit = (r > 170 and g < 90 and b < 90) if colour == "red" else (b > 170 and r < 90 and g < 90)
            if hit:
                xs += x
                ys += y
                n += 1
                x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
    if n < 100 or x1 - x0 > 400 or y1 - y0 > 400:
        return None
    return [round(xs / n), round(ys / n)]


def measure(agent, out_dir, name, display):
    """Show the marker on `display`, put the controller's pointer on each square, return results."""
    x, y = display["pos"]
    w, h = (int(v) for v in display["mode"].split("x"))
    marker = subprocess.Popen([sys.executable, os.path.join(HERE, "marker.py"), str(x), str(y), str(w), str(h)])
    res = {"display": display["mode"], "squares": {}}
    try:
        time.sleep(3.5)
        agent("move", x=10, y=10)
        found = {}
        for i in range(4):
            shot = os.path.join(out_dir, f"{name}.png")
            agent("shot", path=shot)
            img = Image.open(shot)
            found = {c: find(img, c) for c in ("red", "blue")}
            if all(found.values()):
                break
            time.sleep(1.5)
        res["seen"] = found
        expect = {"red": [x + int(w * 0.75), y + int(h * 0.75)], "blue": [x + int(w * 0.25), y + int(h * 0.25)]}
        for c, at in found.items():
            if not at:
                res["squares"][c] = {"error": "not visible in the controller"}
                continue
            for tries in range(1, 4):
                if tries > 1:
                    agent("window", title="127.0.0.1")
                    time.sleep(0.5)
                before = INJECTED["n"]
                t0 = time.time()
                agent("move", x=at[0] + 3, y=at[1] + 3)
                time.sleep(0.2)
                local = agent("move", x=at[0], y=at[1])["pos"]
                got = settled_injected(before)
                print(f"  {c} try {tries}: controller pointer {local}, injected moves {INJECTED['n'] - before}, "
                      f"last {INJECTED['pt']} after {INJECTED['t'] - t0:.2f} s, GetCursorPos {host_cursor()}", flush=True)
                if got:
                    break
            if not got:
                res["squares"][c] = {"error": "no pointer move reached the host", "tries": tries}
                continue
            off = [got[0] - expect[c][0], got[1] - expect[c][1]]
            res["squares"][c] = {"expected": expect[c], "injected": got, "get_cursor_pos": host_cursor(),
                                 "offset": off, "tries": tries,
                                 "ok": abs(off[0]) <= TOLERANCE and abs(off[1]) <= TOLERANCE}
        agent("move", x=10, y=10)
    finally:
        marker.kill()
    res["ok"] = all(s.get("ok") for s in res["squares"].values()) and len(res["squares"]) == 2
    return res


def toggle(agent):
    return agent("keys", mods=[VK_CONTROL, VK_MENU, VK_SHIFT], vk=VK_V)


def log_lines(t0, t1):
    pat = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+) \+00:00\]")
    keep = re.compile(r"e2e: |video_service.rs:\d+\] (Display width|switch|#displays|Try create)|Displays changed|Error of monitor")
    lines = []
    for f in sorted(glob.glob(os.path.join(LOG_DIR, "**", "*.log"), recursive=True)):
        with open(f, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                m = pat.match(line)
                if not m or not keep.search(line):
                    continue
                t = datetime.datetime.strptime(m.group(1)[:26], "%Y-%m-%d %H:%M:%S.%f").replace(tzinfo=datetime.timezone.utc)
                if t0 <= t <= t1:
                    lines.append(line.rstrip())
    return lines


def main():
    variant, out_dir, shared, attempts = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
    os.makedirs(out_dir, exist_ok=True)
    agent = Agent(shared)
    results, failures = [], []

    def check(ok, what):
        print(f"{'PASS' if ok else 'FAIL'} {what}", flush=True)
        if not ok:
            failures.append(what)

    watch_injected_moves()
    start = active()
    print("host at start:", json.dumps(start), flush=True)
    physical = next(d for d in start if d["primary"])
    exe = os.path.join(os.environ["ProgramFiles"], "RustDesk", "rustdesk.exe")
    agent("launch", argv=[exe, "--connect", "127.0.0.1", "--password", os.environ["RD_PW"]])
    win = None
    for _ in range(60):
        time.sleep(1)
        win = agent("window", title="127.0.0.1")
        if win.get("found"):
            break
    print("controller window:", json.dumps(win), flush=True)
    if not win or not win.get("found"):
        agent("shot", path=os.path.join(out_dir, "no-window.png"))
        check(False, "controller window opened")
        return 1
    time.sleep(10)
    win = agent("window", title="127.0.0.1")
    left, top, right, bottom = win["rect"]
    # Below the session toolbar, whose close button is red.
    VIEW[:] = [max(0, left) + 8, max(0, top) + 100, right - 8, bottom - 8]
    print("controller view:", VIEW, flush=True)

    control = measure(agent, out_dir, "control", physical)
    print("control (privacy off):", json.dumps(control), flush=True)
    check(control["ok"], "control: pointer lands on the squares before privacy mode")
    if not control["ok"]:
        return 1

    for i in range(1, attempts + 1):
        name = f"attempt{i:02d}"
        # A random phase against the 1 fps capture loop.
        time.sleep(random.uniform(0, 1.2))
        t_on = now()
        k = toggle(agent)
        on = wait_layout(lambda a: len(a) == 1 and a[0]["amyuni"] and a[0]["mode"] == "1920x1080")
        r = {"attempt": i, "key_foreground": k.get("foreground"), "privacy_on": bool(on)}
        r["dialogs_on"] = dismiss_dialogs(agent, out_dir, f"{name}-on")
        if on:
            time.sleep(2.5)
            r.update(measure(agent, out_dir, name, on[0]))
        t_off = now()
        toggle(agent)
        off = wait_layout(lambda a: any(d["primary"] and not d["amyuni"] for d in a))
        r["privacy_off"] = bool(off)
        r["dialogs_off"] = dismiss_dialogs(agent, out_dir, f"{name}-off")
        if off:
            time.sleep(2.5)
            r["after_off"] = measure(agent, out_dir, f"{name}-off", next(d for d in off if d["primary"]))
        r["log"] = log_lines(t_on, t_off)
        r["privacy_switch_logged"] = any("switch due to privacy mode changed" in l for l in r["log"])
        results.append(r)
        print(f"--- {name} (race: {not r['privacy_switch_logged']})\n{json.dumps({k2: v for k2, v in r.items() if k2 != 'log'})}", flush=True)
        for l in r["log"]:
            print("   ", l, flush=True)
        check(r["privacy_on"], f"{name}: privacy mode 2 turned on by the controller's shortcut")
        if r["privacy_on"]:
            check(r.get("ok", False), f"{name}: host cursor lands on the squares the controller shows "
                                      f"({ {c: s.get('offset', s.get('error')) for c, s in r['squares'].items()} })")
        check(r["privacy_off"], f"{name}: privacy mode 2 turned off")
        if not off:
            break
        a = r["after_off"]
        check(a["ok"], f"{name}: host cursor lands on the squares after privacy mode is off "
                       f"({ {c: s.get('offset', s.get('error')) for c, s in a['squares'].items()} })")

    agent("quit")
    with open(os.path.join(out_dir, "summary.json"), "w") as f:
        json.dump({"variant": variant, "control": control, "results": results, "failures": failures}, f, indent=1)
    races = [r["attempt"] for r in results if r.get("privacy_on") and not r["privacy_switch_logged"]]
    print(f"INFO attempts where no capture run logged a privacy mode switch (the race; the fix announces without a log line): {races}", flush=True)
    total = 1 + sum(3 + ("after_off" in r) for r in results)
    print(f"==== {variant}: {total - len(failures)}/{total} checks passed", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
