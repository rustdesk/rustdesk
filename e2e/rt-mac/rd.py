"""Shared helpers for the macOS retest: RustDesk framing, a direct-IP controller (adapted from
refs/e2e/fix-decomp-harness h/rdproto.py), a minimal fake host for a real controller, macOS process
memory (proc_pid_rusage), and the pasteboard reader (pbdump)."""
import ctypes
import hashlib
import json
import os
import queue
import secrets
import socket
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import message_pb2 as pb  # noqa: E402

SKIP = {"video_frame", "audio_frame", "cursor_data", "cursor_position", "cursor_id", "peer_info"}


def frame(data):
    n = len(data)
    if n <= 0x3F:
        head = (n << 2).to_bytes(1, "little")
    elif n <= 0x3FFF:
        head = ((n << 2) | 1).to_bytes(2, "little")
    elif n <= 0x3FFFFF:
        head = ((n << 2) | 2).to_bytes(3, "little")
    else:
        head = ((n << 2) | 3).to_bytes(4, "little")
    return head + data


class Conn:
    """A framed RustDesk stream. A reader thread drains it (video included), answers test_delay
    from the host side and queues the rest; sends are serialized by a lock."""

    def __init__(self, sock, answer_delay=True):
        self.sock = sock
        self.sock.settimeout(None)
        self.q = queue.Queue()
        self.lock = threading.Lock()
        self.closed = None
        self.counts = {}
        self.answer_delay = answer_delay
        threading.Thread(target=self._reader, daemon=True).start()

    @classmethod
    def connect(cls, host="127.0.0.1", port=21118):
        return cls(socket.create_connection((host, port), timeout=10))

    def _exact(self, n):
        buf = bytearray()
        while len(buf) < n:
            chunk = self.sock.recv(min(n - len(buf), 1 << 20))
            if not chunk:
                raise EOFError("peer closed the connection")
            buf += chunk
        return bytes(buf)

    def _reader(self):
        try:
            while True:
                b0 = self._exact(1)
                hl = (b0[0] & 3) + 1
                head = b0 + (self._exact(hl - 1) if hl > 1 else b"")
                n = int.from_bytes(head, "little") >> 2
                msg = pb.Message()
                msg.ParseFromString(self._exact(n))
                kind = msg.WhichOneof("union")
                self.counts[kind] = self.counts.get(kind, 0) + 1
                if kind == "test_delay" and self.answer_delay and not msg.test_delay.from_client:
                    self.send(msg)
                    continue
                if kind in SKIP or kind in ("clipboard", "multi_clipboards", "cliprdr"):
                    continue
                self.q.put(msg)
        except Exception as e:  # noqa: BLE001
            self.closed = repr(e)
            self.q.put(None)

    def send(self, msg):
        self.send_raw(frame(msg.SerializeToString()))

    def send_raw(self, data):
        with self.lock:
            self.sock.sendall(data)

    def wait(self, pred, timeout):
        deadline = time.time() + timeout
        while True:
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError
            try:
                m = self.q.get(timeout=left)
            except queue.Empty:
                raise TimeoutError
            if m is None:
                raise EOFError(self.closed)
            if pred(m):
                return m


def login(conn, platform="Linux"):
    """Log in to a local `RustDesk --server` with RD_PW; returns the LoginResponse."""
    m = conn.wait(lambda m: m.WhichOneof("union") == "hash", 30)
    pw = os.environ["RD_PW"].encode()
    first = hashlib.sha256(pw + m.hash.salt.encode()).digest()
    opt = pb.OptionMessage(
        supported_decoding=pb.SupportedDecoding(ability_vp8=1, prefer=pb.SupportedDecoding.VP8),
        disable_audio=pb.OptionMessage.Yes)
    conn.send(pb.Message(login_request=pb.LoginRequest(
        username="127.0.0.1", password=hashlib.sha256(first + m.hash.challenge.encode()).digest(),
        my_id="e2eprobe", my_name="e2eprobe", session_id=secrets.randbits(63) + 1,
        version="1.5.5", my_platform=platform, option=opt)))
    return conn.wait(lambda m: m.WhichOneof("union") == "login_response", 30).login_response


