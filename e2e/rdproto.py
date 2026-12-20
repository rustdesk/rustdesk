"""Minimal direct-IP RustDesk controller: logs in to a local `rustdesk --server` with the password
in RD_PW and collects the clipboards the host sends. Portable (Windows and macOS)."""
import hashlib
import os
import secrets
import socket
import time

import numpy as np
import zstandard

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
    def __init__(self, port=21118):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.buf = b""
        self.clips = []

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
        elif kind == "multi_clipboards":
            self.clips.append(list(msg.multi_clipboards.clipboards))
        elif kind == "clipboard":
            self.clips.append([msg.clipboard])
        return msg

    def send(self, msg):
        self.sock.sendall(frame(msg.SerializeToString()))

    def pump(self, seconds, until=None):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if until and until():
                return True
            try:
                self.recv(min(0.5, max(0.05, deadline - time.time())))
            except TimeoutError:
                pass
        return bool(until and until())

    def send_clipboards(self, clips):
        self.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=clips)))


def login(conn, platform):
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


def content(c):
    return zstandard.ZstdDecompressor().decompress(c.content, max_output_size=1 << 28) if c.compress else c.content


def rgba_of(c):
    """The pixels of an ImageRgba clipboard as an (h, w, 4) array, or None."""
    data = content(c)
    if len(data) != c.width * c.height * 4:
        return None
    return np.frombuffer(data, np.uint8).reshape(c.height, c.width, 4)


def names(clips):
    return [[pb.ClipboardFormat.Name(c.format) for c in m] for m in clips]


def images(clips):
    return [c for m in clips for c in m if c.format in (pb.ImageRgba, pb.ImagePng, pb.ImageSvg)]
