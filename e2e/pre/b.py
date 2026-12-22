"""(b) Service host: what does the controller get for a large image whose raw frame from the CM takes
longer than 1 s?

The SYSTEM --server asks the CM for the clipboard; the CM answers with a small reply and then one raw
frame with the image bytes. To make that raw frame take over 1 s without changing the code, the
--server process is suspended for 1.5 s once it has started reading the raw frame (seen as its I/O read
count rising by more than 2 MB after the image was placed). This is artificial, like suspending the CM
in the W2 test.

  python b.py

Prints one line per change with what the controller received (format, size, bytes).
"""
import glob
import os
import struct
import sys
import threading
import time
import uuid

import numpy as np
import psutil

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import wclip  # noqa: E402
from rdproto import Conn, content, login  # noqa: E402

import message_pb2 as pb  # noqa: E402

SYS_LOG = r"C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\log"
RAW_LINE = "Failed to get raw clipboard data"
CM_LINE = "Failed to read clipboard from cm"
RUN = uuid.uuid4().hex[:6]


def server_lines():
    out = []
    for path in glob.glob(os.path.join(SYS_LOG, "**", "*.log"), recursive=True):
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                out.extend(line.rstrip() for line in f if "clipboard" in line.lower())
        except OSError:
            pass
    return out


def server_proc():
    for p in psutil.process_iter(["pid", "name", "cmdline", "username"]):
        cmd = p.info["cmdline"] or []
        if (p.info["name"] or "").lower() == "rustdesk.exe" and len(cmd) > 1 and cmd[1] == "--server":
            return p
    return None


def noise_dib(w, h, seed):
    rng = np.random.default_rng(seed)
    img = rng.integers(0, 256, size=(h, w, 4), dtype=np.uint8)
    img[:, :, 3] = 255
    px = img.tobytes()
    head = struct.pack("<IiiHHIIiiII", 40, w, h, 1, 32, 0, len(px), 0, 0, 0, 0)
    return head + px


def describe(items):
    out = []
    for c in items:
        if c.format == pb.Text:
            out.append("text " + content(c).decode("utf-8", "replace")[-12:])
        elif c.format in (pb.ImageRgba, pb.ImagePng):
            try:
                n = len(content(c))
            except Exception as e:  # noqa: BLE001
                n = f"undecodable ({e})"
            out.append(f"{pb.ClipboardFormat.Name(c.format)} {c.width}x{c.height} wire={len(c.content)}B "
                       f"compress={c.compress} decoded={n}B")
        else:
            out.append(pb.ClipboardFormat.Name(c.format))
    return out


class Stall(threading.Thread):
    """Suspends the --server for `hold` s once its read count passes base + threshold."""

    def __init__(self, proc, threshold=2 << 20, hold=1.5, limit=20.0):
        super().__init__(daemon=True)
        self.proc, self.threshold, self.hold, self.limit = proc, threshold, hold, limit
        self.base = proc.io_counters().read_bytes
        self.result = "not applied (raw read never passed the threshold)"

    def run(self):
        deadline = time.time() + self.limit
        while time.time() < deadline:
            delta = self.proc.io_counters().read_bytes - self.base
            if delta > self.threshold:
                self.proc.suspend()
                time.sleep(self.hold)
                self.proc.resume()
                self.result = f"suspended {self.hold} s after {delta / 1e6:.1f} MB read"
                return
            time.sleep(0.0005)


def main():
    conn = Conn()
    print(f"B-start: run={RUN} login={login(conn)} my_session={wclip.my_session()}", flush=True)
    conn.pump(5)
    proc = server_proc()
    print(f"B-server: pid={proc.pid if proc else None} session={wclip.session_of(proc.pid) if proc else None}", flush=True)
    steps = [("text", "A"), ("image", (3840, 2160, False)), ("text", "B"),
             ("image", (3840, 2160, True)), ("text", "C"),
             ("image", (5120, 2880, True)), ("text", "D"),
             ("image", (3840, 2160, True)), ("text", "E")]
    for k, (kind, arg) in enumerate(steps):
        n0 = len(server_lines())
        mark = len(conn.clips)
        note = ""
        if kind == "text":
            label = arg
            wclip.place_text(f"r17407-{RUN}-{label}")
            conn.pump(4)
        else:
            w, h, stall = arg
            label = f"IMG{w}x{h}{'-stalled' if stall else ''}"
            dib = noise_dib(w, h, k)
            st = Stall(proc) if stall else None
            if st:
                st.start()
            wclip.place(wclip.CF_DIB, dib)
            conn.pump(25)
            if st:
                st.join()
                note = st.result
        new = server_lines()[n0:]
        got = [describe(items) for _, items in conn.clips[mark:]]
        print(f"B-change {label}: received={got} raw_timeouts_logged={sum(RAW_LINE in l for l in new)} "
              f"cm_read_errors_logged={sum(CM_LINE in l for l in new)} {note}", flush=True)
    conn.close()
    print("B-server-log (clipboard lines, last 20):", flush=True)
    for line in server_lines()[-20:]:
        print("    " + line[:260], flush=True)


if __name__ == "__main__":
    main()
