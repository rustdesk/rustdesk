"""Direct-IP controller for the #17647 macOS e2e: one session with "Lock after session end" on.

usage: probe.py <hold seconds> [lock-at seconds]
The RustDesk password comes from RD_PW, never argv. With lock-at, it sends the toolbar's
Lock Screen key at that second. With TYPE_A_AT=<s>, it types a plain `a` at that second instead.
Then it closes the socket, which the host sees as a reset.
"""
import hashlib
import json
import os
import secrets
import socket
import sys
import time

import message_pb2 as pb


def frame(data):
    n = len(data)
    for size, tag in ((0x3F, 0), (0x3FFF, 1), (0x3FFFFF, 2)):
        if n <= size:
            return ((n << 2) | tag).to_bytes(tag + 1, "little") + data
    return ((n << 2) | 3).to_bytes(4, "little") + data


class Conn:
    def __init__(self):
        self.sock = socket.create_connection(("127.0.0.1", 21118), timeout=10)
        self.buf = b""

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
        head = (self.buf[0] & 3) + 1
        self._need(head, deadline)
        n = int.from_bytes(self.buf[:head], "little") >> 2
        self._need(head + n, deadline)
        msg = pb.Message()
        msg.ParseFromString(self.buf[head:head + n])
        self.buf = self.buf[head + n:]
        if msg.WhichOneof("union") == "test_delay" and not msg.test_delay.from_client:
            self.send(msg)
        return msg

    def send(self, msg):
        self.sock.sendall(frame(msg.SerializeToString()))

    def pump(self, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            try:
                self.recv(min(0.5, max(0.05, deadline - time.time())))
            except TimeoutError:
                pass


def main():
    hold = float(sys.argv[1])
    lock_at = float(sys.argv[2]) if len(sys.argv) > 2 else 0
    out = {}
    c = Conn()
    try:
        while True:
            msg = c.recv(20)
            if msg.WhichOneof("union") == "hash":
                break
        first = hashlib.sha256(os.environ["RD_PW"].encode() + msg.hash.salt.encode()).digest()
        c.send(pb.Message(login_request=pb.LoginRequest(
            username="127.0.0.1", password=hashlib.sha256(first + msg.hash.challenge.encode()).digest(),
            my_id="e2eprobe", my_name="e2eprobe", session_id=secrets.randbits(63) + 1, version="1.5.5",
            my_platform="Linux",
            option=pb.OptionMessage(lock_after_session_end=pb.OptionMessage.Yes,
                                    disable_audio=pb.OptionMessage.Yes))))
        deadline = time.time() + 30
        while True:
            msg = c.recv(max(1, deadline - time.time()))
            if msg.WhichOneof("union") == "login_response":
                lr = msg.login_response
                out["login"] = "error: " + lr.error if lr.WhichOneof("union") == "error" else "ok"
                if lr.WhichOneof("union") == "peer_info":
                    out["peer"] = f"{lr.peer_info.platform} {lr.peer_info.version}"
                break
        if out["login"] == "ok":
            t0 = time.time()
            type_at = float(os.environ.get("TYPE_A_AT", 0))
            if type_at:
                c.pump(type_at)
                for down in (True, False):
                    c.send(pb.Message(key_event=pb.KeyEvent(chr=ord("a"), down=down, mode=pb.KeyboardMode.Legacy)))
                    c.pump(0.1)
                out["a_typed_at"] = round(time.time() - t0, 1)
                lock_at = type_at + 0.2
            elif lock_at:
                c.pump(lock_at)
                c.send(pb.Message(key_event=pb.KeyEvent(control_key=pb.ControlKey.LockScreen, down=True,
                                                        mode=pb.KeyboardMode.Legacy)))
                out["lock_screen_sent_at"] = round(time.time() - t0, 1)
            c.pump(hold - lock_at)
    except Exception as e:  # report, do not hide
        out["error"] = f"{type(e).__name__}: {e}"
    c.sock.close()
    out["closed"] = time.strftime("%H:%M:%S")
    print(json.dumps(out), flush=True)


if __name__ == "__main__":
    main()
