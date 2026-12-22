"""A tunnel peer on the runner, the way a VPN client delivers packets: opens a utun interface,
gives the host side 203.0.113.10 with peer 203.0.113.20 and netmask 255.255.255.0, routes
198.51.100.20 through the same tunnel, and then, as the far end of that tunnel, sends one LAN
discovery ping per case from 203.0.113.20 (a non-private source inside the host's tunnel subnet)
and from 198.51.100.20 (a non-private source routed through the tunnel, outside every interface
subnet). Replies come back through the tunnel and are read here. Needs root.

  utunpeer.py <label prefix> <ifname file>
"""
import fcntl
import json
import os
import select
import socket
import struct
import subprocess
import sys
import time

from lanping import PING, describe

HOST, PEER, ROUTED = "203.0.113.10", "203.0.113.20", "198.51.100.20"


def csum(b):
    if len(b) % 2:
        b += b"\0"
    s = sum(struct.unpack(f"!{len(b) // 2}H", b))
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return ~s & 0xFFFF


def packet(src, dst, sport, dport, payload, ident):
    s, d = socket.inet_aton(src), socket.inet_aton(dst)
    ulen = 8 + len(payload)
    uc = csum(s + d + struct.pack("!BBH", 0, 17, ulen) + struct.pack("!HHHH", sport, dport, ulen, 0) + payload) or 0xFFFF
    udp = struct.pack("!HHHH", sport, dport, ulen, uc) + payload
    hdr = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + ulen, ident, 0, 64, 17, 0, s, d)
    return hdr[:10] + struct.pack("!H", csum(hdr)) + hdr[12:] + udp


def main():
    prefix, ifname_file = sys.argv[1], sys.argv[2]
    tun = socket.socket(socket.PF_SYSTEM, socket.SOCK_DGRAM, socket.SYSPROTO_CONTROL)
    try:
        tun.connect("com.apple.net.utun_control")  # unit 0: the kernel picks a free utun
    except OSError:
        info = bytearray(struct.pack("I96s", 0, b"com.apple.net.utun_control"))
        fcntl.ioctl(tun.fileno(), 0xC0644E03, info)  # CTLIOCGINFO
        ctl_id = struct.unpack_from("I", info)[0]
        for unit in range(20, 256):
            try:
                tun.connect((ctl_id, unit))
                break
            except OSError:
                continue
    ifname = tun.getsockopt(socket.SYSPROTO_CONTROL, 2, 16).rstrip(b"\0").decode()  # UTUN_OPT_IFNAME
    subprocess.run(["ifconfig", ifname, "inet", HOST, PEER, "netmask", "255.255.255.0", "up"], check=True)
    subprocess.run(["route", "-n", "add", "-host", ROUTED, "-interface", ifname], check=True, capture_output=True)
    open(ifname_file, "w").write(ifname + "\n")
    print(json.dumps({"tunnel": ifname, "ifconfig": subprocess.run(["ifconfig", ifname], capture_output=True, text=True).stdout.split("\n")[1:3],
                      "route_to_routed": [l.strip() for l in subprocess.run(["route", "-n", "get", ROUTED], capture_output=True, text=True).stdout.splitlines() if "interface" in l or "gateway" in l]}), flush=True)
    if os.environ.get("NETPROBE"):
        r = subprocess.run([os.environ["NETPROBE"], PEER, ROUTED, "192.0.2.10", "127.0.0.1"], capture_output=True, text=True)
        print(r.stdout.strip() or r.stderr.strip(), flush=True)
    time.sleep(1)
    for n, (label, src) in enumerate([("tunnel-subnet-public", PEER), ("tunnel-routed-public", ROUTED)]):
        sport = 40000 + n
        tun.send(struct.pack("!I", socket.AF_INET) + packet(src, HOST, sport, 21119, PING, 0x4000 + n))
        replies, other = [], 0
        deadline = time.time() + 3
        while time.time() < deadline:
            r, _, _ = select.select([tun], [], [], 0.3)
            if not r:
                continue
            b = tun.recv(65535)[4:]
            if len(b) < 28 or b[0] >> 4 != 4 or b[9] != 17:
                other += 1
                continue
            ihl = (b[0] & 15) * 4
            psrc, pdst = socket.inet_ntoa(b[12:16]), socket.inet_ntoa(b[16:20])
            sp, dp = struct.unpack("!HH", b[ihl:ihl + 4])
            if pdst != src or dp != sport or sp != 21119:
                other += 1
                continue
            d = describe(b[ihl + 8:], psrc)
            if d:
                replies.append(d)
        print(json.dumps({"case": f"{prefix}{label}", "src": src, "to": HOST, "via": ifname, "pongs": len(replies),
                          "replies": replies, "other_packets": other}), flush=True)
    subprocess.run(["route", "-n", "delete", "-host", ROUTED], capture_output=True)
    tun.close()


if __name__ == "__main__":
    main()
