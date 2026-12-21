"""#17581 e2e: Explorer copy in one session, Explorer paste in the other, through a RustDesk session.

The host (installed service) shows the console session, where this script runs. The controller runs
in a loopback RDP session, driven through agent.py. Each case copies files on one side, pastes them
into an empty folder on the other, and compares the pasted files with the sources.
usage: drive.py <label> <out dir> <shared dir> <c2h|h2c|both>
env: RD_PW (the host's password), RD_CTL (the controller's rustdesk.exe)
"""
import ctypes
import hashlib
import json
import os
import random
import shutil
import subprocess
import sys
import time

LABEL, OUT, SHARED, DIRS = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
HERE = os.path.dirname(os.path.abspath(__file__))
CLIP = os.path.join(HERE, "clip.ps1")
PASTE = os.path.join(HERE, "paste.py")
SRC = os.path.join(SHARED, "src")
_n = [0]


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def agent(op, timeout=90, **kw):
    _n[0] += 1
    n = _n[0]
    tmp = os.path.join(SHARED, f"cmd-{n}.tmp")
    with open(tmp, "w") as f:
        json.dump({"op": op, **kw}, f)
    os.replace(tmp, os.path.join(SHARED, f"cmd-{n}.json"))
    res = os.path.join(SHARED, f"res-{n}.json")
    deadline = time.time() + timeout
    while time.time() < deadline:
        if os.path.exists(res):
            with open(res) as f:
                r = json.load(f)
            if not r.get("ok"):
                raise RuntimeError(f"agent {op}: {r.get('error')}")
            return r
        time.sleep(0.1)
    raise TimeoutError(f"agent {op}")


