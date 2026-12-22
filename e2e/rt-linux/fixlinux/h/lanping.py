"""Send one LAN discovery ping (RendezvousMessage.peer_discovery cmd=ping) to target:21119 and print
every pong received within 3 s, with the identifying fields masked."""
import json
import socket
import sys
import time

sys.path.insert(0, "/e2e")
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


label, target = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
s.bind(("0.0.0.0", 0))
s.sendto(rz.RendezvousMessage(peer_discovery=rz.PeerDiscovery(cmd="ping")).SerializeToString(),
         (target, 21119))
src = s.getsockname()
s.settimeout(0.3)
replies = []
deadline = time.time() + 3
while time.time() < deadline:
    try:
        data, addr = s.recvfrom(4096)
    except socket.timeout:
        continue
    m = rz.RendezvousMessage()
    m.ParseFromString(data)
    if m.WhichOneof("union") != "peer_discovery":
        continue
    p = m.peer_discovery
    replies.append({"from": addr[0], "cmd": p.cmd, "id": mask(p.id), "mac": mask_mac(p.mac),
                    "hostname": mask(p.hostname), "username": mask(p.username),
                    "platform": p.platform, "misc": mask(p.misc), "bytes": len(data)})
print(json.dumps({"case": label, "to": target, "src_port": src[1], "replies": replies}))
