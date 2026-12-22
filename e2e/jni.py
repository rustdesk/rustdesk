#!/usr/bin/env python3
"""Android JNI fix e2e (throwaway): Java heap and later copies across many clipboard messages.

  jni.py <apk> <out dir>        (password in RD_PW)

  S    one app process: 10 messages x one 8 MiB text entry, then 30 x one 24 MiB entry (800 MiB in all,
       over the 576 MiB budget), Java heap after a forced GC after each (stopping at 140 MiB, short of
       the 192 MiB limit), Java OutOfMemoryErrors counted; then three small copies read back.
  E    a fresh process: one 200 MiB text entry, which the budget admits but the Java heap limit cannot
       hold (OutOfMemoryError in the JNI call); then three small copies read back, and the app's log.
  K    with the app's accessibility input service on (needed for keyboard permission): a probe key event
       carrying text into the focused ID field, then from the home screen (nothing focused, nothing typed)
       5 x 20,000 key events (Map mode, down and up), Java heap after each batch, then the probe again.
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



def ooms():
    return sum(1 for l in LC.new() if 'Throwing OutOfMemoryError' in l and len(l.split()) > 3 and l.split()[2] == str(PID))


def series(tag):
    LC.new()
    heap, sent, n_oom, stopped = [java_heap()], [], 0, None
    for size, count in ((8, 10), (24, 30)):
        one = wire([text_clip('B' * (size << 20))])
        for i in range(count):
            if not send(one):
                stopped = 'send failed'
                break
            time.sleep(2.5)
            n_oom += ooms()
            heap.append(java_heap())
            sent.append(size)
            if heap[-1] is not None and heap[-1] > 140:
                stopped = 'Java heap %s MiB after %d messages' % (heap[-1], len(sent))
                break
        if stopped:
            break
    copies = small_copies(tag)
    return record(tag, messages=len(sent), cumulative_mib=sum(sent), java_heap_mib_after_gc=heap, java_oom=n_oom,
                  stopped=stopped, small_copies=copies, alive=app.pid() == PID,
                  rust_drop_lines=[l[-170:] for l in app.app_logs('Dropping clipboard message')][-3:])


def small_copies(tag):
    out = []
    for i in range(3):
        m = marker('c')
        send(wire([text_clip(m)]))
        time.sleep(3)
        out.append(readback('%s-copy-%d' % (tag, i + 1), m).split(' (')[0])
    return out


def one_too_big(tag):
    LC.new()
    send(wire([text_clip('C' * (200 << 20))]))
    time.sleep(15)
    n_oom = ooms()
    copies = small_copies(tag)
    return record(tag, java_oom=n_oom, small_copies=copies, alive=app.pid() == PID,
                  update_failed_lines=[l[-150:] for l in app.app_logs('Failed to update the Android clipboard')][-3:],
                  aborts=[l[-200:] for l in LC.new() if 'No pending exception expected' in l][:2])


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



def enable_input():
    """Switch the app's accessibility input service on and wait until the system lists it."""
    for _ in range(6):
        sh('settings put secure enabled_accessibility_services %s/%s.InputService' % (app.PKG, app.PKG))
        sh('settings put secure accessibility_enabled 1')
        time.sleep(4)
        on = [l.strip() for l in sh('dumpsys accessibility').splitlines() if 'Enabled services' in l and 'InputService' in l]
        if on:
            time.sleep(4)
            return on[0][:120]
    return 'not enabled'


def keys(tag):
    def wire_key(down):
        return app.frame(pb.Message(key_event=pb.KeyEvent(down=down, chr=30, mode=pb.KeyboardMode.Map)).SerializeToString())
    blob = b''.join(wire_key(i % 2 == 0) for i in range(500))
    acc = enable_input()
    log('  input service: %s' % acc)
    p1 = probe(tag + '-before')
    sh('input keyevent 3')
    time.sleep(3)
    heap, total = [java_heap()], 0
    for _ in range(5):
        for _ in range(40):
            if not send(blob):
                break
            total += 500
            time.sleep(0.05)
        time.sleep(5)
        heap.append(java_heap())
    p2 = probe(tag + '-after')
    growth = round(heap[-1] - heap[0], 2) if None not in (heap[0], heap[-1]) else None
    return record(tag, input_service=acc, probe_before=p1, probe_after=p2, key_events=total, java_heap_mib_after_gc=heap, growth_mib=growth,
                  bytes_per_event=round(growth * 1048576 / total, 1) if growth is not None and total else None,
                  alive=app.pid() == PID)


app.boot_and_install(APK)
app.configure('N')
LC = app.Logcat()
sh('settings put secure enabled_accessibility_services %s/%s.InputService' % (app.PKG, app.PKG))
sh('settings put secure accessibility_enabled 1')
if not start('process-1', False):
    log('FAIL: the service or the controller did not start')
    sys.exit(1)
m = marker('t')
send(wire([text_clip(m)]))
time.sleep(3)
record('0-text', readback=readback('0-text', m))
series('S-series')
keys('K-keys')
if start('process-2', True):
    one_too_big('E-200MiB-then-copies')

with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
log('--- summary (VARIANT=%s)' % os.environ.get('VARIANT', '?'))
for r in RESULTS:
    log('%-22s %s' % (r['step'], json.dumps({k: v for k, v in r.items() if k != 'step'})))
CTL.close()
LC.p.terminate()
sys.exit(0)
