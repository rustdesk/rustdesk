"""W1 (#17396): how many clipboard formats does one cliprdr format list register on the host?

  python w1.py real            rustdesk --server (started by run.ps1) with its real CM
  python w1.py service         the same against the installed service
  python w1.py fake EXE        a fake CM listens on the _cm pipe first, then this starts EXE --server:
                               the format list reaches the CM pipe, but no RustDesk CM process exists
  python w1.py noft            like real, but the controller does not enable file copy-paste
  python w1.py hostoff         like real, with the host's file transfer permission off (run.ps1 config)

Every step prints one line "W1-<mode>-<step>: key=value ...".
"""
import ctypes
import ctypes.wintypes as wt
import json
import os
import queue
import socket
import subprocess
import sys
import threading
import time
import uuid

import psutil

import wclip
from rdproto import Conn, format_data_fail, format_list, login

HERE = os.path.dirname(os.path.abspath(__file__))
FGD = (49334, "FileGroupDescriptorW")
FC = (49267, "FileContents")
SENT_NAMES = []


def rustdesk_procs():
    out = []
    for p in psutil.process_iter(["pid", "name", "cmdline", "username"]):
        if (p.info["name"] or "").lower() == "rustdesk.exe":
            cmd = p.info["cmdline"] or []
            out.append({"pid": p.info["pid"], "session": wclip.session_of(p.info["pid"]),
                        "user": p.info["username"], "arg": cmd[1] if len(cmd) > 1 else ""})
    return out


def made_up(mode, step, n):
    tag = uuid.uuid4().hex[:6]
    names = [f"r17407-{mode}-{step}-{tag}-{i:03d}" for i in range(n)]
    SENT_NAMES.extend(names)
    return [(50000 + i, name) for i, name in enumerate(names)]


def trigger_fgd(conn):
    """Read FileGroupDescriptorW from the host clipboard as a paste would; answer the request with a failure."""
    fgd_id = wclip.RegisterClipboardFormatW(FGD[1])
    res = {}

    def reader():
        t = time.time()
        res["read"] = wclip.read_format(fgd_id)
        res["dt"] = round(time.time() - t, 2)

    mark = len(conn.cliprdr)
    requested = []
    th = threading.Thread(target=reader, daemon=True)
    th.start()

    def until():
        for _, ck, c in conn.cliprdr[mark:]:
            if ck == "format_data_request" and len(requested) == 0:
                requested.append(c.format_data_request.requested_format_id)
                conn.send(format_data_fail())
        return bool(requested) and not th.is_alive()

    conn.pump(40, until=until)
    th.join(5)
    return requested, res


def step(conn, mode, name, pairs, ours, trigger=False, extra=None):
    ours = set(ours)
    before = wclip.snapshot()
    known = set(before.values())
    already = sum(1 for _, n in pairs if n in known)
    p0 = wclip.probe()
    mark = len(conn.cliprdr)
    conn.send(format_list(pairs))
    conn.pump(4)
    p1 = wclip.probe()
    after = wclip.snapshot()
    new = {i: n for i, n in after.items() if i not in before}
    ours_new = sum(1 for n in new.values() if n in ours)
    others = sorted(n for n in new.values() if n not in ours and not wclip.is_probe(n))
    got = [ck for _, ck, _ in conn.cliprdr[mark:]]
    line = (f"W1-{mode}-{name}: sent_names={len(pairs)} already_registered={already} "
            f"probe_delta={p1 - p0 - 1} enum_new_without_probes={len(new) - sum(1 for n in new.values() if wclip.is_probe(n))} "
            f"made_up_names_registered={ours_new}/{len(ours)} other_new={others[:8]} "
            f"in_use={len(after)} free={wclip.LAST - wclip.FIRST + 1 - len(after)} cliprdr_back={got}")
    try:
        line += f" host_clipboard_formats={wclip.formats()}"
    except RuntimeError as e:
        line += f" host_clipboard_formats=<{e}>"
    if trigger:
        requested, res = trigger_fgd(conn)
        line += f" paste_read_FileGroupDescriptorW: requested_remote_ids={requested} read={res.get('read')} dt={res.get('dt')}s"
    if extra:
        line += " " + extra()
    print(line, flush=True)


def settle_drift(mode, seconds=5):
    before = wclip.snapshot()
    time.sleep(seconds)
    after = wclip.snapshot()
    new = sorted(n for i, n in after.items() if i not in before)
    print(f"W1-{mode}-drift-{seconds}s-before-steps: new={len(new)} {new[:8]}", flush=True)


def wait_cm(timeout=40):
    deadline = time.time() + timeout
    while time.time() < deadline:
        cms = [p for p in rustdesk_procs() if p["arg"] == "--cm"]
        if cms:
            return cms
        time.sleep(0.5)
    return []


# ---- fake CM (pipe \\.\pipe\RustDesk\query_cm), framing BytesCodec, payload JSON of ipc::Data ----
PIPE = r"\\.\pipe\RustDesk\query_cm"
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
k32.CreateNamedPipeW.restype = wt.HANDLE
k32.CreateNamedPipeW.argtypes = [wt.LPCWSTR, wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD, ctypes.c_void_p]
k32.ConnectNamedPipe.restype = wt.BOOL
k32.ConnectNamedPipe.argtypes = [wt.HANDLE, ctypes.c_void_p]
k32.PeekNamedPipe.restype = wt.BOOL
k32.PeekNamedPipe.argtypes = [wt.HANDLE, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD),
                              ctypes.POINTER(wt.DWORD), ctypes.POINTER(wt.DWORD)]