def ps(*args, detach=False, timeout=60):
    argv = ["powershell", "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-File", CLIP, *args]
    if detach:
        return subprocess.Popen(argv)
    r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
    return (r.stdout + r.stderr).strip()


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def make_sources():
    os.makedirs(SRC, exist_ok=True)
    rnd = random.Random(17581)
    files = {
        "note.txt": b"hello from issue 17581\r\n",
        "fielddata.txt": "".join(f"{i},field{i},{rnd.randint(0, 99999)}\r\n" for i in range(300)).encode(),
        "photo.jpg": bytes(rnd.getrandbits(8) for _ in range(300 * 1024)),
        "archive.zip": bytes(rnd.getrandbits(8) for _ in range(6 * 1024 * 1024 + 123)),
        "a.bin": bytes(rnd.getrandbits(8) for _ in range(70 * 1024)),
        "b.pdf": bytes(rnd.getrandbits(8) for _ in range(1024 * 1024)),
    }
    for name, data in files.items():
        with open(os.path.join(SRC, name), "wb") as f:
            f.write(data)
    # Files inside a zip, which Explorer shows as a folder and extracts only on demand.
    inner = {"inner.bin": bytes(rnd.getrandbits(8) for _ in range(200 * 1024 + 7)),
             "inner.txt": b"inside a zip folder\r\n" * 40}
    import zipfile
    os.makedirs(os.path.join(SHARED, "zipsrc"), exist_ok=True)
    with zipfile.ZipFile(os.path.join(SHARED, "zipsrc", "bundle.zip"), "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in inner.items():
            z.writestr(name, data)
    files.update(inner)
    # A folder with a subfolder, copied as one entry of the file list.
    folder = {"fold\\f1.txt": b"in a folder\r\n" * 30,
              "fold\\sub\\f2.bin": bytes(rnd.getrandbits(8) for _ in range(512 * 1024 + 5)),
              "fold\\sub\\deeper\\f3.txt": b"two levels down\r\n"}
    for name, data in folder.items():
        os.makedirs(os.path.dirname(os.path.join(SRC, name)), exist_ok=True)
        with open(os.path.join(SRC, name), "wb") as f:
            f.write(data)
    files.update(folder)
    return {name: (len(data), hashlib.sha256(data).hexdigest()) for name, data in files.items()}


def expand(files, expect):
    """A copied folder stands for every file under it."""
    out = []
    for f in files:
        under = sorted(n for n in expect if n.startswith(f + "\\"))
        out.extend(under or [f])
    return out


def wait_pasted(dst, names, expect, timeout=60):
    """Waits until every name is there with its full size, or until nothing has changed for 8 s."""
    deadline = time.time() + timeout
    last, since = None, time.time()
    while time.time() < deadline:
        state = {}
        for n in names:
            p = os.path.join(dst, n)
            try:
                state[n] = os.path.getsize(p)
            except OSError:
                pass
        if all(state.get(n) == expect[n][0] for n in names):
            time.sleep(1)
            break
        if state != last:
            last, since = state, time.time()
        elif state and time.time() - since > 8:
            break
        time.sleep(0.5)
    found = {}
    for root, _dirs, fnames in os.walk(dst) if os.path.isdir(dst) else []:
        for fn in fnames:
            p = os.path.join(root, fn)
            n = os.path.relpath(p, dst)
            found[n] = {"size": os.path.getsize(p), "sha_ok": n in expect and sha(p) == expect[n][1]}
    return found


def case(name, direction, files, paste, expect, results, copy="list"):
    """c2h pastes the controller's files into the host session, h2c the other way. The copy side
    puts a file drop list (CF_HDROP, as Explorer's Copy does) on its clipboard; paste is explorer
    (Ctrl+V in an Explorer window) or ole (paste.py reading the data object directly)."""
    log(f"---- {name}: {direction} copy={copy} paste={paste} {files}")
    srcs = [os.path.join(SRC, f) for f in files]
    if direction == "c2h" and paste == "desktop":
        buf = ctypes.create_unicode_buffer(260)
        ctypes.windll.shell32.SHGetFolderPathW(0, 0x10, 0, 0, buf)  # CSIDL_DESKTOPDIRECTORY
        dst = buf.value
        for f in files:
            if os.path.exists(os.path.join(dst, f)):
                os.remove(os.path.join(dst, f))
    elif direction == "c2h":
        dst = os.path.join("C:\\e2e-dst", name)
        os.makedirs(dst)
    if direction == "c2h":
        agent("kill")
        if copy == "explorer":
            folder = os.path.join(SHARED, "src-" + name)
            os.makedirs(folder)
            for f in files:
                shutil.copy(os.path.join(SRC, f), folder)
            log("explorer copy:", agent("explorer_copy", folder=folder, timeout=60))
        elif copy == "explorer-zip":
            log("explorer copy:", agent("explorer_copy", folder=os.path.join(SHARED, "zipsrc", "bundle.zip"), timeout=60))
        else:
            agent("ps", args=[CLIP, "setfiles", "-Paths", ",".join(srcs)], timeout=60)
        time.sleep(4)
        r = agent("ps", args=[CLIP, "formats"], timeout=60)
        log("controller (copy side) formats:", (r["out"] + r["err"]).strip())
        formats = ps("formats")
        log("host clipboard formats:", formats)
        r = subprocess.run([sys.executable, PASTE, paste, dst], capture_output=True, text=True, timeout=180)
        pasted = (r.stdout + r.stderr).strip()
    else:
        dst = os.path.join(SHARED, "dst", name)
        os.makedirs(dst)
        ps("setfiles", "-Paths", ",".join(srcs))
        time.sleep(4)
        log("host (copy side) formats:", ps("formats"))
        r = agent("ps", args=[CLIP, "formats"], timeout=60)
        formats = (r["out"] + r["err"]).strip()
        log("controller clipboard formats:", formats)
        r = agent("run", argv=[sys.executable, PASTE, paste, dst], timeout=180)
        pasted = (r["out"] + r["err"]).strip()
    log("paste:", pasted[:3000])
    copied = files
    files = expand(files, expect)
    found = wait_pasted(dst, files, expect)
    if paste == "desktop":
        # Only the files of this case: the desktop has others.
        found = {k: v for k, v in found.items() if k in files}
    try:
        hwnd = json.loads(pasted.splitlines()[-1]).get("hwnd")
        if hwnd:
            ctypes.windll.user32.PostMessageW(hwnd, 0x10, 0, 0)
    except Exception:
        pass
    ok = all(f in found and found[f]["size"] == expect[f][0] and found[f]["sha_ok"] for f in files)
    log(f"{'PASS' if ok else 'FAIL'} {name}: expected", {f: expect[f][0] for f in files}, "found", found)
    results.append({"case": name, "direction": direction, "copy": copy, "copied": copied, "paste": paste, "ok": ok, "formats": formats,
                    "expected": {f: expect[f][0] for f in files}, "found": found, "paste_result": pasted[:3000]})


def text_case(name, direction, results):
    """Plain text, the path #17582 reports: no paste step, the other side's clipboard just changes."""
    token = f"e2e-17581-{name}-{random.randrange(10**8)}"
    log(f"---- {name}: {direction} text")
    if direction == "c2h":
        agent("kill")
        agent("ps", args=[CLIP, "settext", "-Paths", token], timeout=60)
        read = lambda: ps("gettext")
    else:
        ps("settext", "-Paths", token)
        read = lambda: (lambda r: (r["out"] + r["err"]).strip())(agent("ps", args=[CLIP, "gettext"], timeout=60))
    got, deadline = "", time.time() + 20
    while time.time() < deadline:
        got = read()
        if got == "text=" + token:
            break
        time.sleep(1)
    ok = got == "text=" + token
    log(f"{'PASS' if ok else 'FAIL'} {name}: other side has {got[:80]!r}")
    results.append({"case": name, "direction": direction, "how": "text", "ok": ok, "found": got[:80]})


def main():
    os.makedirs(OUT, exist_ok=True)
    expect = make_sources()
    log("sources:", {k: v[0] for k, v in expect.items()})
    agent("launch", argv=[os.environ["RD_CTL"], "--connect", "127.0.0.1", "--password", os.environ["RD_PW"]])
    win = None
    deadline = time.time() + 90
    while time.time() < deadline:
        r = agent("window", title="127.0.0.1")
        if r.get("found") and "127.0.0.1" in r.get("title", ""):
            win = r
            break
        time.sleep(2)
    log("remote window:", json.dumps(win or r))
    if not win:
        raise SystemExit("no remote window")
    time.sleep(8)

    results = []
    cases = []
    if DIRS in ("c2h", "both"):
        cases += [
            ("c2h-ex-txt", "c2h", ["note.txt"], "explorer", "explorer"),
            # As the report: Explorer's Copy on the controller, right-click Paste on the host's desktop.
            ("c2h-desk-field", "c2h", ["fielddata.txt"], "desktop", "explorer"),
            ("c2h-ex-multi", "c2h", ["a.bin", "b.pdf", "note.txt"], "explorer", "explorer"),
            ("c2h-ole-multi", "c2h", ["a.bin", "b.pdf", "note.txt"], "ole", "explorer"),
            ("c2h-ex-zip", "c2h", ["archive.zip"], "explorer", "explorer"),
            ("c2h-ex-folder", "c2h", ["fold", "note.txt"], "explorer", "list"),
        ]
    if DIRS in ("h2c", "both"):
        cases += [
            ("h2c-ex-txt", "h2c", ["note.txt"], "explorer", "list"),
            ("h2c-ex-multi", "h2c", ["a.bin", "b.pdf", "note.txt"], "explorer", "list"),
            ("h2c-ole-multi", "h2c", ["a.bin", "b.pdf", "note.txt"], "ole", "list"),
            ("h2c-ex-zip", "h2c", ["archive.zip"], "explorer", "list"),
            ("h2c-ex-folder", "h2c", ["fold", "note.txt"], "explorer", "list"),
        ]
    for c in cases:
        try:
            case(*c[:4], expect, results, copy=c[4])
        except Exception as e:
            log(f"ERROR {c[0]}: {e!r}")
            results.append({"case": c[0], "ok": False, "error": repr(e)})
    for c in [("c2h-text", "c2h"), ("h2c-text", "h2c")]:
        try:
            text_case(*c, results)
        except Exception as e:
            log(f"ERROR {c[0]}: {e!r}")
            results.append({"case": c[0], "ok": False, "error": repr(e)})
    try:
        agent("kill")
        agent("quit", timeout=10)
    except Exception:
        pass
    with open(os.path.join(OUT, "summary.json"), "w") as f:
        json.dump({"label": LABEL, "results": results}, f, indent=1)
    passed = sum(1 for r in results if r["ok"])
    print(f"==== {LABEL}: {passed}/{len(results)} cases passed:",
          " ".join(f"{r['case']}={'ok' if r['ok'] else 'FAIL'}" for r in results))
    shutil.rmtree("C:\\e2e-dst", ignore_errors=True)


if __name__ == "__main__":
    main()
