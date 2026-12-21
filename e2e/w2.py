"""W2: installed host (--service as SYSTEM, the --server reads the clipboard through the CM).
What does the controller receive for each host clipboard change when one CM read takes > 800 ms?

  python w2.py image     A, then photo-like images of rising size until the --server logs a CM read
                         timeout, then B, C, D, E; then a reconnect and F
  python w2.py suspend   A, then S while the CM process is suspended for 2 s (artificial), then
                         B, C, D, E; then a reconnect and F

Prints "W2-<case>-change <label>: received [...]" for every change and a JSON timeline at the end.
"""
import glob
import hashlib
import json
import os
import sys
import time
import uuid

import psutil

import wclip
from rdproto import Conn, clipboard_msg, content, login

import message_pb2 as pb

SYS_LOG = r"C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\log"
TIMEOUT_LINE = "Failed to read clipboard from cm"
GAP = 4.0
SIZES = [(3840, 2160), (5760, 3240), (7680, 4320), (9600, 5400)]
RUN = uuid.uuid4().hex[:6]


def server_log_lines():
    out = []
    for path in glob.glob(os.path.join(SYS_LOG, "**", "*.log"), recursive=True):
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                out.extend(line.rstrip() for line in f if "clipboard" in line.lower())
        except OSError:
            pass
    return out


def timeouts():
    return sum(1 for line in server_log_lines() if TIMEOUT_LINE in line)


def describe(c):
    fmt = pb.ClipboardFormat.Name(c.format)
    if c.format == pb.Text:
        return content(c).decode("utf-8", "replace")
    if c.format in (pb.ImageRgba, pb.ImagePng):
        data = content(c)
        return f"{fmt} {c.width}x{c.height} {len(data)}B"
    return fmt


def label_of(items):
    """Map a received multi_clipboards to the change label it carries."""
    labels = []
    for c in items:
        d = describe(c)
        if c.format == pb.Text and d.startswith(f"r17407-{RUN}-"):
            labels.append(d.split("-")[2])
        elif c.format in (pb.ImageRgba, pb.ImagePng):
            w, h = c.width, c.height
            labels.append(f"IMG{w}x{h}" if w else d)
        else:
            labels.append(d[:40])
    return "+".join(labels)


class Case:
    def __init__(self, name):
        self.name = name
        self.changes = []  # (t, label, note)
        self.conns = []

    def connect(self):
        conn = Conn()
        status = login(conn)
        print(f"W2-{self.name}-login: {status}", flush=True)
        conn.pump(5)
        self.conns.append(conn)
        return conn

    def text(self, conn, label, wait=GAP):
        t = time.time()
        ok = wclip.place_text(f"r17407-{RUN}-{label}")
        self.changes.append((t, label, f"text placed={ok}"))
        conn.pump(wait)

    def image(self, conn, w, h, wait=8.0):
        dib = wclip.photo_like_dib(w, h, w)
        t0 = timeouts()
        t = time.time()
        ok = wclip.place(wclip.CF_DIB, dib)
        label = f"IMG{w}x{h}"
        conn.pump(wait)
        hit = timeouts() - t0
        self.changes.append((t, label, f"CF_DIB {len(dib)}B placed={ok} cm_read_timeouts_logged={hit}"))
        return hit

    def report(self):
        recv = []
        for i, conn in enumerate(self.conns):
            for t, items in conn.clips:
                recv.append((t, i, label_of(items)))
        recv.sort()
        changes = sorted(self.changes)
        timeline = []
        for k, (t, label, note) in enumerate(changes):
            end = changes[k + 1][0] if k + 1 < len(changes) else float("inf")
            got = [(lab, round(rt - t, 2), f"session{ci}") for rt, ci, lab in recv if t <= rt < end]
            ok = "OK" if [g[0] for g in got] == [label] else "MISMATCH"
            print(f"W2-{self.name}-change {label}: {ok} received={got} ({note})", flush=True)
            timeline.append({"label": label, "note": note, "received": got})
        before = [(lab, f"session{ci}") for rt, ci, lab in recv if not changes or rt < changes[0][0]]
        print(f"W2-{self.name}-received-before-first-change: {before}", flush=True)
        print(f"W2-{self.name}-timeline-json: {json.dumps(timeline)}", flush=True)


