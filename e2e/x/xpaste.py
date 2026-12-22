"""W1 with a real Linux sender: wait until the Linux controller's file copy reaches this Windows host's
clipboard (the CM sets RustDesk's data object after the cliprdr format list), count the clipboard format
names registered in this session, then paste with the OLE reader and in Explorer and compare with gen.py.

  python xpaste.py VARIANT WAIT_MINUTES
"""
import ctypes
import hashlib
import json
import os
import re
import subprocess
import sys
import time

import psutil

import gen
import wclip

HERE = os.path.dirname(os.path.abspath(__file__))
SYS_LOG = r"C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\log"
USER_LOG = os.path.join(os.environ["APPDATA"], "RustDesk", "log")
v, wait_min = sys.argv[1], float(sys.argv[2])
IsClipboardFormatAvailable = wclip.sig(wclip.u32.IsClipboardFormatAvailable, ctypes.c_int, ctypes.c_uint)
FGD = wclip.RegisterClipboardFormatW("FileGroupDescriptorW")
FC = wclip.RegisterClipboardFormatW("FileContents")


def cms():
    out = []
    for p in psutil.process_iter(["pid", "name", "cmdline"]):
        cmd = p.info["cmdline"] or []
        if (p.info["name"] or "").lower() == "rustdesk.exe" and len(cmd) > 1 and cmd[1] == "--cm":
            out.append(p.info["pid"])
    return out


def names(snap):
    return {n for n in snap.values() if not wclip.is_probe(n)}


def log_lines(root, pat, last=12):
    out = []
    for dp, _d, fs in os.walk(root):
        for f in sorted(fs):
            if f.endswith(".log"):
                try:
                    with open(os.path.join(dp, f), encoding="utf-8", errors="replace") as fh:
                        out += [re.sub(r"\b\d{9,10}\b", "<id>", l.rstrip()[:260]) for l in fh if re.search(pat, l)]
                except OSError:
                    pass
    return out[-last:]


def verify(dst):
    want = json.loads(subprocess.run([sys.executable, os.path.join(HERE, "gen.py"), "sums"], capture_output=True,
                                     text=True).stdout)
    found = {}
    for root, _dirs, files in os.walk(dst):
        for fn in files:
            p = os.path.join(root, fn)
            with open(p, "rb") as f:
                found[os.path.relpath(p, dst)] = hashlib.sha256(f.read()).hexdigest()
    dirs = sorted(os.path.relpath(os.path.join(r, d), dst) for r, ds, _ in os.walk(dst) for d in ds)
    ok = sum(found.get(k) == h for k, h in want.items())
    return ok == len(want) and len(found) == len(want), f"files_ok={ok}/{len(want)} found={sorted(found)} dirs={dirs}"


start = names(wclip.snapshot())
print(f"X-{v}-start: registered_names={len(start)} FileGroupDescriptorW_registered_before={'FileGroupDescriptorW' in start} "
      f"FileContents_registered_before={'FileContents' in start}", flush=True)
deadline = time.time() + wait_min * 60
seen_cm = False
t_fl = None
pre_copy, t_pre = start, time.time()
while time.time() < deadline:
    if cms() and not seen_cm:
        seen_cm = True
        print(f"X-{v}-session: CM started at {time.strftime('%H:%M:%S')}", flush=True)
    if IsClipboardFormatAvailable(FGD):
        t_fl = time.time()
        break
    if seen_cm and time.time() - t_pre > 2:
        pre_copy, t_pre = names(wclip.snapshot()), time.time()
    time.sleep(0.5)
if not t_fl:
    print(f"X-{v}: FAIL no file copy reached the clipboard within {wait_min} min (CM seen: {seen_cm})", flush=True)
    sys.exit(0)
time.sleep(3)
after_fl = names(wclip.snapshot())
fmts = wclip.formats()
print(f"X-{v}-format-list: on the clipboard at {time.strftime('%H:%M:%S')}; formats={fmts}; "
      f"names_registered_since_start={sorted(after_fl - start)} (count {len(after_fl - start)})", flush=True)
print(f"X-{v}-format-list-registrations: names registered between the last snapshot before the copy "
      f"({t_fl - t_pre:.1f} s before the data object appeared) and 3 s after: {sorted(after_fl - pre_copy)} "
      f"(count {len(after_fl - pre_copy)}); the sender's file format names already registered before the session: "
      f"FileGroupDescriptorW={'FileGroupDescriptorW' in start} FileContents={'FileContents' in start}", flush=True)
results = {}
for mode in ("ole", "explorer"):
    dst = f"C:\\x-{mode}"
    os.makedirs(dst, exist_ok=True)
    r = subprocess.run([sys.executable, os.path.join(HERE, "paste.py"), mode, dst], capture_output=True, text=True,
                       timeout=240)
    ok, detail = verify(dst)
    results[mode] = ok
    print(f"X-{v}-paste-{mode}: {'PASS' if ok else 'FAIL'} {detail}", flush=True)
    print(f"X-{v}-paste-{mode}-tool: {(r.stdout + r.stderr).strip()[:1200]}", flush=True)
end = names(wclip.snapshot())
print(f"X-{v}-names: registered_since_start={sorted(end - start)} (count {len(end - start)}); in_use={len(end)}", flush=True)
print(f"X-{v}-cm-log-format-list: {log_lines(USER_LOG, r'server_format_list|format_data_request|clipboard context', 10)}", flush=True)
print(f"X-{v}-cm-log-contents: {log_lines(USER_LOG, r'file_contents', 4)}", flush=True)
print(f"X-{v}: {'PASS' if all(results.values()) else 'FAIL'} {results}", flush=True)
