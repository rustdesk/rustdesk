#!/usr/bin/env python3
"""PR #17407 e2e (throwaway): the Android approval dialog for a port-forward request, Estonian UI.

  approval.py <before.apk> <after.apk> <out dir>

The emulator runs the app as the controlled side; a direct-IP protocol client on the runner sends a
port-forward login without a password, so the app asks in its approval dialog. Each APK is measured
at 320 dp and 411 dp wide. Only dp measurements and pass/fail lines are printed; screenshots and UI
dumps (which show the device ID) go to <out dir> for sealing.
"""
import hashlib
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import message_pb2 as pb  # noqa: E402
from ui import center, label, nodes  # noqa: E402

BEFORE, AFTER, OUT = (os.path.abspath(a) for a in sys.argv[1:4])
PKG = 'com.carriez.flutter_hbb'
DATA = '/data/user/0/%s/app_flutter' % PKG
TITLE = 'TCP-tunneldamine'
os.makedirs(OUT, exist_ok=True)
T0 = time.time()
FAILS = []
RESULTS = {}
STEP = 0


def log(msg):
    line = '%7.1f %s' % (time.time() - T0, msg)
    print(line, flush=True)
    with open(os.path.join(OUT, 'timeline.txt'), 'a') as f:
        f.write(line + '\n')


def check(name, ok, detail=''):
    log('%s %s%s' % ('PASS' if ok else 'FAIL', name, ' - ' + detail if detail else ''))
    if not ok:
        FAILS.append(name)


def adb(*args, timeout=120):
    try:
        return subprocess.run(('adb',) + args, capture_output=True, text=True, errors='replace',
                              timeout=timeout).stdout
    except subprocess.TimeoutExpired:
        return ''


def sh(cmd, timeout=120):
    return adb('shell', cmd, timeout=timeout)


def dump():
    xml = os.path.join(OUT, 'cur.xml')
    for _ in range(3):
        if os.path.exists(xml):
            os.remove(xml)
        sh('uiautomator dump /sdcard/ui.xml', timeout=40)
        adb('pull', '/sdcard/ui.xml', xml, timeout=40)
        try:
            return nodes(xml)
        except Exception:
            time.sleep(1)
    return []


def keep(ns, tag):
    global STEP
    STEP += 1
    base = os.path.join(OUT, '%02d-%s' % (STEP, tag))
    with open(base + '.txt', 'w') as f:
        for n in ns:
            f.write('%s click=%d en=%d %s "%s"\n' % (n['b'], n['click'], n['enabled'],
                                                    n['cls'].split('.')[-1], label(n)))
    with open(base + '.png', 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True,
                               timeout=60).stdout)
    return base + '.png'


def ink_bands(png, x0, x1, y0, y1):
    """Text lines in a box of the screenshot: runs of rows holding dark (text) pixels."""
    from PIL import Image
    im = Image.open(png).convert('L')
    bands, run = [], 0
    for y in range(y0, y1):
        dark = any(im.getpixel((x, y)) < 110 for x in range(x0, x1))
        if dark:
            run += 1
        elif run:
            bands.append(run)
            run = 0
    if run:
        bands.append(run)
    return [b for b in bands if b >= 4]


def find(ns, rx, lowest=False):
    hits = [n for n in ns if n['enabled'] and re.search(rx, label(n))]
    if not hits:
        return None
    return center(max(hits, key=lambda n: n['b'][1]) if lowest else hits[0])


def tap(xy):
    sh('input tap %d %d' % xy)


# A first start of the service, in the order to answer when several show. App strings are Estonian
# (lang = 'et'); system dialogs stay English.
ANSWERS = [r'^(I Agree|Nõustun)$', r'^(Choose folder|Vali kaust)$', r'^USE THIS FOLDER$', r'^(ALLOW|Allow)$',
           r'^(Skip|Jäta vahele)$', r'^(Start now|Start)$', r'^Entire screen$', r'^A single app$',
           r'^(OK|Ok)$', r'^(Wait|Got it|Continue|While using the app)$']
STOP = r'^(Stop service|Peata teenus)$'
START = r'^(Start service|Käivita teenus)$'
SHARE = r'^(Share screen|Jaga ekraani)'