class FakeHost:
    """Just enough of a host for a real RustDesk controller connecting by direct IP with no key:
    hash, login response with one display, then a test_delay every second. Everything the
    controller sends is drained."""

    def __init__(self, port):
        self.srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(("127.0.0.1", port))
        self.srv.listen(1)
        self.conn = None

    def accept_and_login(self, timeout=120):
        self.srv.settimeout(timeout)
        sock, _ = self.srv.accept()
        self.conn = Conn(sock, answer_delay=False)
        self.conn.send(pb.Message(hash=pb.Hash(salt=secrets.token_hex(8), challenge=secrets.token_hex(8))))
        lr = self.conn.wait(lambda m: m.WhichOneof("union") == "login_request", 60).login_request
        pi = pb.PeerInfo(
            username="e2e", hostname="e2ehost", platform="Linux", version="1.5.5", current_display=0,
            displays=[pb.DisplayInfo(x=0, y=0, width=1024, height=768, name="e2e", online=True)],
            encoding=pb.SupportedEncoding(vp8=True))
        self.conn.send(pb.Message(login_response=pb.LoginResponse(peer_info=pi)))
        threading.Thread(target=self._ticks, daemon=True).start()
        return lr

    def _ticks(self):
        while self.conn.closed is None:
            try:
                self.conn.send(pb.Message(test_delay=pb.TestDelay(time=int(time.time() * 1000), from_client=False)))
            except OSError:
                return
            time.sleep(1)


# ---- macOS process memory -------------------------------------------------------------------

class _RusageV4(ctypes.Structure):
    _fields_ = [("ri_uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins", "wired_size",
        "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime",
        "child_user_time", "child_system_time", "child_pkg_idle_wkups", "child_interrupt_wkups",
        "child_pageins", "child_elapsed_abstime", "diskio_bytesread", "diskio_byteswritten",
        "cpu_time_qos_default", "cpu_time_qos_maintenance", "cpu_time_qos_background",
        "cpu_time_qos_utility", "cpu_time_qos_legacy", "cpu_time_qos_user_initiated",
        "cpu_time_qos_user_interactive", "billed_system_time", "serviced_system_time",
        "logical_writes", "lifetime_max_phys_footprint", "instructions", "cycles", "billed_energy",
        "serviced_energy", "interval_max_phys_footprint", "runnable_time")]


_libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)


def mem(pid):
    """Resident size, physical footprint and lifetime peak footprint of pid, in MiB."""
    ri = _RusageV4()
    if _libproc.proc_pid_rusage(int(pid), 4, ctypes.byref(ri)) != 0:
        raise OSError(ctypes.get_errno(), f"proc_pid_rusage({pid})")
    mib = 1 << 20
    return {"rss": ri.resident_size / mib, "footprint": ri.phys_footprint / mib,
            "peak_footprint": ri.lifetime_max_phys_footprint / mib}


class Sampler:
    """Samples mem(pid) every `every` seconds in a thread."""

    def __init__(self, pid, every=0.005):
        self.pid, self.every = pid, every
        self.samples = []
        self.stop_ev = threading.Event()
        self.th = threading.Thread(target=self._run, daemon=True)

    def _run(self):
        while not self.stop_ev.is_set():
            try:
                self.samples.append((time.time(), mem(self.pid)))
            except OSError:
                break
            time.sleep(self.every)

    def start(self):
        self.th.start()
        return self

    def stop(self):
        self.stop_ev.set()
        self.th.join()
        return self

    def peak(self, key):
        return max((s[1][key] for s in self.samples), default=0.0)


def r1(x):
    return round(x, 1)


# ---- pasteboard -----------------------------------------------------------------------------

PBDUMP = os.environ.get("PBDUMP", os.path.join(HERE, "pbdump"))
OWNER = "dyn.com.rustdesk.owner"


def pb_list():
    r = subprocess.run([PBDUMP, "list"], capture_output=True, text=True, timeout=120)
    try:
        return json.loads(r.stdout)
    except ValueError:
        return {"error": (r.stdout + r.stderr)[-300:], "changeCount": -1, "items": []}


def pb_save(uti, path):
    r = subprocess.run([PBDUMP, "save", uti, path], capture_output=True, text=True, timeout=300)
    return r.returncode == 0


def pb_types(listing):
    return [[t["type"] for t in it["types"]] for it in listing.get("items", [])]


def pb_find(listing, uti):
    for it in listing.get("items", []):
        for t in it["types"]:
            if t["type"] == uti:
                return t
    return None


def wait_pb_change(before, timeout, settle=1.5):
    """Wait until the general pasteboard's changeCount moves past `before`, then until it is
    stable for `settle` seconds. Returns (listing, seconds)."""
    t0 = time.time()
    while time.time() - t0 < timeout:
        cur = pb_list()
        if cur.get("changeCount", -1) not in (before, -1):
            time.sleep(settle)
            again = pb_list()
            if again.get("changeCount") == cur.get("changeCount"):
                return again, round(time.time() - t0, 1)
        time.sleep(0.5)
    return None, round(time.time() - t0, 1)


def sha(b):
    return hashlib.sha256(b).hexdigest()
