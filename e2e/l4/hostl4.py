"""L4 on a Windows host: an installed host (service as SYSTEM, its --server in this session) receives
clipboard messages from a protocol-level controller. The --server process decodes them
(connection.rs -> clipboard::update_clipboard); the CM is not on this path.

  python hostl4.py flood      the six cases of fix-decomp-harness, a fresh --server for each
  python hostl4.py legit      ordinary copies: text+HTML, a 1920x1080 image, the heaviest 8K copy
"""
import os
import socket
import subprocess
import re
import sys
import time

import psutil

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import l4lib as L  # noqa: E402
import wclip  # noqa: E402
import message_pb2 as pb  # noqa: E402
from rdproto import Conn, frame, login  # noqa: E402

CASES = [(1, 4, "text"), (4, 1, "text"), (4, 1, "rgba-bad"), (1, 4, "rgba-bad"), (1, 1, "text"), (1, 1, "rgba-bad")]


def sc(*args):
    subprocess.run(["sc.exe", *args], capture_output=True)


def server_pid(timeout=60):
    deadline = time.time() + timeout
    while time.time() < deadline:
        for p in psutil.process_iter(["pid", "name", "cmdline"]):
            cmd = p.info["cmdline"] or []
            if (p.info["name"] or "").lower() == "rustdesk.exe" and len(cmd) > 1 and cmd[1] == "--server":
                return p.info["pid"]
        time.sleep(0.5)
    return None


def listening():
    try:
        socket.create_connection(("127.0.0.1", 21118), timeout=1).close()
        return True
    except OSError:
        return False


def fresh_server():
    sc("stop", "RustDesk")
    time.sleep(3)
    for p in psutil.process_iter(["name"]):
        if (p.info["name"] or "").lower() == "rustdesk.exe":
            try:
                p.kill()
            except psutil.Error:
                pass
    time.sleep(3)
    sc("start", "RustDesk")
    if not L.wait_for(listening, 120, 1):
        return None
    pid = server_pid()
    time.sleep(5)
    return pid


def flood():
    for msgs, entries, fmt in CASES:
        pid = fresh_server()
        tag = f"L4-host-flood {msgs}x{entries} {fmt}"
        if not pid:
            L.emit(tag, {"error": "no --server"})
            continue
        wire, comp = L.flood_wire(msgs, entries, fmt)
        conn = Conn()
        st = login(conn, platform="Linux")
        conn.pump(3)
        marker = f"rt17760-before-{msgs}x{entries}-{fmt}"
        wclip.place_text(marker)
        conn.pump(2)
        drops0 = L.log_count(L.SYS_LOG)
        base = L.mem(pid)
        s = L.Sampler(pid)
        s.start()
        t0 = time.time()
        conn.sock.sendall(wire)
        conn.pump(15)
        s.stop.set()
        s.join()
        after = L.mem(pid)
        conn.close()
        size = L.text_size()
        out = {"login": st, "msgs": msgs, "entries": entries, "fmt": fmt, "decoded_per_entry_MiB": L.SIZE >> 20,
               "compressed_per_entry_B": comp, "wire_B": len(wire),
               "host_clipboard_text_bytes": size, "host_clipboard_unchanged": size == len(marker) * 2 + 2,
               "drop_lines_logged": L.log_count(L.SYS_LOG) - drops0}
        out.update(L.summarize(base, after, s.samples, t0))
        L.emit(tag, out)
        del wire


