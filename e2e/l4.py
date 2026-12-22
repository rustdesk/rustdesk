#!/usr/bin/env python3
"""r17407 L4 retest on an Android host (throwaway): the received-clipboard decode budget.

  l4.py <apk> <out dir>        (password in RD_PW)

The app runs as the controlled side with a permanent password; one protocol controller holds a
remote-desktop session over 127.0.0.1:21118 (adb forward) and sends MultiClipboards messages.
Checks, in one app process:
  1-4  ordinary copies (text, text+HTML, image+text, image only) still reach the phone; text is read
       back by pasting into the app's Connection tab ID field. Kotlin applies text and HTML only and
       ignores image formats (RdClipboardManager.rustUpdateClipboard), on master too.
  5    26 messages in a row, each one 24 MiB text entry (624 MiB in all, over the 576 MiB budget):
       Android decodes them one at a time on the connection task, so all 26 must be admitted; a
       reservation that was never returned would refuse the 25th, 26th and the small copy after.
  6    one message with four 200 MiB text entries (the L4 repro size): dropped before decoding on the
       fix, memory flat; master decodes it. Then a small copy must still be applied.
  7    (information) one message with one 200 MiB text entry, which fits the budget on both builds.
Memory: VmHWM reset with clear_refs before each of 5-7, VmRSS sampled on the device every ~0.1 s.
"""
import io
import json
import os
import re
import secrets
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import app  # noqa: E402
from app import adb, keep, log, pb, save, sh  # noqa: E402

APK, OUT = (os.path.abspath(a) for a in sys.argv[1:3])
app.init(OUT)
import zstandard  # noqa: E402
from PIL import Image  # noqa: E402

RESULTS = []
LC = None
CTL = None


def zstd(b):
    return zstandard.ZstdCompressor(level=3).compress(b)


def text_clip(s):
    return pb.Clipboard(compress=True, content=zstd(s.encode()), format=pb.ClipboardFormat.Text)


def wire(clips):
    return app.frame(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=clips)).SerializeToString())


def marker(tag):
    return 'rdclip' + tag + ''.join(secrets.choice('abcdefghijklmnopqrstuvwxyz') for _ in range(10))


def mem(p):
    d = dict(re.findall(r'(VmRSS|VmHWM):\s+(\d+) kB', sh('grep -E "^(VmRSS|VmHWM):" /proc/%s/status' % p)))
    return {k: round(int(v) / 1024, 1) for k, v in d.items()}


def meminfo(tag):
    text = sh('dumpsys meminfo %s' % app.PKG)
    save('meminfo-%s.txt' % tag, text)
    out = {}
    for key in ('Native Heap', 'Java Heap', 'TOTAL PSS', 'TOTAL RSS'):
        m = re.search(r'^\s*%s:\s+(\d+)' % key, text, re.M)
        if m:
            out[key] = round(int(m.group(1)) / 1024, 1)
    return out


SAMPLER = r'''p=$1; n=$2; i=0
while [ $i -lt $n ]; do
  [ -r /proc/$p/status ] || { echo "gone $(cut -d' ' -f1 /proc/uptime)"; break; }
  set -- $(grep -E '^(VmHWM|VmRSS):' /proc/$p/status)
  echo "$(cut -d' ' -f1 /proc/uptime) $2 $5"
  i=$((i+1)); sleep 0.05
done
'''


class Sampler:
    def __init__(self, p, tag):
        self.path = os.path.join(OUT, 'mem-%s.txt' % tag)
        self.f = open(self.path, 'w')
        self.p = subprocess.Popen(['adb', 'shell', 'sh', '/data/local/tmp/mem.sh', p, '2000'],
                                  stdout=self.f, stderr=subprocess.STDOUT)

    def stop(self):
        self.p.terminate()
        try:
            self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()
        self.f.close()
        rss, gone = [], None
        for line in open(self.path):
            parts = line.split()
            if parts and parts[0] == 'gone':
                gone = float(parts[1])
            elif len(parts) == 3:
                rss.append((float(parts[0]), int(parts[2]) / 1024))
        return rss, gone


def app_events(lines):
    rx = (r'RdClipboardManager|AndroidRuntime|FATAL|OutOfMemory|lowmemorykiller|lmkd|has died|'
          r'am_proc_died|am_kill|JNI DETECTED|Abort message|Fatal signal|libc\s*:')
    return [re.sub(r'^\S+ (\S+)\s+\d+\s+\d+ (\w) ', r'\1 \2 ', l)[:220] for l in lines if re.search(rx, l)]


