#!/usr/bin/env python3
"""r17407 L4 retest on an Android host, part 2 (throwaway): several clipboard messages in a row.

  l4b.py <apk> <out dir>        (password in RD_PW)

Runs 50977020694 and 50979234519 showed that, in some app processes, every MultiClipboards message the
host receives stays referenced in the Java heap (+ its serialized size per message, master too), so the
app dies of a Java OutOfMemoryError (growth limit 192 MiB on this AVD) long before 576 MiB of
clipboard data has passed. In another process (master, after a restart) nothing stayed.

  S1  first process: 10 messages x one 8 MiB text entry, Java heap after a forced GC after each, then
      a small copy that must be applied. A thread dump (SIGQUIT) shows how the thread that called
      into Kotlin is attached to the VM.
  S2  after a restart (up to three processes): up to 30 messages x one 24 MiB text entry (720 MiB in
      all, over the 576 MiB budget), stopping early if the Java heap grows toward its limit; then a
      small copy. With the budget returned after each message, all 30 are admitted and the small copy
      is applied; a reservation that was never returned would refuse message 25 onwards and the copy.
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


def thread_dump(tids, tag):
    """SIGQUIT makes ART write all threads to /data/anr; return the header line of each tid."""
    before = set(sh('ls /data/anr').split())
    sh('kill -3 %s' % PID)
    time.sleep(5)
    new = sorted(f for f in sh('ls /data/anr').split() if f not in before)
    text = sh('cat /data/anr/%s' % new[-1], timeout=60) if new else ''
    save('threads-%s.txt' % tag, text)
    out = []
    for tid in tids:
        m = re.search(r'^"([^"]*)"([^\n]*)\n(?:\s*\|[^\n]*\n){0,2}?\s*\|[^\n]*sysTid=%s\b' % tid, text, re.M)
        out.append({'tid': tid, 'thread': ('"%s"%s' % (m.group(1), m.group(2))).strip() if m else
                    ('not in the dump' if text else 'no dump')})
    return out


def sequence(tag, n, size, heap_cap):
    one = wire([text_clip('B' * size)])
    LC.new()
    heap = [java_heap()]
    reached, tids, sent = 0, set(), 0
    for i in range(n):
        if not send(one):
            break
        sent += 1
        end, got = time.time() + 30, 0
        while time.time() < end and not got:
            time.sleep(0.3)
            for l in LC.new():
                if 'RdClipboardManager' in l and 'too large' in l:
                    got += 1
                    tids.add(l.split()[3])
        reached += got
        if not got:
            log('  %s message %d: no Kotlin warning within 30 s' % (tag, i + 1))
        heap.append(java_heap())
        if heap[-1] is not None and heap[-1] > heap_cap:
            log('  %s: Java heap %s MiB after message %d; stopping short of its 192 MiB limit' % (tag, heap[-1], i + 1))
            break
    time.sleep(2)
    m = marker('q')
    send(wire([text_clip(m)]))
    time.sleep(3)
    return record(tag, sent=sent, entry_mib=size >> 20, cumulative_mib=(sent * size) >> 20, reached_kotlin=reached,
                  java_heap_mib_after_gc=heap, kotlin_thread=thread_dump(sorted(tids), tag),
                  rust_drop_lines=[l[-170:] for l in app.app_logs('Dropping clipboard message')][-3:],
                  small_copy_after=readback(tag + '-after', m), alive=app.pid() == PID)


app.boot_and_install(APK)
app.configure('N')
LC = app.Logcat()
if not start('process-1', False):
    log('FAIL: the service or the controller did not start')
    sys.exit(1)
m = marker('t')
send(wire([text_clip(m)]))
time.sleep(3)
record('0-text', readback=readback('0-text', m))
sequence('S1-process-1-10x8MiB', 10, 8 << 20, 140)
for k in range(2, 5):
    if not start('process-%d' % k, True):
        log('process-%d did not start' % k)
        break
    r = sequence('S2-process-%d-30x24MiB' % k, 30, 24 << 20, 100)
    if r['sent'] == 30:
        break

with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
log('--- summary (VARIANT=%s)' % os.environ.get('VARIANT', '?'))
for r in RESULTS:
    log('%-26s %s' % (r['step'], json.dumps({k: r[k] for k in ('readback', 'sent', 'cumulative_mib', 'reached_kotlin',
                                                                  'java_heap_mib_after_gc', 'kotlin_thread',
                                                                  'rust_drop_lines', 'small_copy_after', 'alive')
                                             if k in r})))
CTL.close()
LC.p.terminate()
sys.exit(0)
