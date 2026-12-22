#!/usr/bin/env python3
"""Android JNI review check (throwaway): key input after a Java exception in the key event call.

  badkey.py <apk> <out dir>        (password in RD_PW)

A review of the key event change said that a Java exception thrown by `rustKeyEventInput` stays pending on
the worker thread, so later key events (and other JNI calls) on that thread fail. A key event in Legacy mode
whose `chr` is not a Unicode code point (0x110000) makes Kotlin's `Character.toChars` throw. With the app's
accessibility input service on: a probe key event carrying text into the focused ID field, then that key
event 8 times (one per worker at most), then the probe 4 times, and an ordinary clipboard copy.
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



app.boot_and_install(APK)
app.configure('N')
LC = app.Logcat()
if not start('process-1', False):
    log('FAIL: the service or the controller did not start')
    sys.exit(1)
acc = enable_input()
log('  input service: %s' % acc)
before = probe('before')
log('  probe before: %s' % before)
LC.new()
bad = app.frame(pb.Message(key_event=pb.KeyEvent(down=True, chr=0x110000, mode=pb.KeyboardMode.Legacy)).SerializeToString())
for _ in range(8):
    send(bad)
    time.sleep(1)
time.sleep(3)
thrown = [l[-160:] for l in LC.new() if 'IllegalArgumentException' in l or 'FATAL' in l or 'No pending exception' in l][:4]
after = [probe('after-%d' % i) for i in range(4)]
m = marker('c')
send(wire([text_clip(m)]))
time.sleep(3)
record('badkey', input_service=acc, probe_before=before, java_exceptions_seen=thrown, probes_after=after,
       clipboard_after=readback('badkey-after', m), alive=app.pid() == PID)
with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
log('--- summary (VARIANT=%s)' % os.environ.get('VARIANT', '?'))
for r in RESULTS:
    log('%-7s %s' % (r['step'], json.dumps({k: v for k, v in r.items() if k != 'step'})))
CTL.close()
LC.p.terminate()
sys.exit(0)
