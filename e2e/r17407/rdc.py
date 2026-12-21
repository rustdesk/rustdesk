"""Minimal direct-IP RustDesk controller (from refs/e2e/arboard-bump-17736-harness rdproto.py) with a
reader thread, so the host never stalls on a full socket while the scenario runs helpers."""
import hashlib
import os
import secrets
import socket
import threading
import time

import message_pb2 as pb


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
    def __init__(self, name, port=21118):
        self.name = name
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.buf = b""
        self.lock = threading.Lock()
        self.cv = threading.Condition()
        self.events = []  # (time, kind, text) of everything but video/test_delay
        self.counts = {}
        self.closed = None
        self.reader = None

    def _need(self, n, deadline):
        while len(self.buf) < n:
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError
            self.sock.settimeout(left)
            chunk = self.sock.recv(1 << 20)
            if not chunk:
                raise EOFError("peer closed the connection")
            self.buf += chunk

    def recv(self, timeout):
        deadline = time.time() + timeout
        self._need(1, deadline)
        head_len = (self.buf[0] & 3) + 1
        self._need(head_len, deadline)
        n = int.from_bytes(self.buf[:head_len], "little") >> 2
        self._need(head_len + n, deadline)
        data = self.buf[head_len:head_len + n]
        self.buf = self.buf[head_len + n:]
        msg = pb.Message()
        msg.ParseFromString(data)
        kind = msg.WhichOneof("union")
        if kind == "test_delay" and not msg.test_delay.from_client:
            self.send(msg)
        return msg

    def send(self, msg):
        with self.lock:
            self.sock.sendall(frame(msg.SerializeToString()))

    def start_reader(self):
        def run():
            try:
                while True:
                    try:
                        msg = self.recv(1.0)
                    except TimeoutError:
                        continue
                    self._record(msg)
            except Exception as e:  # noqa: BLE001 - the reader ends with the connection
                with self.cv:
                    self.closed = f"{type(e).__name__}: {e}"
                    self.cv.notify_all()
        self.reader = threading.Thread(target=run, daemon=True)
        self.reader.start()

    def _record(self, msg):
        kind = msg.WhichOneof("union")
        if kind == "misc":
            kind = "misc." + str(msg.misc.WhichOneof("union"))
        with self.cv:
            self.counts[kind] = self.counts.get(kind, 0) + 1
            if kind == "misc.back_notification":
                bn = msg.misc.back_notification
                which = bn.WhichOneof("union")
                if which == "privacy_mode_state":
                    text = pb.BackNotification.PrivacyModeState.Name(bn.privacy_mode_state)
                else:
                    text = f"{which}={getattr(bn, which) if which else None}"
                if bn.details:
                    text += f" details={bn.details!r}"
                text += f" impl_key={bn.impl_key!r}"
                self.events.append((time.time(), kind, text))
            elif kind in ("misc.permission_info", "misc.close_reason", "misc.switch_display", "peer_info"):
                text = str(getattr(msg.misc, kind[5:]) if kind.startswith("misc.") else "").replace("\n", " ")
                if kind == "peer_info":
                    text = f"displays={len(msg.peer_info.displays)}"
                self.events.append((time.time(), kind, text[:200]))
            self.cv.notify_all()

    def mark(self):
        with self.cv:
            return len(self.events)

    def privacy_since(self, mark):
        with self.cv:
            return [e for e in self.events[mark:] if e[1] == "misc.back_notification"]

    def wait_privacy(self, mark, timeout):
        deadline = time.time() + timeout
        with self.cv:
            while True:
                got = [e for e in self.events[mark:] if e[1] == "misc.back_notification"]
                if got or self.closed:
                    return got
                left = deadline - time.time()
                if left <= 0:
                    return []
                self.cv.wait(left)

    def close(self):
        try:
            self.sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        self.sock.close()


def login(conn, platform="Mac OS"):
    while True:
        msg = conn.recv(30)
        if msg.WhichOneof("union") == "hash":
            break
    pw = os.environ["RD_PW"].encode()
    first = hashlib.sha256(pw + msg.hash.salt.encode()).digest()
    decoding = pb.SupportedDecoding(ability_vp8=1, prefer=pb.SupportedDecoding.VP8)
    conn.send(pb.Message(login_request=pb.LoginRequest(
        username="127.0.0.1", password=hashlib.sha256(first + msg.hash.challenge.encode()).digest(),
        my_id="e2eprobe", my_name="e2eprobe", session_id=secrets.randbits(63) + 1,
        version="1.5.5", my_platform=platform,
        option=pb.OptionMessage(supported_decoding=decoding, disable_audio=pb.OptionMessage.Yes))))
    deadline = time.time() + 30
    while True:
        msg = conn.recv(max(1, deadline - time.time()))
        if msg.WhichOneof("union") == "login_response":
            lr = msg.login_response
            return "error: " + lr.error if lr.WhichOneof("union") == "error" else "ok"


def toggle_privacy(conn, on, impl_key="privacy_mode_impl_macos"):
    conn.send(pb.Message(misc=pb.Misc(toggle_privacy_mode=pb.TogglePrivacyMode(impl_key=impl_key, on=on))))