def case_normal():
    """Ordinary copies, both directions, three rounds; nothing slow."""
    case = Case("normal")
    conn = case.connect()
    for r, (w, h) in enumerate([(1920, 1080), (1280, 720), (1600, 900)], 1):
        case.text(conn, f"T{r}")
        case.image(conn, w, h, wait=GAP)
    case.report()
    for r, (w, h) in enumerate([(640, 480), (800, 600), (1024, 768)], 1):
        token = f"r17407-{RUN}-c2h{r}"
        conn.send(clipboard_msg(pb.Text, token.encode()))
        got, deadline = None, time.time() + 10
        while time.time() < deadline:
            conn.pump(0.5)
            got = wclip.read_text()
            if got == token:
                break
        print(f"W2-normal-c2h-text{r}: {'OK' if got == token else 'MISMATCH'} host_text={got!r:.60}", flush=True)
        rgba = bytes([r * 40, 90, 200, 255]) * (w * h)
        conn.send(clipboard_msg(pb.ImageRgba, rgba, w, h))
        size, deadline = None, time.time() + 10
        while time.time() < deadline:
            conn.pump(0.5)
            size = wclip.read_dib_size()
            if size == (w, h):
                break
        print(f"W2-normal-c2h-image{r}: {'OK' if size == (w, h) else 'MISMATCH'} sent={w}x{h} host_dib={size}", flush=True)
    conn.close()


def cm_processes():
    me = psutil.Process().username()
    out = []
    for p in psutil.process_iter(["pid", "name", "cmdline", "username"]):
        cmd = p.info["cmdline"] or []
        if (p.info["name"] or "").lower() == "rustdesk.exe" and len(cmd) > 1 and cmd[1] == "--cm":
            out.append(p)
    return out, me


def case_image():
    case = Case("image")
    conn = case.connect()
    case.text(conn, "A")
    hit_size = None
    for w, h in SIZES:
        if case.image(conn, w, h):
            hit_size = (w, h)
            break
    print(f"W2-image-slow-change: {'CM read timeout logged at ' + str(hit_size) if hit_size else 'no CM read timeout up to ' + str(SIZES[-1])}", flush=True)
    for label in "BCDE":
        case.text(conn, label)
    conn.pump(15)
    conn.close()
    time.sleep(3)
    conn2 = case.connect()
    case.text(conn2, "F", wait=6)
    conn2.close()
    case.report()
    return hit_size


def case_suspend():
    case = Case("suspend")
    conn = case.connect()
    case.text(conn, "A")
    cms, me = cm_processes()
    print(f"W2-suspend-cm-processes: {[(p.pid, wclip.session_of(p.pid), p.info['username']) for p in cms]} me={me}", flush=True)
    t0 = timeouts()
    for p in cms:
        p.suspend()
    t = time.time()
    ok = wclip.place_text(f"r17407-{RUN}-S")
    case.changes.append((t, "S", f"text placed={ok} with the CM suspended for 2 s"))
    conn.pump(2.0)
    for p in cms:
        p.resume()
    conn.pump(GAP - 2.0)
    print(f"W2-suspend-cm-read-timeouts-logged: {timeouts() - t0}", flush=True)
    for label in "BCDE":
        case.text(conn, label)
    conn.pump(10)
    conn.close()
    time.sleep(3)
    conn2 = case.connect()
    case.text(conn2, "F", wait=6)
    conn2.close()
    case.report()


def main():
    which = sys.argv[1]
    print(f"W2-{which}-start: my_session={wclip.my_session()} run={RUN}", flush=True)
    n0 = len(server_log_lines())
    if which == "image":
        case_image()
    elif which == "normal":
        case_normal()
    else:
        case_suspend()
    lines = server_log_lines()[n0:]
    print(f"W2-{which}-server-log (clipboard lines during the case, last 30):", flush=True)
    for line in lines[-30:]:
        print("    " + line[:300], flush=True)


if __name__ == "__main__":
    main()