k32.ReadFile.restype = wt.BOOL
k32.ReadFile.argtypes = [wt.HANDLE, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD), ctypes.c_void_p]
FAKE_EVENTS = []


def deframe(buf):
    out = []
    while buf:
        head = (buf[0] & 3) + 1
        if len(buf) < head:
            break
        n = int.from_bytes(buf[:head], "little") >> 2
        if len(buf) < head + n:
            break
        out.append(buf[head:head + n])
        buf = buf[head + n:]
    return out, buf


def fake_client(h, idx):
    buf = b""
    avail = wt.DWORD()
    while True:
        if not k32.PeekNamedPipe(h, None, 0, None, ctypes.byref(avail), None):
            FAKE_EVENTS.append((idx, "closed", None))
            return
        if avail.value:
            b = ctypes.create_string_buffer(avail.value)
            got = wt.DWORD()
            if not k32.ReadFile(h, b, avail.value, ctypes.byref(got), None):
                return
            frames, buf = deframe(buf + b.raw[:got.value])
            for f in frames:
                try:
                    data = json.loads(f)
                except ValueError:
                    FAKE_EVENTS.append((idx, "raw", len(f)))
                    continue
                kind = data.get("t") if isinstance(data, dict) else str(data)
                detail = None
                if kind == "ClipboardFile":
                    c = data.get("c") or {}
                    if isinstance(c, dict) and c.get("t") == "FormatList":
                        detail = len((c.get("c") or {}).get("format_list") or [])
                        kind = "ClipboardFile/FormatList"
                    elif isinstance(c, dict):
                        kind = f"ClipboardFile/{c.get('t')}"
                FAKE_EVENTS.append((idx, kind, detail))
        time.sleep(0.01)


def fake_cm(ready):
    idx = 0
    while True:
        h = k32.CreateNamedPipeW(PIPE, 3, 0, 255, 65536, 65536, 0, None)
        if h in (None, ctypes.c_void_p(-1).value):
            time.sleep(1)
            continue
        ready.set()
        if not k32.ConnectNamedPipe(h, None) and ctypes.get_last_error() != 535:
            continue
        threading.Thread(target=fake_client, args=(h, idx), daemon=True).start()
        idx += 1


def wait_listen(timeout=120):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            socket.create_connection(("127.0.0.1", 21118), timeout=1).close()
            return True
        except OSError:
            time.sleep(1)
    return False


def main():
    mode = sys.argv[1]
    server = None
    if mode == "fake":
        ready = threading.Event()
        threading.Thread(target=fake_cm, args=(ready,), daemon=True).start()
        if not ready.wait(10):
            print("W1-fake: fake CM pipe not created", flush=True)
            return 1
        server = subprocess.Popen([sys.argv[2], "--server"])
        if not wait_listen():
            print("W1-fake: --server did not listen", flush=True)
            return 1
        time.sleep(5)
    conn = Conn()
    status = login(conn, file_transfer=(mode != "noft"))
    print(f"W1-{mode}-login: {status} my_session={wclip.my_session()}", flush=True)
    if status != "ok":
        return 1
    if mode == "fake":
        deadline = time.time() + 30
        while time.time() < deadline and not any(k == "Login" for _, k, _ in FAKE_EVENTS):
            time.sleep(0.2)
        time.sleep(3)
    else:
        cms = wait_cm()
        print(f"W1-{mode}-cm: {cms}", flush=True)
        time.sleep(5)
    conn.pump(2)
    print(f"W1-{mode}-processes: {rustdesk_procs()}", flush=True)
    settle_drift(mode)

    pairs = made_up(mode, "list200", 200)
    fake_extra = None
    if mode == "fake":
        def fake_extra():
            fl = [d for _, k, d in FAKE_EVENTS if k == "ClipboardFile/FormatList"]
            return (f"fake_cm_got_format_lists={fl} fake_cm_kinds={sorted(set(k for _, k, _ in FAKE_EVENTS))} "
                    f"rustdesk_processes={[p['arg'] for p in rustdesk_procs()]}")
    step(conn, mode, "list200", pairs, [n for _, n in pairs], extra=fake_extra)
    if mode in ("real", "service"):
        step(conn, mode, "same200-again", pairs, [n for _, n in pairs])
        if mode == "real":
            more = made_up(mode, "next200", 200)
            step(conn, mode, "next200", more, [n for _, n in more])
        step(conn, mode, "normal-file-list", [FGD, FC], [], trigger=True)
        mixed = made_up(mode, "mixed", 200)
        step(conn, mode, "file-list-plus-200", [FGD, FC] + mixed, [n for _, n in mixed], trigger=True)
    conn.close()
    with open(os.path.join(HERE, f"names_{mode}.json"), "w") as f:
        json.dump(SENT_NAMES, f)
    if server:
        time.sleep(2)
        for p in rustdesk_procs():
            try:
                psutil.Process(p["pid"]).kill()
            except psutil.Error:
                pass
        time.sleep(3)
    return 0


if __name__ == "__main__":
    sys.exit(main())
