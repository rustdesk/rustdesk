"""(a) Does a CM start ever destroy the file clipboard context before its window thread is up?

Real setup: file transfer is turned off in the service's (SYSTEM) config, while the user's own config
keeps the default. The CM's start_ipc then creates the context from the user's config, and the CM's
option sync destroys it as soon as it hears the service's state. If the destroy comes before the
context's clipboard thread has created its window, uninit_cliprdr waits forever and the line
"clipboard context for file transfer destroyed." never appears.

  python a.py <trials>

Per trial: log in (the service starts a CM), wait up to 10 s for both log lines, log out, end the CM.
"""
import ctypes
import ctypes.wintypes as wt
import datetime
import glob
import os
import re
import statistics
import sys
import time

import psutil

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from rdproto import Conn, login  # noqa: E402

USER_LOG = os.path.expandvars(r"%APPDATA%\RustDesk\log")
CREATED = "clipboard context for file transfer created"
DESTROYED = "clipboard context for file transfer destroyed"
TS = re.compile(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)")

user32 = ctypes.WinDLL("user32", use_last_error=True)
EnumWindowsProc = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)


def log_files():
    return glob.glob(os.path.join(USER_LOG, "**", "*.log"), recursive=True)


def lines_since(t0):
    """Log lines stamped at or after t0 (naive UTC). Each CM start renames the previous log file, so
    lines are picked by time, not by file offset."""
    out = []
    for p in log_files():
        try:
            with open(p, "rb") as f:
                for line in f.read().decode("utf-8", "replace").splitlines():
                    t = stamp(line)
                    if t and t >= t0:
                        out.append(line)
        except OSError:
            pass
    return out


def stamp(line):
    m = TS.search(line)
    return datetime.datetime.strptime(m.group(1)[:26], "%Y-%m-%d %H:%M:%S.%f") if m else None


def cms():
    out = []
    for p in psutil.process_iter(["pid", "name", "cmdline"]):
        cmd = p.info["cmdline"] or []
        if (p.info["name"] or "").lower() == "rustdesk.exe" and len(cmd) > 1 and cmd[1] == "--cm":
            out.append(p)
    return out


def cliprdr_windows(pid):
    found = []

    def cb(hwnd, _):
        p = wt.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(p))
        if p.value == pid:
            buf = ctypes.create_unicode_buffer(64)
            user32.GetClassNameW(hwnd, buf, 64)
            if buf.value == "ClipboardHiddenMessageProcessor":
                found.append(hwnd)
        return True

    user32.EnumWindows(EnumWindowsProc(cb), 0)
    return len(found)


def end_cms():
    for p in cms():
        try:
            p.kill()
        except psutil.Error:
            pass
    deadline = time.time() + 10
    while cms() and time.time() < deadline:
        time.sleep(0.2)


def main():
    trials = int(sys.argv[1])
    gaps, stuck, missing, failed = [], [], [], 0
    end_cms()
    for i in range(1, trials + 1):
        start = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        try:
            conn = Conn()
            status = login(conn)
        except Exception as e:  # noqa: BLE001
            print(f"A-trial {i}: login failed: {e}", flush=True)
            failed += 1
            end_cms()
            time.sleep(2)
            continue
        created = destroyed = None
        deadline = time.time() + 10
        while time.time() < deadline:
            conn.pump(0.25)
            lines = lines_since(start)
            created = next((stamp(l) for l in lines if CREATED in l), None)
            destroyed = next((stamp(l) for l in lines if DESTROYED in l), None)
            if created and destroyed:
                break
        pids = [p.pid for p in cms()]
        if created and destroyed:
            gap = (destroyed - created).total_seconds() * 1000
            gaps.append(gap)
            print(f"A-trial {i}: login={status} created->destroyed {gap:.1f} ms", flush=True)
        elif created:
            windows = sum(cliprdr_windows(pid) for pid in pids)
            conn.pump(10)
            later = any(DESTROYED in l for l in lines_since(start))
            stuck.append(i)
            print(f"A-trial {i}: login={status} created, no destroy after 20 s (destroy later: {later}); "
                  f"cm alive={bool(pids)} cliprdr windows={windows}", flush=True)
        else:
            missing.append(i)
            print(f"A-trial {i}: login={status} no 'created' line (destroyed={bool(destroyed)}) cm={bool(pids)}", flush=True)
        conn.close()
        end_cms()
        time.sleep(1)
    if gaps:
        print(f"A-summary: trials={trials} toggles={len(gaps)} stuck={len(stuck)} {stuck} no_create={len(missing)} "
              f"login_failed={failed} gap_ms min={min(gaps):.1f} median={statistics.median(gaps):.1f} "
              f"max={max(gaps):.1f} under_50ms={sum(g < 50 for g in gaps)}", flush=True)
    else:
        print(f"A-summary: trials={trials} toggles=0 stuck={len(stuck)} {stuck} no_create={len(missing)} "
              f"login_failed={failed}", flush=True)


if __name__ == "__main__":
    main()
