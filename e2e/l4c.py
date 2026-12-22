#!/usr/bin/env python3
"""r17407 L4 retest on an Android host, part 3 (throwaway): clipboard messages after a Java OutOfMemoryError.

  l4c.py <apk> <out dir>        (password in RD_PW)

In run 50981049653 the small copy sent after a Java OutOfMemoryError in the clipboard JNI call was
not applied in three of three fixed-build processes and in one of three master processes. The JNI
call leaves the OutOfMemoryError pending on the thread that made it, so this looks like a question of
which Tokio worker handles the next message. Per process: 24 MiB text messages until the first Java
OutOfMemoryError (note its thread), then 10 probes of 600 KiB text, which Kotlin refuses with a log
line naming the calling thread, then three small copies read back from the phone clipboard.
"""
import json
import os
import re
import secrets
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import app  # noqa: E402
from app import adb, log, pb, save, sh  # noqa: E402

APK, OUT = (os.path.abspath(a) for a in sys.argv[1:3])
app.init(OUT)
import zstandard  # noqa: E402

RESULTS = []
LC = CTL = PID = None


def text_clip(s):
    return pb.Clipboard(compress=True, content=zstandard.ZstdCompressor(level=3).compress(s.encode()),
                        format=pb.ClipboardFormat.Text)


def wire(clips):
    return app.frame(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=clips)).SerializeToString())


def marker(tag):
    return 'rdclip' + tag + ''.join(secrets.choice('abcdefghijklmnopqrstuvwxyz') for _ in range(10))


def java_heap():
    """Java heap allocated (MiB) after a forced GC: SIGUSR1 makes ART collect garbage."""
    p = app.pid()
    if not p:
        return None
    sh('kill -10 %s' % p)
    time.sleep(2)
    m = re.search(r'^\s*Dalvik Heap(?:\s+\d+){5}\s+(\d+)\s+(\d+)\s+(\d+)', sh('dumpsys meminfo %s' % p), re.M)
    return round(int(m.group(2)) / 1024, 1) if m else None


def send(data):
    try:
        CTL.send_raw(data)
        return True
    except OSError as e:
        log('  send failed: %s: %s' % (type(e).__name__, e))
        return False


def readback(tag, want):
    if not app.pid() or CTL.result.get('end'):
        return 'app or controller gone: %s' % json.dumps(CTL.result)
    r = app.paste_readback(want)
    log('  readback %s: %s' % (tag, r))
    return r


def record(step, **kw):
    r = {'step': step, **kw}
    RESULTS.append(r)
    log('[%s] %s' % (step, json.dumps(kw)))
    return r


def log_files():
    files = app.app_log_files()
    return [l.strip() for l in sh('ls -l %s' % ' '.join(files)).splitlines()] if files else []


def start(tag, restart):
    global CTL, PID
    if restart:
        CTL.close()
        sh('am force-stop ' + app.PKG)
        time.sleep(3)
    ok = app.start_service()
    adb('forward', 'tcp:21118', 'tcp:21118')
    time.sleep(5)
    PID = app.pid()
    CTL = app.open_ctl(tag)
    time.sleep(6)
    log('%s: service %s, controller %s, Java heap %s MiB' % (tag, ok, json.dumps(CTL.result), java_heap()))
    for l in log_files():
        log('  log file: %s' % l)
    return ok and CTL.result.get('login') == 'ok'



def kotlin_or_oom(timeout):
    end, out = time.time() + timeout, []
    while time.time() < end and not out:
        time.sleep(0.3)
        for l in LC.new():
            f = l.split()
            if len(f) > 4 and f[2] == str(PID) and ('too large for Android clipboard' in l or 'Throwing OutOfMemoryError' in l):
                out.append(('oom' if 'OutOfMemory' in l else 'kotlin', f[3]))
    return out


def after_oom(tag):
    big = wire([text_clip('B' * (24 << 20))])
    oom_tid, sent = None, 0
    for _ in range(8):
        if not send(big):
            break
        sent += 1
        ev = kotlin_or_oom(30)
        ooms = [t for k, t in ev if k == 'oom']
        if ooms:
            oom_tid = ooms[0]
            break
    time.sleep(3)
    LC.new()
    probe = wire([text_clip('P' * (600 << 10))])
    probes = []
    for _ in range(10):
        if not send(probe):
            break
        ev = kotlin_or_oom(6)
        probes.append(ev[0][1] if ev else None)
        time.sleep(1)
    copies = []
    for i in range(3):
        m = marker('c')
        send(wire([text_clip(m)]))
        time.sleep(3)
        copies.append(readback('%s-copy-%d' % (tag, i + 1), m).split(' (')[0])
    return record(tag, big_messages_sent=sent, oom_tid=oom_tid, probe_kotlin_tids=probes,
                  probes_reached_kotlin=sum(1 for t in probes if t), probes_on_oom_tid=sum(1 for t in probes if t == oom_tid),
                  small_copies=copies, rust_drop_lines=[l[-170:] for l in app.app_logs('Dropping clipboard message')][-3:],
                  alive=app.pid() == PID)


app.boot_and_install(APK)
app.configure('N')
LC = app.Logcat()
for k in (1, 2, 3):
    if not start('process-%d' % k, k > 1):
        log('process-%d did not start' % k)
        break
    after_oom('process-%d' % k)

with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
log('--- summary (VARIANT=%s)' % os.environ.get('VARIANT', '?'))
for r in RESULTS:
    log('%-10s %s' % (r['step'], json.dumps({k: v for k, v in r.items() if k != 'step'})))
CTL.close()
LC.p.terminate()
sys.exit(0)
