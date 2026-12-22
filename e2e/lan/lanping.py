"""Send one LAN discovery ping (RendezvousMessage.peer_discovery, cmd "ping", field 22) to TARGET:21119
and print every pong received within 3 s, identifying fields masked. Standard library only, so it also
runs inside a nanoserver container.   lanping.py LABEL TARGET [BIND_IP]"""
import json
import socket
import sys
import time

FIELDS = {1: "cmd", 2: "mac", 3: "id", 4: "username", 5: "hostname", 6: "platform", 7: "misc"}


def varint(b, i):
    v = s = 0
    while True:
        c = b[i]
        i += 1
        v |= (c & 0x7F) << s
        s += 7
        if c < 0x80:
            return v, i


def fields(b):
    i, out = 0, {}
    while i < len(b):
        tag, i = varint(b, i)
        if tag & 7 != 2:
            return out
        n, i = varint(b, i)
        out[tag >> 3] = b[i:i + n]
        i += n
    return out


def mask(s):
    if not s:
        return "(empty)"
    if len(s) <= 2:
        return "*" * len(s)
    return f"{s[0]}{'*' * (len(s) - 2)}{s[-1]} (len {len(s)})"


def mask_mac(m):
    p = m.replace("-", ":").split(":")
    return "(empty)" if not m else ":".join([p[0]] + ["**"] * (len(p) - 2) + [p[-1]])


label, target = sys.argv[1], sys.argv[2]
bind_ip = sys.argv[3] if len(sys.argv) > 3 else "0.0.0.0"
PING = bytes([0xB2, 0x01, 0x06, 0x0A, 0x04]) + b"ping"
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
s.bind((bind_ip, 0))
err = None
try:
    s.sendto(PING, (target, 21119))
except OSError as e:
    err = repr(e)
src = s.getsockname()
s.settimeout(0.3)
replies = []
deadline = time.time() + 3
while time.time() < deadline:
    try:
        data, addr = s.recvfrom(4096)
    except (socket.timeout, ConnectionResetError):
        continue
    top = fields(data)
    if 22 not in top:
        continue
    p = {FIELDS.get(k, k): v.decode("utf-8", "replace") for k, v in fields(top[22]).items()}
    replies.append({"from": addr[0], "cmd": p.get("cmd"), "id": mask(p.get("id", "")), "mac": mask_mac(p.get("mac", "")),
                    "hostname": mask(p.get("hostname", "")), "username": mask(p.get("username", "")),
                    "platform": p.get("platform"), "bytes": len(data)})
print(json.dumps({"case": label, "to": target, "src": f"{src[0]}:{src[1]}", "send_error": err,
                  "pongs": len(replies), "replies": replies}), flush=True)