def legit():
    pid = fresh_server()
    conn = Conn()
    st = login(conn, platform="Linux")
    conn.pump(3)
    print(f"L4-host-legit-login: {st} server_pid_found={bool(pid)}", flush=True)
    text, html = L.rich_text()
    conn.send(L.msg_of([L.entry(text.encode(), pb.Text), L.entry(html.encode(), pb.Html)]))
    got = L.wait_for(lambda: (L.check_text(text, html) if (wclip.read_text() or "") == text else None), 30)
    L.emit("L4-host-legit text+html", {"text_B": len(text.encode()), "html_B": len(html.encode()),
                                        "result": got or L.check_text(text, html)})
    conn.pump(4)
    for label, img in (("image 1920x1080 photo", L.photo_rgba(1920, 1080, 3)),
                       ("image 7680x4320 noise (heaviest 8K: RGBA + PNG)", L.noise_rgba(7680, 4320, 8))):
        png = L.png_of(img)
        h, w = img.shape[:2]
        clips = [L.entry(img.tobytes(), pb.ImageRgba, w, h), L.entry(png, pb.ImagePng, w, h)]
        wire = frame(L.msg_of(clips).SerializeToString())
        wclip.place_text(f"rt17760-before-{w}x{h}")
        conn.pump(2)
        base = L.mem(pid)
        s = L.Sampler(pid, 0.02)
        s.start()
        fails0 = L.log_count(L.SYS_LOG, "Failed to set clipboard")
        seq0 = wclip.GetClipboardSequenceNumber()
        t0 = time.time()
        conn.sock.sendall(wire)
        changed = L.wait_seq(seq0, 90, lambda t: conn.pump(t))
        ok = changed and wclip.read_dib_size() == (w, h)
        conn.pump(8)
        s.stop.set()
        s.join()
        after = L.mem(pid)
        res = {"rgba_B": w * h * 4, "rgba_sent_B": len(clips[0].content), "rgba_compressed": clips[0].compress,
               "png_B": len(png), "png_compressed": clips[1].compress, "decoded_total_MiB": round((w * h * 4 + len(png)) / L.MiB, 1),
               "clipboard_changed": changed, "seen_on_clipboard": bool(ok),
               "set_failures_logged": L.log_count(L.SYS_LOG, "Failed to set clipboard") - fails0, "check": L.check_image(img, png)}
        m = L.summarize(base, after, s.samples, t0)
        res["host_memory"] = {k: m[k] for k in ("sampled_peak_wset_delta", "sampled_peak_private_delta", "private_held_after_15s")}
        L.emit(f"L4-host-legit {label}", res)
        conn.pump(3)
    conn.close()
    print("L4-host-legit-server-log:", L.log_tail(L.SYS_LOG, ["Dropping", "clipboard"], 10), flush=True)


def diag():
    """4 messages x 1 text entry (200 MiB each), twice: what is on the host clipboard afterwards, and the
    server's clipboard log lines for the case."""
    for rep in (1, 2):
        pid = fresh_server()
        wire, _comp = L.flood_wire(4, 1, "text")
        conn = Conn()
        login(conn, platform="Linux")
        conn.pump(3)
        marker = f"rt17760-diag-{rep}"
        wclip.place_text(marker)
        conn.pump(2)
        n0 = len(L.log_tail(L.SYS_LOG, ["clipboard", "Clipboard", "Dropping"], 100000))
        seq0 = wclip.GetClipboardSequenceNumber()
        conn.sock.sendall(wire)
        conn.pump(15)
        seq1 = wclip.GetClipboardSequenceNumber()
        open_fmts = wclip.formats()
        open_text = L.text_size()
        conn.close()
        time.sleep(3)
        lines = L.log_tail(L.SYS_LOG, ["clipboard", "Clipboard", "Dropping"], 100000)[n0:]
        L.emit(f"L4-host-diag 4x1 text #{rep}", {
            "sequence_changes": seq1 - seq0, "formats_before_close": open_fmts, "text_bytes_before_close": open_text,
            "formats_after_close": wclip.formats(), "text_bytes_after_close": L.text_size(),
            "server_log": [re.sub(r"^\[[0-9-]+ ([0-9:.]+)[0-9]{3} \+00:00\]", r"\1", l)[:200] for l in lines][-30:]})
        del wire


if __name__ == "__main__":
    {"flood": flood, "legit": legit, "diag": diag}[sys.argv[1]]()
