"""Direct-IP controller for the lock-after-session-end e2e on Windows and macOS runners.

usage: probe.py <mode>     (password from RD_PW, never argv)
  close  log in with "Lock after session end", receive 5 s, close the way the client does
  stall  the same login with a 4 KiB receive buffer and best quality, receive 3 s, then neither read
         nor write for 45 s (a client whose network is gone), then drop the connection (RST)
Prints one JSON line.
"""
import hashlib
import json
import os
import secrets
import socket
import struct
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
    def __init__(self, small):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        if small:
            self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
        self.sock.settimeout(10)
        self.sock.connect(("127.0.0.1", 21118))
        self.buf = b""
        self.bytes = 0
        self.frames = 0

    def _need(self, n, deadline):
        while len(self.buf) < n:
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError
            self.sock.settimeout(left)
            chunk = self.sock.recv(1 << 20)
            if not chunk:
                raise EOFError("peer closed the connection")
            self.bytes += len(chunk)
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
        kind = msg.WhichOneof("union")
        if kind == "test_delay" and not msg.test_delay.from_client:
            self.send(msg)
        elif kind == "video_frame":
            self.frames += 1
        return msg

    def send(self, msg):
        self.sock.sendall(frame(msg.SerializeToString()))

    def pump(self, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            try:
                self.recv(min(0.5, max(0.05, deadline - time.time())))
            except (TimeoutError, socket.timeout):
                pass


def main():
    mode = sys.argv[1]
    out = {"mode": mode}
    c = Conn(mode == "stall")
    try:
        while True:
            msg = c.recv(20)
            if msg.WhichOneof("union") == "hash":
                break
        first = hashlib.sha256(os.environ["RD_PW"].encode() + msg.hash.salt.encode()).digest()
        opt = pb.OptionMessage(lock_after_session_end=pb.OptionMessage.Yes,
                               disable_audio=pb.OptionMessage.Yes)
        if mode == "stall":
            opt.image_quality = pb.ImageQuality.Best
        c.send(pb.Message(login_request=pb.LoginRequest(
            username="127.0.0.1", password=hashlib.sha256(first + msg.hash.challenge.encode()).digest(),
            my_id="e2eprobe", my_name="e2eprobe", session_id=secrets.randbits(63) + 1, version="1.5.5",
            my_platform="Linux", option=opt)))
        deadline = time.time() + 30
        while True:
            msg = c.recv(max(1, deadline - time.time()))
            if msg.WhichOneof("union") == "login_response":
                lr = msg.login_response
                out["login"] = "error: " + lr.error if lr.WhichOneof("union") == "error" else "ok"
                break
        if out["login"] == "ok":
            if mode == "close":
                c.pump(5)
                c.send(pb.Message(misc=pb.Misc(close_reason="e2e done")))
                c.pump(1)
            else:
                c.pump(3)
                out["stall_from"] = time.strftime("%H:%M:%S")
                time.sleep(45)
                out["stall_to"] = time.strftime("%H:%M:%S")
                c.sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
    except Exception as e:  # report, do not hide
        out["error"] = f"{type(e).__name__}: {e}"
    out["frames"], out["bytes"] = c.frames, c.bytes
    c.sock.close()
    out["closed"] = time.strftime("%H:%M:%S")
    print(json.dumps(out), flush=True)


if __name__ == "__main__":
    main()