def start_service(tag):
    sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
    time.sleep(12)
    end = time.time() + 300
    running = 0
    while time.time() < end:
        ns = dump()
        labels = [label(n) for n in ns]
        if any("isn't responding" in l for l in labels) and find(ns, r'^Close app$'):
            log('  %s: closing an app that is not responding' % tag)
            tap(find(ns, r'^Close app$'))
            time.sleep(8)
            continue
        on = any(re.search(STOP, l) for l in labels)
        hit = next((rx for rx in ANSWERS if find(ns, rx)), None)
        if on and not hit:
            running += 1
            if running >= 2:
                keep(ns, tag + '-running')
                return True
            time.sleep(2)
            continue
        if hit:
            log('  %s: answering "%s"' % (tag, [l for l in labels if re.search(hit, l)][0]))
            keep(ns, tag + '-dialog')
            tap(find(ns, hit))
        elif find(ns, START):
            log('  %s: start service' % tag)
            keep(ns, tag + '-start')
            tap(find(ns, START))
        elif find(ns, SHARE, lowest=True):
            tap(find(ns, SHARE, lowest=True))
        else:
            keep(ns, tag + '-unknown')
            if 'com.android.settings' in sh('dumpsys window | grep mCurrentFocus'):
                sh('input keyevent 4')
        time.sleep(3)
    keep(dump(), tag + '-timeout')
    return False


def uid():
    return sh('stat -c %%u /data/user/0/%s' % PKG).strip()


def put(name, text):
    local = os.path.join(OUT, 'push-' + name)
    with open(local, 'w', newline='\n') as f:
        f.write(text)
    adb('push', local, '/data/local/tmp/' + name)
    os.remove(local)
    u = uid()
    sh('cp /data/local/tmp/%s %s/%s && rm /data/local/tmp/%s && chown %s:%s %s/%s && chmod 600 %s/%s'
       ' && restorecon %s/%s' % (name, DATA, name, name, u, u, DATA, name, DATA, name, DATA, name))


def configure():
    opts = {'direct-server': 'Y', 'enable-tunnel': 'Y', 'enable-lan-discovery': 'N',
            'enable-check-update': 'N', 'enable-hwcodec': 'N'}
    put('RustDesk2.toml', "rendezvous_server = ''\nnat_type = 0\nserial = 0\n\n[options]\n"
        + ''.join("%s = '%s'\n" % kv for kv in opts.items()))
    put('RustDesk_local.toml', "[options]\nlang = 'et'\n")
    log('  config: %s' % ' '.join(sh('ls -Z %s/RustDesk2.toml %s/RustDesk_local.toml' % (DATA, DATA)).split()))


# --- the controller: a port-forward login without a password -------------------------------------

def frame(data):
    n = len(data)
    for size, tag in ((0x3F, 0), (0x3FFF, 1), (0x3FFFFF, 2)):
        if n <= size:
            return ((n << 2) | tag).to_bytes(tag + 1, 'little') + data
    return ((n << 2) | 3).to_bytes(4, 'little') + data


class Probe(threading.Thread):
    def __init__(self, hold):
        super().__init__(daemon=True)
        self.hold, self.result, self.stop = hold, {}, threading.Event()

    def run(self):
        r = self.result
        try:
            s = socket.create_connection(('127.0.0.1', 21118), timeout=15)
            buf = b''

            def recv(deadline):
                nonlocal buf
                while True:
                    if buf:
                        head = (buf[0] & 3) + 1
                        if len(buf) >= head:
                            n = int.from_bytes(buf[:head], 'little') >> 2
                            if len(buf) >= head + n:
                                msg = pb.Message()
                                msg.ParseFromString(buf[head:head + n])
                                buf = buf[head + n:]
                                return msg
                    left = deadline - time.time()
                    if left <= 0 or self.stop.is_set():
                        raise TimeoutError
                    s.settimeout(min(left, 1))
                    try:
                        chunk = s.recv(65536)
                    except socket.timeout:
                        continue
                    if not chunk:
                        raise EOFError('closed by the host')
                    buf += chunk

            end = time.time() + 20
            while recv(end).WhichOneof('union') != 'hash':
                pass
            s.sendall(frame(pb.Message(login_request=pb.LoginRequest(
                username='127.0.0.1', my_id='e2eprobe', my_name='e2eprobe', my_platform='Linux',
                session_id=secrets.randbits(63) + 1, version='1.5.5',
                port_forward=pb.PortForward(host='10.0.2.2', port=8000))).SerializeToString()))
            r['sent'] = True
            end = time.time() + self.hold
            while True:
                msg = recv(end)
                kind = msg.WhichOneof('union')
                if kind == 'login_response':
                    lr = msg.login_response
                    r['login'] = 'error: ' + lr.error if lr.WhichOneof('union') == 'error' else 'ok'
        except (TimeoutError, EOFError) as e:
            r.setdefault('end', type(e).__name__ + (': %s' % e if str(e) else ''))
        except Exception as e:  # report, do not hide
            r['error'] = '%s: %s' % (type(e).__name__, e)
        finally:
            try:
                s.close()
            except Exception:
                pass


# --- measuring the dialog ------------------------------------------------------------------------

