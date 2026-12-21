"""Minimal direct-IP RustDesk controller, adapted from e2e/rdproto.py of
refs/e2e/arboard-bump-17736-harness: a reader thread drains the host's stream (video included),
answers test_delay, and queues the rest; sends are serialized by a lock."""
import hashlib
import os
import queue
import secrets
import socket
import sys
import threading
import time

sys.path.insert(0, "/e2e")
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
    def __init__(self, host="127.0.0.1", port=21118):
        self.sock = socket.create_connection((host, port), timeout=10)
        self.sock.settimeout(None)
        self.q = queue.Queue()
        self.lock = threading.Lock()
        self.handlers = []
        self.closed = None
        self.counts = {}
        threading.Thread(target=self._reader, daemon=True).start()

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
                if kind == "test_delay" and not msg.test_delay.from_client:
                    self.send(msg)
                    continue
                if any(h(msg) for h in self.handlers):
                    continue
                if kind in SKIP:
                    continue
                self.q.put(msg)
        except Exception as e:  # noqa: BLE001
            self.closed = repr(e)
            self.q.put(None)

    def send(self, msg):
        data = frame(msg.SerializeToString())
        with self.lock:
            self.sock.sendall(data)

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


def login(conn, platform="Linux", file_transfer=False, version="1.5.5", peer_info=None):
    """Returns the LoginResponse. peer_info, if a list, receives the PeerInfo of a successful login."""
    m = conn.wait(lambda m: m.WhichOneof("union") == "hash", 30)
    pw = os.environ["RD_PW"].encode()
    first = hashlib.sha256(pw + m.hash.salt.encode()).digest()
    opt = pb.OptionMessage(
        supported_decoding=pb.SupportedDecoding(ability_vp8=1, prefer=pb.SupportedDecoding.VP8),
        disable_audio=pb.OptionMessage.Yes)
    if file_transfer:
        opt.enable_file_transfer = pb.OptionMessage.Yes
    conn.send(pb.Message(login_request=pb.LoginRequest(
        username="127.0.0.1", password=hashlib.sha256(first + m.hash.challenge.encode()).digest(),
        my_id="e2eprobe", my_name="e2eprobe", session_id=secrets.randbits(63) + 1,
        version=version, my_platform=platform, option=opt)))
    m = conn.wait(lambda m: m.WhichOneof("union") == "login_response", 30)
    return m.login_response


def mem(pid):
    """VmRSS and VmHWM of pid, in MiB."""
    out = {}
    with open(f"/proc/{pid}/status") as f:
        for line in f:
            k, _, v = line.partition(":")
            if k in ("VmRSS", "VmHWM"):
                out[k] = int(v.split()[0]) / 1024
    return out