def kotlin_too_large(lines):
    return sum(1 for l in lines if 'RdClipboardManager' in l and 'too large' in l)


def ensure_app():
    """Re-launch the service and the controller if the app process went away (a master crash)."""
    global CTL, PID
    p = app.pid()
    if p and p == PID and CTL.is_alive() and not CTL.result.get('end'):
        return True
    log('  app pid %s -> %s, controller %s: restarting the service' % (PID, p, json.dumps(CTL.result)))
    CTL.close()
    if not app.start_service():
        log('  the service did not start again')
        return False
    adb('forward', 'tcp:21118', 'tcp:21118')
    time.sleep(5)
    PID = app.pid()
    CTL = app.open_ctl('e2eclip2')
    log('  controller again: %s, app pid changed: %s' % (json.dumps(CTL.result), PID != p))
    time.sleep(6)
    return CTL.result.get('login') == 'ok'


def readback(tag, want):
    if not ensure_app():
        return 'app not running'
    r = app.paste_readback(want)
    log('  readback %s: %s' % (tag, r))
    return r


def record(step, **kw):
    r = {'step': step, **kw}
    RESULTS.append(r)
    log('[%s] %s' % (step, json.dumps({k: v for k, v in kw.items()})))
    return r


def big_case(tag, clips, settle=15):
    """Send one message, measure VmHWM/VmRSS around it, and report what the app did with it."""
    if not ensure_app():
        return record(tag, outcome='app not running before the case')
    p = PID
    LC.new()
    time.sleep(2)
    sh('echo 5 > /proc/%s/clear_refs' % p)
    time.sleep(1)
    base = mem(p)
    mi0 = meminfo(tag + '-before')
    data = wire(clips)
    s = Sampler(p, tag)
    time.sleep(1)
    t0 = time.time()
    CTL.send_raw(data)
    time.sleep(settle)
    after = mem(p) if app.pid() == p else {}
    rss, gone = s.stop()
    mi1 = meminfo(tag + '-after') if app.pid() == p else {}
    lines = LC.new()
    peak = max((x[1] for x in rss), default=0)
    drops = app.app_logs('Dropping clipboard message')
    return record(tag, wire_bytes=len(data), entries=len(clips),
                  base_rss=base.get('VmRSS'), hwm_after=after.get('VmHWM'), rss_after=after.get('VmRSS'),
                  hwm_delta=round(after['VmHWM'] - base['VmRSS'], 1) if after.get('VmHWM') else None,
                  sampled_peak_rss=round(peak, 1), sampled_peak_delta=round(peak - base['VmRSS'], 1) if peak else None,
                  samples=len(rss), process_gone=gone is not None, alive_after=app.pid() == p,
                  meminfo_before=mi0, meminfo_after=mi1, kotlin_too_large=kotlin_too_large(lines),
                  rust_drop_lines=[l[-160:] for l in drops][-3:], events=app_events(lines)[-12:],
                  seconds=round(time.time() - t0, 1))


# --- setup ---------------------------------------------------------------------------------------
app.boot_and_install(APK)
app.configure('N')
log('app uid %s' % app.uid())
for prop in ('dalvik.vm.heapgrowthlimit', 'dalvik.vm.heapsize', 'ro.debuggable', 'dalvik.vm.checkjni',
             'ro.kernel.android.checkjni'):
    log('  %s=%s' % (prop, sh('getprop ' + prop).strip()))
log('  MemTotal: %s' % sh('grep MemTotal /proc/meminfo').strip())
if not app.start_service():
    log('FAIL: the service did not start')
    sys.exit(1)
adb('forward', 'tcp:21118', 'tcp:21118')
local = os.path.join(OUT, 'mem.sh')
with open(local, 'w', newline='\n') as f:
    f.write(SAMPLER)
adb('push', local, '/data/local/tmp/mem.sh')
time.sleep(5)
LC = app.Logcat()
PID = app.pid()
CTL = app.open_ctl('e2eclip')
log('controller login: %s; app pid found: %s; base %s' % (json.dumps(CTL.result), bool(PID), json.dumps(mem(PID))))
time.sleep(8)

# --- 1-4 ordinary copies -------------------------------------------------------------------------
m = marker('t')
CTL.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[text_clip(m)])))
time.sleep(3)
record('1-text', readback=readback('1-text', m), events=app_events(LC.new())[-6:])

m = marker('h')
html = pb.Clipboard(compress=True, content=zstd(('<html><body><b>%s</b> rich text</body></html>' % m).encode()),
                    format=pb.ClipboardFormat.Html)
