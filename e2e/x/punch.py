"""L1 routed public source, runner side (see ovh/udplisten.py in this harness).

  punch.py punch|check IP PORT VARIANT   from UDP port 21119 (RustDesk must be stopped)
  punch.py go IP PORT VARIANT            from another port, with RustDesk listening on 21119
"""
import socket
import sys

phase, ip, port, v = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", 21119 if phase in ("punch", "check") else 0))
s.settimeout(10 if phase == "go" else 1)
want = {"punch": b"ack-", "check": b"\xb2\x01", "go": b"result-"}[phase]
got = None
for attempt in range(1 if phase == "go" else 3):
    s.sendto(f"{phase}-{v}".encode(), (ip, port))
    try:
        while True:
            data, addr = s.recvfrom(4096)
            if addr[0] == ip and data.startswith(want):
                got = data
                break
    except socket.timeout:
        pass
    if got:
        break
if phase == "go":
    print(f"L1-routed-public {v}: " + (got.decode().split(" ", 1)[1] if got else "no result from the listener"), flush=True)
elif phase == "punch":
    print(f"L1-punch {v}: {'ack received on port 21119' if got else 'no ack'}", flush=True)
else:
    print(f"L1-path-check {v}: {'ping from the routed public source reached port 21119' if got else 'nothing reached port 21119'}"
          + (f" ({len(got)} B)" if got else ""), flush=True)
