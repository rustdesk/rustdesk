#!/usr/bin/env python3
"""Android JNI retest (throwaway): Java heap per key event from a controller.

  keys.py <apk> <out dir>        (password in RD_PW)

`call_main_service_key_event` copies each received key event into a Java array on a thread attached to
the VM as a daemon, without a local frame. This checks whether the Java heap grows with the number of key
events. Key events reach that call only while the app's accessibility input service is on (the app then
grants keyboard permission), so it is switched on first. A probe key event carrying text, sent while the
Connection tab's ID field has focus, shows that key events are delivered. Then, with no text field focused
(home screen), 5 x 20,000 well-formed key events (Map mode, down and up alternating) are sent and the Java
heap after a forced GC is read after each batch; then the probe again and an ordinary clipboard copy.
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




def wire_key(down):
    return app.frame(pb.Message(key_event=pb.KeyEvent(down=down, chr=30, mode=pb.KeyboardMode.Map)).SerializeToString())


def key_batch(n):
    blob = b''.join(wire_key(i % 2 == 0) for i in range(500))
    sent = 0
    while sent < n:
        if not send(blob):
            return sent
        sent += 500
        time.sleep(0.05)
    return sent


def probe(tag):
    """Focus the Connection tab's ID field, send a key event carrying text, and look for it in the field."""
    sh('am start -n %s/.MainActivity' % app.PKG)
    time.sleep(4)
    ns = app.dump()
    tab = app.find(ns, r'^Connection\s+Tab 1 of')
    if not tab:
        app.keep(ns, 'probe-no-tab')
        return 'no Connection tab'
    app.tap(tab)
    time.sleep(3)
    edits = [n for n in app.dump() if n['cls'].endswith('EditText')]
    if not edits:
        return 'no text field'
    app.tap(app.center(edits[0]))
    time.sleep(2)
    m = marker('k')
    send(app.frame(pb.Message(key_event=pb.KeyEvent(seq=m, mode=pb.KeyboardMode.Map)).SerializeToString()))
    time.sleep(3)
    ns = app.dump()
    app.keep(ns, 'probe-' + tag)
    got = any(m in app.label(n) for n in ns)
    sh('input keycombination 113 29')
    sh('input keyevent 67')
    sh('input keyevent 4')
    time.sleep(1)
    tab = app.find(app.dump(), r'^Share screen\s+Tab 3 of')
    if tab:
        app.tap(tab)
    return 'delivered (typed into the field)' if got else 'not seen in the field'


app.boot_and_install(APK)
app.configure('N')
LC = app.Logcat()
sh('settings put secure enabled_accessibility_services %s/%s.InputService' % (app.PKG, app.PKG))
sh('settings put secure accessibility_enabled 1')
if not start('process-1', False):
    log('FAIL: the service or the controller did not start')
    sys.exit(1)
acc = [l.strip() for l in sh('dumpsys accessibility').splitlines() if 'InputService' in l][:3]
log('  accessibility: %s' % acc)
p1 = probe('before')
log('  probe before: %s' % p1)
sh('input keyevent 3')
time.sleep(3)
heap, total = [java_heap()], 0
for b in range(5):
    t0 = time.time()
    total += key_batch(20000)
    time.sleep(5)
    heap.append(java_heap())
    log('  after %d key events (%.1f s): Java heap %s MiB, app alive %s' % (total, time.time() - t0, heap[-1], app.pid() == PID))
p2 = probe('after')
log('  probe after: %s' % p2)
m = marker('c')
send(wire([text_clip(m)]))
time.sleep(3)
growth = round(heap[-1] - heap[0], 2) if None not in (heap[0], heap[-1]) else None
record('keys', probe_before=p1, key_events=total, java_heap_mib_after_gc=heap, growth_mib=growth,
       bytes_per_event=round(growth * 1048576 / total, 1) if growth is not None and total else None,
       probe_after=p2, clipboard_after=readback('keys-after', m), alive=app.pid() == PID)
with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
log('--- summary (VARIANT=%s)' % os.environ.get('VARIANT', '?'))
for r in RESULTS:
    log('%-6s %s' % (r['step'], json.dumps({k: v for k, v in r.items() if k != 'step'})))
CTL.close()
LC.p.terminate()
sys.exit(0)