CTL.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[text_clip(m), html])))
time.sleep(3)
record('2-text+html', readback=readback('2-text+html', m), events=app_events(LC.new())[-6:])

W, H = 1920, 1080
img = Image.new('RGBA', (W, H))
img.putdata([((x * 255) // W, (y * 255) // H, ((x + y) * 7) & 255, 255) for y in range(H) for x in range(W)])
rgba = img.tobytes()
png = io.BytesIO()
img.save(png, 'PNG')
png = png.getvalue()
img_clips = [pb.Clipboard(compress=True, content=zstd(rgba), width=W, height=H, format=pb.ClipboardFormat.ImageRgba),
             pb.Clipboard(compress=True, content=zstd(png), format=pb.ClipboardFormat.ImagePng)]
log('image: RGBA %d bytes (zstd %d), PNG %d bytes' % (len(rgba), len(img_clips[0].content), len(png)))
m = marker('i')
LC.new()
CTL.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=img_clips + [text_clip(m)])))
time.sleep(4)
record('3-image+text', readback=readback('3-image+text', m), events=app_events(LC.new())[-6:])

CTL.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=img_clips)))
time.sleep(4)
ev = app_events(LC.new())
record('4-image-only', kotlin_no_text=sum('No text content in clipboard' in l for l in ev), events=ev[-6:])

# --- 5 many messages in a row --------------------------------------------------------------------
N, SIZE = 26, 24 << 20
one = wire([text_clip('B' * SIZE)])
LC.new()
sh('echo 5 > /proc/%s/clear_refs' % PID)
time.sleep(1)
base = mem(PID)
s = Sampler(PID, '5-sequence')
admitted, t0 = 0, time.time()
for i in range(N):
    CTL.send_raw(one)
    end = time.time() + 30
    got = 0
    while time.time() < end and not got:
        time.sleep(0.3)
        got = kotlin_too_large(LC.new())
    admitted += got
    if not got:
        log('  message %d: no Kotlin warning within 30 s' % (i + 1))
time.sleep(3)
admitted += kotlin_too_large(LC.new())
after = mem(PID) if app.pid() == PID else {}
rss, gone = s.stop()
drops = app.app_logs('Dropping clipboard message')
m = marker('s')
CTL.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[text_clip(m)])))
time.sleep(3)
record('5-sequence', messages=N, entry_mib=SIZE >> 20, total_mib=N * SIZE >> 20, wire_bytes_each=len(one),
       reached_kotlin=admitted, seconds=round(time.time() - t0, 1), base_rss=base.get('VmRSS'),
       hwm_after=after.get('VmHWM'), rss_after=after.get('VmRSS'),
       hwm_delta=round(after['VmHWM'] - base['VmRSS'], 1) if after.get('VmHWM') else None,
       rss_growth=round(after['VmRSS'] - base['VmRSS'], 1) if after.get('VmRSS') else None, process_gone=gone is not None,
       rust_drop_lines=[l[-160:] for l in drops][-3:], small_copy_after=readback('5-after', m))

# --- 6 over budget, 7 fits (information) ---------------------------------------------------------
BIG = 200 << 20
big = text_clip('A' * BIG)
log('200 MiB text entry: zstd %d bytes' % len(big.content))
r6 = big_case('6-over-budget-4x200MiB', [big] * 4)
m = marker('o')
if ensure_app():
    CTL.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[text_clip(m)])))
    time.sleep(3)
r6['small_copy_after'] = readback('6-after', m)
log('  6: small copy after: %s' % r6['small_copy_after'])

r7 = big_case('7-fits-1x200MiB', [big])
m = marker('f')
if ensure_app():
    CTL.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[text_clip(m)])))
    time.sleep(3)
r7['small_copy_after'] = readback('7-after', m)
log('  7: small copy after: %s' % r7['small_copy_after'])

keep(app.dump(), 'end')
save('app-clipboard-log.txt', '\n'.join(app.app_logs('[Cc]lipboard')))
with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
log('--- summary (VARIANT=%s)' % os.environ.get('VARIANT', '?'))
for r in RESULTS:
    keys = ('readback', 'kotlin_no_text', 'reached_kotlin', 'small_copy_after', 'hwm_delta', 'rss_after', 'base_rss',
            'sampled_peak_delta', 'alive_after', 'process_gone', 'rust_drop_lines', 'kotlin_too_large')
    log('%-26s %s' % (r['step'], json.dumps({k: r[k] for k in keys if k in r})))
CTL.close()
LC.p.terminate()
sys.exit(0)