def measure(tag, density):
    scale = density / 160.0
    px = lambda v: round(v / scale, 1)  # noqa: E731
    probe = Probe(120)
    probe.start()
    ns, title = [], None
    for _ in range(60):
        ns = dump()
        t = [n for n in ns if label(n).replace('\n', '') == TITLE]
        if t and find(ns, r'^Loobu$'):
            title = t[0]
            break
        time.sleep(1)
    png = keep(ns, tag)
    if not title:
        check('%s: the approval dialog showed "%s"' % (tag, TITLE), False, json.dumps(probe.result))
        probe.stop.set()
        return
    w = int(re.search(r'(\d+)x(\d+)', sh('wm size').splitlines()[-1]).group(1))
    tx0, ty0, tx1, ty1 = title['b']
    # The close IconButton: an unlabeled clickable on the title row.
    row = [n for n in ns if n['click'] and not label(n) and n['b'][1] < ty1 and n['b'][3] > ty0
           and n['b'][0] >= tx0]
    btn = max(row, key=lambda n: n['b'][2]) if row else None
    m = {'screen_dp': px(w), 'title_w_dp': px(tx1 - tx0), 'title_h_dp': px(ty1 - ty0),
         'title_left_dp': px(tx0)}
    if btn:
        bx0, _, bx1, _ = btn['b']
        m.update({'close_left_dp': px(bx0), 'close_right_dp': px(bx1),
                  'close_gap_to_screen_edge_dp': px(w - bx1)})
        # The title's semantics node is the whole row; count text lines left of the close button.
        m['title_text_lines'] = len(ink_bands(png, tx0, min(bx0, tx1), ty0, ty1))
    RESULTS[tag] = m
    log('  %s: %s' % (tag, json.dumps(m)))
    tap(find(ns, r'^Loobu$', lowest=True))
    time.sleep(3)
    probe.stop.set()
    probe.join(10)
    log('  %s: controller %s' % (tag, json.dumps(probe.result)))
    keep(dump(), tag + '-dismissed')


def phase(name, apk, first):
    log('--- %s' % name)
    log('install: %s' % adb('install', '-r', apk, timeout=300).strip().splitlines()[-1:])
    for grant in ('pm grant %s android.permission.POST_NOTIFICATIONS', 'appops set %s SYSTEM_ALERT_WINDOW allow',
                  'appops set %s PROJECT_MEDIA allow'):
        sh(grant % PKG)
    if first:
        sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
        time.sleep(20)
        ns = dump()
        keep(ns, 'first-launch')
        if find(ns, r'^Close app$'):
            tap(find(ns, r'^Close app$'))
            time.sleep(8)
    sh('am force-stop ' + PKG)
    time.sleep(2)
    if first:
        configure()
    sh('wm density 540')
    time.sleep(3)
    check('%s: the service started' % name, start_service(name))
    adb('forward', 'tcp:21118', 'tcp:21118')
    time.sleep(5)
    for density in (540, 420):
        sh('wm density %d' % density)
        time.sleep(6)
        measure('%s-%ddp' % (name, round(1080 / (density / 160.0))), density)
        time.sleep(3)


adb('wait-for-device')
log('Android %s, API %s, %s' % (sh('getprop ro.build.version.release').strip(),
                                sh('getprop ro.build.version.sdk').strip(), sh('wm size').strip()))
sh('settings put secure immersive_mode_confirmations confirmed')
adb('root')
time.sleep(3)
adb('wait-for-device')
time.sleep(45)
phase('before', BEFORE, True)
phase('after', AFTER, False)
sh('wm density reset')

b320, a320 = RESULTS.get('before-320dp', {}), RESULTS.get('after-320dp', {})
b411, a411 = RESULTS.get('before-411dp', {}), RESULTS.get('after-411dp', {})
if b320 and a320:
    check('320 dp: before, the title stays on one line and pushes the close button toward the screen edge'
          ' (less than the 64 dp of dialog inset + title padding)',
          b320.get('title_text_lines') == 1 and b320.get('close_gap_to_screen_edge_dp', 99) < 60, json.dumps(b320))
    check('320 dp: after, the title wraps to two lines and the close button keeps the 64 dp gap',
          a320.get('title_text_lines') == 2 and abs(a320.get('close_gap_to_screen_edge_dp', 0) - 64) <= 2,
          json.dumps(a320))
if b411 and a411:
    same = all(b411.get(k, -1) == a411.get(k, -2) for k in
               ('title_w_dp', 'title_h_dp', 'title_left_dp', 'close_left_dp', 'close_right_dp', 'title_text_lines'))
    check('411 dp: the title fits on one line and the layout is the same before and after',
          same and a411.get('title_text_lines') == 1, '%s vs %s' % (json.dumps(b411), json.dumps(a411)))
with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
log('%d checks failed%s' % (len(FAILS), ': ' + '; '.join(FAILS) if FAILS else ''))
sys.exit(1 if FAILS else 0)
