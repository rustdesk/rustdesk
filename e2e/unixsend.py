"""A controller that copies files the way a Linux or macOS RustDesk peer does, pasted on this Windows host.

It sends the same cliprdr messages as RustDesk's unix file server (libs/clipboard/src/platform/unix):
the format list (49334, "FileGroupDescriptorW"), (49267, "FileContents"), the file descriptor list
(FLAGS_FD_SIZE | LAST_WRITE | ATTRIBUTES | PROGRESSUI | UNIX_MODE, a folder and its files, '\\'
separators), and SIZE / RANGE file contents answers. The host pastes with paste.py (ole: the data object
read directly; explorer: Ctrl+V in an Explorer window). Then it compares names, sizes and SHA-256.

  python unixsend.py <ole|explorer> <dst folder>
"""
import hashlib
import os
import random
import struct
import subprocess
import sys
import threading
import time

from rdproto import Conn, format_list, login

import message_pb2 as pb

HERE = os.path.dirname(os.path.abspath(__file__))
PASTE = os.path.join(HERE, "fpaste", "paste.py")
FLAGS = 0x02 | 0x20 | 0x04 | 0x4000 | 0x08  # SIZE | LAST_WRITE | ATTRIBUTES | PROGRESSUI | UNIX_MODE
EPOCH_DELTA = 116444736000000000


def sources():
    rnd = random.Random(17407)
    files = [
        ("u-note.txt", b"from a linux peer\n" * 3),
        ("u-big.bin", bytes(rnd.getrandbits(8) for _ in range(5 * 1024 * 1024 + 321))),
        ("udir", None),
        ("udir\\a.txt", b"inside udir\n" * 50),
        ("udir\\sub", None),
        ("udir\\sub\\b.bin", bytes(rnd.getrandbits(8) for _ in range(300 * 1024 + 9))),
    ]
    return files


def descriptor(name, data):
    is_dir = data is None
    size = 0 if is_dir else len(data)
    attrs = 0x10 if is_dir else 0x80
    perm = 0o755 if is_dir else 0o644
    t = int(time.time()) * 10_000_000 + EPOCH_DELTA
    wname = name.encode("utf-16-le") + b"\0\0"
    head = struct.pack("<I32sI12sIQII", FLAGS, b"\0" * 32, attrs, b"\0" * 12, perm, t, size >> 32, size & 0xFFFFFFFF)
    return head + wname + b"\0" * (520 - len(wname))


def main():
    mode, dst = sys.argv[1], sys.argv[2]
    files = sources()
    blob = struct.pack("<I", len(files)) + b"".join(descriptor(n, d) for n, d in files)
    stats = {"format_data_requests": [], "size": 0, "range": 0, "range_bytes": 0, "bad": []}

    def on_cliprdr(conn, kind, c):
        if kind == "format_data_request":
            stats["format_data_requests"].append(c.format_data_request.requested_format_id)
            conn.send(pb.Message(cliprdr=pb.Cliprdr(format_data_response=pb.CliprdrServerFormatDataResponse(
                msg_flags=1, format_data=blob))))
        elif kind == "file_contents_request":
            r = c.file_contents_request
            idx = r.list_index
            data = files[idx][1] if 0 <= idx < len(files) else None
            if data is None:
                stats["bad"].append((idx, r.dw_flags))
                conn.send(pb.Message(cliprdr=pb.Cliprdr(file_contents_response=pb.CliprdrFileContentsResponse(
                    msg_flags=2, stream_id=r.stream_id, requested_data=b""))))
                return
            if r.dw_flags & 1:
                stats["size"] += 1
                out = struct.pack("<Q", len(data))
            else:
                stats["range"] += 1
                off = ((r.n_position_high & 0xFFFFFFFF) << 32) | (r.n_position_low & 0xFFFFFFFF)
                out = data[off:off + (r.cb_requested & 0xFFFFFFFF)]
                stats["range_bytes"] += len(out)
            conn.send(pb.Message(cliprdr=pb.Cliprdr(file_contents_response=pb.CliprdrFileContentsResponse(
                msg_flags=1, stream_id=r.stream_id, requested_data=out))))

    conn = Conn(on_cliprdr=on_cliprdr)
    status = login(conn, file_transfer=True, platform="Linux")
    print(f"UNIX-{mode}-login: {status}", flush=True)
    if status != "ok":
        return 1
    conn.pump(10)
    conn.send(format_list([(49334, "FileGroupDescriptorW"), (49267, "FileContents")]))
    conn.pump(3)
    res = {}

    def paster():
        r = subprocess.run([sys.executable, PASTE, mode, dst], capture_output=True, text=True, timeout=170)
        res["out"] = (r.stdout + r.stderr).strip()

    th = threading.Thread(target=paster, daemon=True)
    th.start()
    conn.pump(175, until=lambda: not th.is_alive())
    conn.pump(3)
    conn.close()
    expect = {n: d for n, d in files if d is not None}
    found = {}
    for root, _dirs, fnames in os.walk(dst):
        for fn in fnames:
            p = os.path.join(root, fn)
            with open(p, "rb") as f:
                found[os.path.relpath(p, dst)] = hashlib.sha256(f.read()).hexdigest()
    dirs = sorted(os.path.relpath(os.path.join(r, d), dst) for r, ds, _ in os.walk(dst) for d in ds)
    ok = all(found.get(n) == hashlib.sha256(d).hexdigest() for n, d in expect.items())
    print(f"UNIX-{mode}: {'PASS' if ok else 'FAIL'} files_ok={sum(found.get(n) == hashlib.sha256(d).hexdigest() for n, d in expect.items())}/{len(expect)} "
          f"found={sorted(found)} dirs={dirs} requested_format_ids={stats['format_data_requests']} "
          f"size_requests={stats['size']} range_requests={stats['range']} range_bytes={stats['range_bytes']} bad={stats['bad']}", flush=True)
    print(f"UNIX-{mode}-paste-result: {res.get('out', '<none>')[:1500]}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
