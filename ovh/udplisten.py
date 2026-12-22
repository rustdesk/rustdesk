"""L1 routed public source, ovh side. The Windows runner first sends 'punch-<v>' from its UDP port 21119
(RustDesk stopped), which opens a NAT mapping back to that port. With RustDesk listening on 21119 again,
it sends 'go-<v>' from another port: this sends one discovery ping to the punch mapping, waits 5 s for a
pong from it, and answers 'result-<v> <json>'. 'check-<v>' (sent from 21119 with RustDesk stopped) is
answered with the same ping, to show the path reaches port 21119. Prints events; fields are masked."""
import json
import socket
import sys
import time

PING = bytes([0xB2, 0x01, 0x06, 0x0A, 0x04]) + b"ping"
port = int(sys.argv[1])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", port))
punch = {}


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def is_pong(data):
    return data.startswith(b"\xb2\x01") and b"pong" in data[:12]


while True:
    data, addr = s.recvfrom(4096)
    text = data[:40].decode("ascii", "replace")
    if text.startswith("punch-"):
        v = text.split("-", 1)[1]
        punch[v] = addr
        s.sendto(b"ack-" + v.encode(), addr)
        log("punch", v, "mapped port", addr[1])
    elif text.startswith("go-"):
        v = text.split("-", 1)[1]
        target = punch.get(v)
        res = {"variant": v, "ping_sent": False, "pongs": 0, "bytes": [], "other": 0}
        if target:
            s.sendto(PING, target)
            res["ping_sent"] = True
            res["to_mapped_port"] = target[1]
            end = time.time() + 5
            s.settimeout(0.2)
            while time.time() < end:
                try:
                    d, a = s.recvfrom(4096)
                except socket.timeout:
                    continue
                if a == target and is_pong(d):
                    res["pongs"] += 1
                    res["bytes"].append(len(d))
                else:
                    res["other"] += 1
            s.settimeout(None)
        s.sendto(("result-" + v + " " + json.dumps(res)).encode(), addr)
        log("go", json.dumps(res))
    elif text.startswith("check-"):
        v = text.split("-", 1)[1]
        s.sendto(PING, addr)
        log("check", v, "ping sent back to port", addr[1], "same mapping as punch:", punch.get(v) == addr)
    elif is_pong(data):
        log("late pong from port", addr[1], len(data), "B")
    else:
        log("other", len(data), "B from port", addr[1])
