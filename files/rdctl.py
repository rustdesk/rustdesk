#!/usr/bin/env python3
"""Direct-IP RustDesk controller for the lock-after-session-end e2e.

usage: rdctl.py <host> <port> <out dir>    (password from RD_PW, never argv)
Reads commands from stdin, one per line, and prints "DONE <n> <cmd>" after each:
  login [lock] [small] [best]  log in (lock: ask for lock after session end; small: 4 KiB receive
                 buffer; best: best image quality)
  rst            drop the connection the way a crashed client does (RST)
  stall SECONDS  stop reading and sending, as a client whose network is gone
  on | off       toggle the Linux privacy mode, print the state the peer reports
  shot NAME      refresh video, save the newest decoded frame as NAME.png, print its mean
  pump SECONDS   keep receiving
  close          disconnect the way the desktop client does (close_reason), then exit
Between commands it keeps receiving, so the session stays alive and late notifications are printed.
"""
import hashlib
import json
import os
import queue
import secrets
import socket
import struct
import sys
import threading
import time

import av
from PIL import ImageStat

import message_pb2 as pb

IMPL = "privacy_mode_impl_linux"
STATES = {v: k for k, v in pb.BackNotification.PrivacyModeState.items()}


def log(*a):
    print(f"[{time.time():.2f}]", *a, flush=True)


def frame(data):
    n = len(data)
    for size, tag in ((0x3F, 0), (0x3FFF, 1), (0x3FFFFF, 2)):
        if n <= size:
            return ((n << 2) | tag).to_bytes(tag + 1, "little") + data
    return ((n << 2) | 3).to_bytes(4, "little") + data


class Conn:
    def __init__(self, host, port, small=False):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        if small:
            self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
        self.sock.settimeout(10)
        self.sock.connect((host, port))
        self.buf = b""
        self.dec = av.CodecContext.create("vp8", "r")
        self.last = None
        self.last_t = 0
        self.frames = 0
        self.privacy = []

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
        kind = msg.WhichOneof("union")
        if kind == "video_frame" and msg.video_frame.WhichOneof("union") == "vp8s":
            for f in msg.video_frame.vp8s.frames:
                self.frames += 1
                try:
                    for pic in self.dec.decode(av.Packet(f.data)):
                        self.last, self.last_t = pic, time.time()
                except av.error.FFmpegError:
                    pass
        elif kind == "test_delay" and not msg.test_delay.from_client:
            self.send(msg)
        elif kind == "message_box":
            log("MSGBOX", msg.message_box.msgtype, msg.message_box.title, msg.message_box.text)
        elif kind == "misc":
            mk = msg.misc.WhichOneof("union")
            if mk == "back_notification":
                bn = msg.misc.back_notification
                if bn.WhichOneof("union") == "privacy_mode_state":
                    state = STATES[bn.privacy_mode_state]
                    self.privacy.append(state)
                    log("PRIVACY", state, repr(bn.details), bn.impl_key)
            elif mk == "close_reason":
                log("PEER-CLOSE", msg.misc.close_reason)
        return msg

    def send(self, msg):
        self.sock.sendall(frame(msg.SerializeToString()))

    def pump(self, seconds, until=None):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if until and until():
                return True
            try:
                self.recv(min(0.2, max(0.05, deadline - time.time())))
            except TimeoutError:
                pass
        return bool(until and until())


def login(c, lock, best=False):
    while True:
        msg = c.recv(20)
        if msg.WhichOneof("union") == "hash":
            break
    first = hashlib.sha256(os.environ["RD_PW"].encode() + msg.hash.salt.encode()).digest()
    opt = pb.OptionMessage(
        supported_decoding=pb.SupportedDecoding(ability_vp8=1, prefer=pb.SupportedDecoding.VP8),
        disable_audio=pb.OptionMessage.Yes)
    if lock:
        opt.lock_after_session_end = pb.OptionMessage.Yes
    if best:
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
            if lr.WhichOneof("union") == "error":
                log("LOGIN error", lr.error)
                return False
            pi = lr.peer_info
            adds = json.loads(pi.platform_additions or "{}")
            log("LOGIN ok", pi.platform, "privacy_feature", pi.features.privacy_mode,
                "impls", adds.get("supported_privacy_mode_impl"),
                "displays", [f"{d.width}x{d.height}" for d in pi.displays])
            return True


def main():
    host, port, out_dir = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    os.makedirs(out_dir, exist_ok=True)
    cmds = queue.Queue()

    def read_stdin():
        for line in sys.stdin:
            cmds.put(line.strip())
        cmds.put("close")

    threading.Thread(target=read_stdin, daemon=True).start()
    c = None
    n = 0
    while True:
        try:
            cmd = cmds.get(timeout=0.2)
        except queue.Empty:
            if c:
                try:
                    c.pump(0.2)
                except EOFError as err:
                    log("EOF", err)
                    c = None
            continue
        n += 1
        args = cmd.split()
        try:
            if not args:
                pass
            elif args[0] == "login":
                c = Conn(host, port, "small" in args[1:])
                if not login(c, "lock" in args[1:], "best" in args[1:]):
                    c = None
                else:
                    c.pump(3)
            elif args[0] in ("on", "off") and c:
                k = len(c.privacy)
                c.send(pb.Message(misc=pb.Misc(toggle_privacy_mode=pb.TogglePrivacyMode(
                    impl_key=IMPL, on=args[0] == "on"))))
                t = time.time()
                if not c.pump(15, lambda: len(c.privacy) > k):
                    log("PRIVACY no reply")
                else:
                    log(f"PRIVACY reply in {time.time() - t:.2f}s")
            elif args[0] == "shot" and c:
                c.send(pb.Message(misc=pb.Misc(refresh_video=True)))
                since = time.time()
                c.pump(6, lambda: c.last_t > since + 0.5)
                if c.last is None:
                    log("FRAME", args[1], "none", "frames", c.frames)
                else:
                    img = c.last.to_image()
                    img.save(os.path.join(out_dir, args[1] + ".png"))
                    mean = ImageStat.Stat(img.convert("L")).mean[0] / 255
                    log("FRAME", args[1], f"{img.width}x{img.height}", f"mean={mean:.4f}",
                        f"age={time.time() - c.last_t:.1f}s", "frames", c.frames)
            elif args[0] == "pump" and c:
                c.pump(float(args[1]))
            elif args[0] == "rst" and c:
                c.sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                c.sock.close()
                log("RST sent, frames", c.frames)
                c = None
            elif args[0] == "stall" and c:
                log("STALL start, frames", c.frames)
                time.sleep(float(args[1]))
                log("STALL end")
            elif args[0] == "close":
                if c:
                    c.send(pb.Message(misc=pb.Misc(close_reason="e2e done")))
                    try:
                        c.pump(1)
                    except EOFError:
                        pass
                    c.sock.close()
                log(f"DONE {n} {cmd}")
                return
            elif not c:
                log("NOCONN", cmd)
        except (EOFError, OSError) as err:
            log("EOF", err)
            c = None
        log(f"DONE {n} {cmd}")


if __name__ == "__main__":
    main()
