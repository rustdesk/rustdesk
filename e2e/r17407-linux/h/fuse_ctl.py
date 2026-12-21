"""L2 (#17396): announce one file over the file clipboard, push N unrequested FileContentsResponse
messages of SZ bytes, watch the host's RSS, then read the file through the host's FUSE mount
(the controller answers the host's FileContentsRequest) and compare the checksum.
MODE=paste (default) reads after the flood; MODE=disconnect closes the session instead."""
import hashlib
import os
import random
import struct
import subprocess
import sys
import time

sys.path.insert(0, "/h")
from rdproto import Conn, login, mem, pb  # noqa: E402

PID = int(sys.argv[1])
N = int(os.environ.get("N", "300"))
SZ = int(os.environ.get("SZ", str(1 << 20)))
MODE = os.environ.get("MODE", "paste")
NAME = "e2e-paste.bin"
FSIZE = 8 << 20
LDAP = 116_444_736_000_000_000
CONTENT = b"".join(hashlib.sha256(i.to_bytes(4, "little")).digest() for i in range(FSIZE // 32))
SHA = hashlib.sha256(CONTENT).hexdigest()


def pdu(name, size):
    b = bytearray(4 + 592)
    struct.pack_into("<I", b, 0, 1)
    o = 4
    struct.pack_into("<I", b, o, 0x04 | 0x20 | 0x40)  # attributes, last write, size
    struct.pack_into("<I", b, o + 36, 0x80)  # FILE_ATTRIBUTE_NORMAL
    struct.pack_into("<Q", b, o + 56, LDAP + int(time.time()) * 10_000_000)
    struct.pack_into("<II", b, o + 64, size >> 32, size & 0xFFFFFFFF)
    nm = name.encode("utf-16-le")
    b[o + 72:o + 72 + len(nm)] = nm
    return bytes(b)


def cl(**kw):
    return pb.Message(cliprdr=pb.Cliprdr(**kw))


T0 = time.time()


def snap(tag):
    m = mem(PID)
    print(f"[t+{time.time() - T0:6.1f}s] {tag}: VmRSS={m['VmRSS']:.1f} MiB VmHWM={m['VmHWM']:.1f} MiB",
          flush=True)
    return m


served = {"req": 0, "bytes": 0}


def on_msg(m):
    if m.WhichOneof("union") != "cliprdr" or m.cliprdr.WhichOneof("union") != "file_contents_request":
        return False
    r = m.cliprdr.file_contents_request
    if r.dw_flags & 1:
        data = FSIZE.to_bytes(8, "little")
    else:
        off = ((r.n_position_high & 0xFFFFFFFF) << 32) | (r.n_position_low & 0xFFFFFFFF)
        data = CONTENT[off:off + (r.cb_requested & 0xFFFFFFFF)]
    conn.send(cl(file_contents_response=pb.CliprdrFileContentsResponse(
        msg_flags=1, stream_id=r.stream_id, requested_data=data)))
    served["req"] += 1
    served["bytes"] += len(data)
    return True


conn = Conn()
lr = login(conn, "Linux", file_transfer=True)
print("login:", ("error: " + lr.error) if lr.WhichOneof("union") == "error" else "ok", flush=True)
conn.handlers.append(on_msg)
time.sleep(2)
conn.send(cl(format_list=pb.CliprdrServerFormatList(formats=[
    pb.CliprdrFormat(id=49263, format="FileGroupDescriptorW"),
    pb.CliprdrFormat(id=49262, format="FileContents")])))
req = conn.wait(lambda m: m.WhichOneof("union") == "cliprdr"
                and m.cliprdr.WhichOneof("union") == "format_data_request", 15)
print("host asked for format", req.cliprdr.format_data_request.requested_format_id, flush=True)
conn.send(cl(format_data_response=pb.CliprdrServerFormatDataResponse(msg_flags=1, format_data=pdu(NAME, FSIZE))))
time.sleep(3)
mnt = [l.split()[1] for l in open("/proc/mounts") if "rustdesk-cliprdr-fs" in l]
print("fuse mounts:", mnt, "listing:", os.listdir(mnt[0]) if mnt else None, flush=True)
time.sleep(5)
snap("before flood")
data = b"\xa5" * SZ
t = time.time()
for _ in range(N):
    conn.send(cl(file_contents_response=pb.CliprdrFileContentsResponse(
        msg_flags=1, stream_id=random.randint(1, 2**31 - 1), requested_data=data)))
print(f"sent {N} x {SZ} B unrequested file contents responses in {time.time() - t:.1f}s", flush=True)
for wait in (0, 1, 2, 5, 10):
    time.sleep(wait if wait == 0 else 1 if wait <= 2 else wait - (2 if wait == 5 else 5))
    snap(f"after flood +{wait}s")
time.sleep(50)
snap("after flood +60s")
if MODE == "paste":
    t = time.time()
    try:
        r = subprocess.run(["sha256sum", f"{mnt[0]}/{NAME}"], capture_output=True, text=True, timeout=180)
        got = r.stdout.split()[0] if r.stdout else ("ERR " + r.stderr.strip())
    except subprocess.TimeoutExpired:
        got = "TIMEOUT"
    print(f"paste read: {'MATCH' if got == SHA else 'MISMATCH ' + got} in {time.time() - t:.1f}s; "
          f"host requests served={served['req']} bytes={served['bytes']}", flush=True)
    snap("after paste")
    time.sleep(30)
    snap("after paste +30s")
else:
    conn.sock.close()
    time.sleep(10)
    snap("after disconnect +10s")
    time.sleep(20)
    snap("after disconnect +30s")
print("received kinds:", conn.counts, flush=True)
