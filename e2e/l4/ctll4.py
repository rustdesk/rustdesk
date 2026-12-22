"""L4 on a Windows controller: the Flutter controller (rustdesk.exe --connect 127.0.0.1:21200) receives
clipboard messages from a protocol-level host written here (direct IP, no rendezvous). The controller
process decodes them (io_loop.rs -> clipboard::update_clipboard).

  python ctll4.py EXE flood     the six cases of fix-decomp-harness, a fresh controller for each
  python ctll4.py EXE legit     ordinary copies: text+HTML, a 1920x1080 image, the heaviest 8K copy
"""
import os
import queue
import secrets
import socket
import subprocess
import sys
import threading
import time

import psutil

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import l4lib as L  # noqa: E402
import wclip  # noqa: E402
import message_pb2 as pb  # noqa: E402
from rdproto import frame  # noqa: E402

PORT = 21200
CASES = [(1, 4, "text"), (4, 1, "text"), (4, 1, "rgba-bad"), (1, 4, "rgba-bad"), (1, 1, "text"), (1, 1, "rgba-bad")]


class FakeHost:
    def __init__(self, sock):
        self.sock = sock
        self.lock = threading.Lock()
        self.q = queue.Queue()
        self.kinds = {}
        self.closed = None
        self.stop = threading.Event()
        threading.Thread(target=self._reader, daemon=True).start()

    def _exact(self, n):
        buf = bytearray()
        while len(buf) < n:
            c = self.sock.recv(min(n - len(buf), 1 << 20))
            if not c:
                raise EOFError("controller closed the connection")
            buf += c
        return bytes(buf)

    def _reader(self):
        try:
            while True:
                b0 = self._exact(1)
                hl = (b0[0] & 3) + 1
                head = b0 + (self._exact(hl - 1) if hl > 1 else b"")
                n = int.from_bytes(head, "little") >> 2
                msg = pb.Message()
                msg.ParseFromString(self._exact(n) if n else b"")
                k = msg.WhichOneof("union") or "empty"
                self.kinds[k] = self.kinds.get(k, 0) + 1
                self.q.put(msg)
        except Exception as e:  # noqa: BLE001
            self.closed = repr(e)
            self.q.put(None)

    def send(self, msg):
        self.send_raw(frame(msg.SerializeToString()))

    def send_raw(self, data):
        with self.lock:
            self.sock.sendall(data)

    def login(self, timeout=60):
        self.send(pb.Message(hash=pb.Hash(salt=secrets.token_hex(8), challenge=secrets.token_hex(8))))
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                msg = self.q.get(timeout=1)
            except queue.Empty:
                continue
            if msg is None:
                return f"closed: {self.closed}"
            if msg.WhichOneof("union") == "login_request":
                lr = msg.login_request
                pi = pb.PeerInfo(username="rtfake", hostname="rtfake", platform="Windows", version="1.5.5",
                                 displays=[pb.DisplayInfo(x=0, y=0, width=1280, height=720, name="rtfake",
                                                          online=True, scale=1.0)],
                                 current_display=0, features=pb.Features(privacy_mode=False),
                                 encoding=pb.SupportedEncoding(vp8=True))
                self.send(pb.Message(login_response=pb.LoginResponse(peer_info=pi)))
                threading.Thread(target=self._keepalive, daemon=True).start()
                return f"ok (controller version {lr.version}, platform {lr.my_platform})"
        return "timeout"

    def _keepalive(self):
        while not self.stop.is_set() and self.closed is None:
            try:
                self.send(pb.Message(test_delay=pb.TestDelay(time=int(time.time() * 1000), from_client=False)))
            except OSError:
                return
            time.sleep(1)

    def drain(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            try:
                self.q.get(timeout=max(0.05, end - time.time()))
            except queue.Empty:
                pass

    def close(self):
        self.stop.set()
        try:
            self.sock.close()
        except OSError:
            pass


def kill_rustdesk():
    for p in psutil.process_iter(["name"]):
        if (p.info["name"] or "").lower() == "rustdesk.exe":
            try:
                p.kill()
            except psutil.Error:
                pass
    time.sleep(3)


def controller_pid(peer_port):
    for c in psutil.net_connections(kind="tcp"):
        if c.laddr and c.laddr.port == peer_port and c.raddr and c.raddr.port == PORT and c.pid:
            return c.pid
    return None


def start_session(exe, srv, pw):
    kill_rustdesk()
    proc = subprocess.Popen([exe, "--connect", f"127.0.0.1:{PORT}", "--password", pw],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    srv.settimeout(120)
    try:
        sock, addr = srv.accept()
    except socket.timeout:
        return None, None, f"no connection (launcher exited={proc.poll()})"
    sock.settimeout(None)
    host = FakeHost(sock)
    st = host.login()
    host.drain(12)
    pid = controller_pid(addr[1])
    return host, pid, st


def flood(exe, srv, pw):
    for msgs, entries, fmt in CASES:
        tag = f"L4-ctl-flood {msgs}x{entries} {fmt}"
        host, pid, st = start_session(exe, srv, pw)
        if not host or not pid:
            L.emit(tag, {"error": st, "pid": pid})
            if host:
                host.close()
            continue
        wire, comp = L.flood_wire(msgs, entries, fmt)
        marker = f"rt17760-before-{msgs}x{entries}-{fmt}"
        wclip.place_text(marker)
        host.drain(3)
        drops0 = L.log_count(L.USER_LOG)
        base = L.mem(pid)
        s = L.Sampler(pid)
        s.start()
        t0 = time.time()
        host.send_raw(wire)
        host.drain(15)
        s.stop.set()
        s.join()
        after = L.mem(pid)
        size = L.text_size()
        out = {"login": st, "msgs": msgs, "entries": entries, "fmt": fmt, "decoded_per_entry_MiB": L.SIZE >> 20,
               "compressed_per_entry_B": comp, "wire_B": len(wire), "controller_alive": psutil.pid_exists(pid),
               "session_closed": host.closed, "controller_clipboard_text_bytes": size,
               "controller_clipboard_unchanged": size == len(marker) * 2 + 2,
               "drop_lines_logged": L.log_count(L.USER_LOG) - drops0}
        out.update(L.summarize(base, after, s.samples, t0))
        L.emit(tag, out)
        host.close()
        del wire
    kill_rustdesk()


def legit(exe, srv, pw):
    host, pid, st = start_session(exe, srv, pw)
    print(f"L4-ctl-legit-login: {st} controller_pid_found={bool(pid)} kinds={host.kinds if host else None}", flush=True)
    if not host or not pid:
        return
    text, html = L.rich_text()
    host.send(L.msg_of([L.entry(text.encode(), pb.Text), L.entry(html.encode(), pb.Html)]))
    got = L.wait_for(lambda: (L.check_text(text, html) if (wclip.read_text() or "") == text else None), 30)
    L.emit("L4-ctl-legit text+html", {"text_B": len(text.encode()), "html_B": len(html.encode()),
                                       "result": got or L.check_text(text, html)})
    host.drain(4)
    for label, img in (("image 1920x1080 photo", L.photo_rgba(1920, 1080, 3)),
                       ("image 7680x4320 noise (heaviest 8K: RGBA + PNG)", L.noise_rgba(7680, 4320, 8))):
        png = L.png_of(img)
        h, w = img.shape[:2]
        clips = [L.entry(img.tobytes(), pb.ImageRgba, w, h), L.entry(png, pb.ImagePng, w, h)]
        wire = frame(L.msg_of(clips).SerializeToString())
        wclip.place_text(f"rt17760-before-{w}x{h}")
        host.drain(2)
        base = L.mem(pid)
        s = L.Sampler(pid, 0.02)
        s.start()
        fails0 = L.log_count(L.USER_LOG, "Failed to set clipboard")
        seq0 = wclip.GetClipboardSequenceNumber()
        t0 = time.time()
        host.send_raw(wire)
        changed = L.wait_seq(seq0, 90, host.drain)
        ok = changed and wclip.read_dib_size() == (w, h)
        host.drain(8)
        s.stop.set()
        s.join()
        after = L.mem(pid)
        res = {"rgba_B": w * h * 4, "rgba_sent_B": len(clips[0].content), "rgba_compressed": clips[0].compress,
               "png_B": len(png), "png_compressed": clips[1].compress, "decoded_total_MiB": round((w * h * 4 + len(png)) / L.MiB, 1),
               "clipboard_changed": changed, "seen_on_clipboard": bool(ok),
               "set_failures_logged": L.log_count(L.USER_LOG, "Failed to set clipboard") - fails0, "check": L.check_image(img, png)}
        m = L.summarize(base, after, s.samples, t0)
        res["controller_memory"] = {k: m[k] for k in ("sampled_peak_wset_delta", "sampled_peak_private_delta", "private_held_after_15s")}
        L.emit(f"L4-ctl-legit {label}", res)
        host.drain(3)
    print(f"L4-ctl-legit-session: closed={host.closed} kinds={host.kinds}", flush=True)
    host.close()
    kill_rustdesk()
    print("L4-ctl-legit-log:", L.log_tail(L.USER_LOG, ["Dropping", "clipboard"], 10), flush=True)


if __name__ == "__main__":
    exe, which = sys.argv[1], sys.argv[2]
    pw = os.environ["RD_PW"]
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", PORT))
    srv.listen(4)
    {"flood": flood, "legit": legit}[which](exe, srv, pw)
