"""Minimal direct-IP RustDesk controller for 127.0.0.1:21118 (password in RD_PW).

Records every clipboard and cliprdr message with the time it arrived."""
import hashlib
import os
import secrets
import socket
import time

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
    def __init__(self, port=21118, on_cliprdr=None):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.buf = b""
        self.clips = []    # (time, [Clipboard])
        self.cliprdr = []  # (time, kind, Cliprdr)
        self.on_cliprdr = on_cliprdr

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
        now = time.time()
        if kind == "test_delay" and not msg.test_delay.from_client:
            self.send(msg)
        elif kind == "multi_clipboards":
            self.clips.append((now, list(msg.multi_clipboards.clipboards)))
        elif kind == "clipboard":
            self.clips.append((now, [msg.clipboard]))
        elif kind == "cliprdr":
            ck = msg.cliprdr.WhichOneof("union")
            self.cliprdr.append((now, ck, msg.cliprdr))
            if self.on_cliprdr:
                self.on_cliprdr(self, ck, msg.cliprdr)
        return msg

    def send(self, msg):
        self.sock.sendall(frame(msg.SerializeToString()))

    def pump(self, seconds, until=None):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if until and until():
                return True
            try:
                self.recv(min(0.2, max(0.02, deadline - time.time())))
            except TimeoutError:
                pass
        return bool(until and until())

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def login(conn, file_transfer=False, platform="Windows"):
    while True:
        msg = conn.recv(30)
        if msg.WhichOneof("union") == "hash":
            break
    pw = os.environ["RD_PW"].encode()
    first = hashlib.sha256(pw + msg.hash.salt.encode()).digest()
    opt = pb.OptionMessage(
        supported_decoding=pb.SupportedDecoding(ability_vp8=1, prefer=pb.SupportedDecoding.VP8),
        disable_audio=pb.OptionMessage.Yes)
    if file_transfer:
        opt.enable_file_transfer = pb.OptionMessage.Yes
    conn.send(pb.Message(login_request=pb.LoginRequest(
        username="127.0.0.1", password=hashlib.sha256(first + msg.hash.challenge.encode()).digest(),
        my_id="e2eprobe", my_name="e2eprobe", session_id=secrets.randbits(63) + 1,
        version="1.5.5", my_platform=platform, option=opt)))
    deadline = time.time() + 30
    while True:
        msg = conn.recv(max(1, deadline - time.time()))
        if msg.WhichOneof("union") == "login_response":
            lr = msg.login_response
            return "error: " + lr.error if lr.WhichOneof("union") == "error" else "ok"


def content(c):
    # Streaming: some frames do not carry their content size in the header.
    return zstandard.ZstdDecompressor().decompressobj().decompress(c.content) if c.compress else c.content


def format_list(pairs):
    return pb.Message(cliprdr=pb.Cliprdr(format_list=pb.CliprdrServerFormatList(
        formats=[pb.CliprdrFormat(id=i, format=n) for i, n in pairs])))


def format_data_fail():
    return pb.Message(cliprdr=pb.Cliprdr(format_data_response=pb.CliprdrServerFormatDataResponse(
        msg_flags=2, format_data=b"")))


def clipboard_msg(fmt, data, width=0, height=0):
    """One clipboard item from the controller, zstd-compressed as RustDesk sends it."""
    c = pb.Clipboard(compress=True, content=zstandard.ZstdCompressor().compress(data), width=width,
                     height=height, format=fmt)
    return pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[c]))
