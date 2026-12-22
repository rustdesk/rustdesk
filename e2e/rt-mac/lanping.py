"""Send one LAN discovery ping (RendezvousMessage.peer_discovery cmd=ping) to <target>:21119 from a
socket bound to [bind ip] and print every pong received within 3 s, identifying fields masked.
Adapted from refs/e2e/fix-linux-lan-x11-harness e2e/fix-linux/h/lanping.py."""
import json
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rendezvous_pb2 as rz  # noqa: E402


def mask(s):
    if not s:
        return "(empty)"
    if len(s) <= 2:
        return "*" * len(s)
    return f"{s[0]}{'*' * (len(s) - 2)}{s[-1]} (len {len(s)})"


def mask_mac(m):
    if not m:
        return "(empty)"
    p = m.split(":")
    return ":".join([p[0]] + ["**"] * (len(p) - 2) + [p[-1]])


def describe(data, addr):
    m = rz.RendezvousMessage()
    m.ParseFromString(data)
    if m.WhichOneof("union") != "peer_discovery":
        return None
    p = m.peer_discovery
    return {"from": addr, "cmd": p.cmd, "id": mask(p.id), "mac": mask_mac(p.mac), "hostname": mask(p.hostname),
            "username": mask(p.username), "platform": p.platform, "bytes": len(data)}


PING = rz.RendezvousMessage(peer_discovery=rz.PeerDiscovery(cmd="ping")).SerializeToString()

if __name__ == "__main__":
    label, target = sys.argv[1], sys.argv[2]
    bind = sys.argv[3] if len(sys.argv) > 3 else "0.0.0.0"
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    s.bind((bind, 0))
    try:
        s.sendto(PING, (target, 21119))
    except OSError as e:
        print(json.dumps({"case": label, "to": target, "src": bind, "send_error": str(e)}), flush=True)
        sys.exit(0)
    s.settimeout(0.3)
    replies = []
    deadline = time.time() + 3
    while time.time() < deadline:
        try:
            data, addr = s.recvfrom(4096)
        except socket.timeout:
            continue
        d = describe(data, addr[0])
        if d:
            replies.append(d)
    print(json.dumps({"case": label, "to": target, "src": bind, "pongs": len(replies), "replies": replies}), flush=True)
