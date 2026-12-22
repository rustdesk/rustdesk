"""Shared helpers for l4.py and l1.py: the app setup, UI driving and protocol controller of a1.py
(refs/e2e/fix-r17407-a1-harness), copied so a1.py stays unchanged."""
import hashlib
import os
import re
import secrets
import socket
import subprocess
import threading
import time

import message_pb2 as pb  # noqa: E402
from ui import center, label, nodes  # noqa: E402

PKG = 'com.carriez.flutter_hbb'
DATA = '/data/user/0/%s/app_flutter' % PKG
PW = os.environ['RD_PW']
OUT = None
T0 = time.time()
STEP = [0]


def init(out):
    global OUT
    OUT = out
    os.makedirs(OUT, exist_ok=True)


def scrub(s):
    s = s.replace(PW, '<pw>')
    return re.sub(r'\d[\d ]{7,}\d', '<num>', s)


def log(msg):
    line = '%7.1f %s' % (time.time() - T0, scrub(msg))
    print(line, flush=True)
    with open(os.path.join(OUT, 'timeline.txt'), 'a') as f:
        f.write(line + '\n')


def adb(*args, timeout=120):
    try:
        return subprocess.run(('adb',) + args, capture_output=True, text=True, errors='replace',
                              timeout=timeout).stdout
    except subprocess.TimeoutExpired:
        return ''


def sh(cmd, timeout=120):
    return adb('shell', cmd, timeout=timeout)


def save(name, text):
    with open(os.path.join(OUT, name), 'w') as f:
        f.write(text)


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
    STEP[0] += 1
    base = os.path.join(OUT, '%02d-%s' % (STEP[0], tag))
    with open(base + '.txt', 'w') as f:
        for n in ns:
            f.write('%s click=%d en=%d %s "%s"\n' % (n['b'], n['click'], n['enabled'],
                                                    n['cls'].split('.')[-1], label(n)))
    with open(base + '.png', 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True,
                               timeout=60).stdout)


def find(ns, rx, lowest=False):
    hits = [n for n in ns if n['enabled'] and re.search(rx, label(n))]
    if not hits:
        return None
    return center(max(hits, key=lambda n: n['b'][1]) if lowest else hits[0])


def tap(xy):
    sh('input tap %d %d' % xy)


def handle_anr(ns):
    labels = [label(n) for n in ns]
    if any(("isn't responding" in l) or ('keeps stopping' in l) or ('has stopped' in l) for l in labels) \
            and find(ns, r'^Close app$'):
        log('  closing a "not responding" / "keeps stopping" dialog')
        tap(find(ns, r'^Close app$'))
        time.sleep(6)
        return True
    return False


ANSWERS = [r'^I Agree$', r'^Choose folder$', r'^USE THIS FOLDER$', r'^(ALLOW|Allow)$', r'^Skip$',
           r'^(Start now|Start)$', r'^Entire screen$', r'^A single app$', r'^(OK|Ok)$',
           r'^(Wait|Got it|Continue|While using the app)$']


def start_service():
    sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
    time.sleep(12)
    end = time.time() + 300
    running = 0
    while time.time() < end:
        ns = dump()
        if handle_anr(ns):
            continue
        labels = [label(n) for n in ns]
        on = any(re.search(r'^Stop service$', l) for l in labels)
        hit = next((rx for rx in ANSWERS if find(ns, rx)), None)
        if on and not hit:
            running += 1
            if running >= 2:
                keep(ns, 'service-running')
                return True
            time.sleep(2)
            continue
        if hit:
            log('  answering "%s"' % [l for l in labels if re.search(hit, l)][0])
            keep(ns, 'service-dialog')
            tap(find(ns, hit))
        elif find(ns, r'^Start service$'):
            log('  start service')
            tap(find(ns, r'^Start service$'))
        elif find(ns, r'^Share screen', lowest=True):
            tap(find(ns, r'^Share screen', lowest=True))
        else:
            keep(ns, 'service-unknown')
            if 'com.android.settings' in sh('dumpsys window | grep mCurrentFocus'):
                sh('input keyevent 4')
        time.sleep(3)
    keep(dump(), 'service-timeout')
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


def configure(lan_discovery):
    opts = {'direct-server': 'Y', 'enable-tunnel': 'Y', 'enable-lan-discovery': lan_discovery,
            'enable-check-update': 'N', 'enable-hwcodec': 'N'}
    put('RustDesk2.toml', "rendezvous_server = ''\nnat_type = 0\nserial = 0\n\n[options]\n"
        + ''.join("%s = '%s'\n" % kv for kv in opts.items()))
    put('RustDesk.toml', "password = '%s'\n" % PW)
    log('  config: %s' % ' '.join(sh('ls -Z %s/RustDesk2.toml %s/RustDesk.toml' % (DATA, DATA)).split()))


def boot_and_install(apk):
    adb('wait-for-device')
    log('Android %s, API %s, %s' % (sh('getprop ro.build.version.release').strip(),
                                    sh('getprop ro.build.version.sdk').strip(), sh('wm size').strip()))
    sh('settings put secure immersive_mode_confirmations confirmed')
    sh('settings put global heads_up_notifications_enabled 0')
    adb('root')
    time.sleep(3)
    adb('wait-for-device')
    time.sleep(45)
    log('install: %s' % adb('install', '-r', apk, timeout=300).strip().splitlines()[-1:])
    for grant in ('pm grant %s android.permission.POST_NOTIFICATIONS', 'appops set %s SYSTEM_ALERT_WINDOW allow',
                  'appops set %s PROJECT_MEDIA allow', 'pm grant %s android.permission.RECORD_AUDIO'):
        sh(grant % PKG)
    sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
    time.sleep(20)
    ns = dump()
    keep(ns, 'first-launch')
    handle_anr(ns)
    sh('am force-stop ' + PKG)
    time.sleep(2)


def pid():
    p = sh('pidof %s' % PKG).split()
    return p[0] if p else None


def app_logs(pattern):
    """Lines of the app's own (Rust) log files that match an extended regex. Release builds write them
    through Kotlin into the log folder picked at the first start (shared storage), or the app's dir."""
    return sh("grep -r -h -I -E '%s' /data/media/0 /data/user/0/%s 2>/dev/null" % (pattern, PKG),
              timeout=60).splitlines()


def app_log_files():
    return sh("grep -r -l -I -E 'rendezvous|lan discovery|Dropping clipboard' /data/media/0 /data/user/0/%s "
              "2>/dev/null | head -5" % PKG, timeout=60).split()


class Logcat:
    def __init__(self):
        self.path = os.path.join(OUT, 'logcat.txt')
        self.f = open(self.path, 'w')
        self.p = subprocess.Popen(['adb', 'logcat', '-v', 'threadtime'], stdout=self.f,
                                  stderr=subprocess.STDOUT)
        self.pos = 0

    def new(self):
        self.f.flush()
        with open(self.path, errors='replace') as f:
            f.seek(self.pos)
            text = f.read()
            self.pos = f.tell()
        return text.splitlines()


def frame(data):
    n = len(data)
    for size, tag in ((0x3F, 0), (0x3FFF, 1), (0x3FFFFF, 2)):
        if n <= size:
            return ((n << 2) | tag).to_bytes(tag + 1, 'little') + data
    return ((n << 2) | 3).to_bytes(4, 'little') + data


class Ctl(threading.Thread):
    """A direct-IP remote-desktop controller logging in with the permanent password over
    127.0.0.1:21118 (adb forward). It keeps reading so video frames do not back up."""

    def __init__(self, name):
        super().__init__(daemon=True)
        self.name = name
        self.result, self.counts = {}, {}
        self.logged, self.stop = threading.Event(), threading.Event()
        self.sock, self.buf = None, b''
        self.lock = threading.Lock()

    def _fill(self, deadline):
        left = deadline - time.time()
        if left <= 0 or self.stop.is_set():
            raise TimeoutError
        self.sock.settimeout(min(left, 1))
        try:
            chunk = self.sock.recv(1 << 20)
        except socket.timeout:
            return
        if not chunk:
            raise EOFError('closed by the host')
        self.buf += chunk

    def recv(self, timeout):
        deadline = time.time() + timeout
        while True:
            if self.buf:
                head = (self.buf[0] & 3) + 1
                if len(self.buf) >= head:
                    n = int.from_bytes(self.buf[:head], 'little') >> 2
                    if len(self.buf) >= head + n:
                        msg = pb.Message()
                        msg.ParseFromString(self.buf[head:head + n])
                        self.buf = self.buf[head + n:]
                        kind = msg.WhichOneof('union')
                        self.counts[kind] = self.counts.get(kind, 0) + 1
                        if kind == 'test_delay' and not msg.test_delay.from_client:
                            self.send(msg)
                        return msg
            self._fill(deadline)

    def send(self, msg):
        self.send_raw(frame(msg.SerializeToString()))

    def send_raw(self, data):
        with self.lock:
            self.sock.sendall(data)

    def run(self):
        r = self.result
        try:
            self.sock = socket.create_connection(('127.0.0.1', 21118), timeout=15)
            while True:
                m = self.recv(30)
                if m.WhichOneof('union') == 'hash':
                    break
            lr = pb.LoginRequest(username='127.0.0.1', my_id=self.name, my_name=self.name,
                                 my_platform='Linux', session_id=secrets.randbits(63) + 1, version='1.5.5')
            first = hashlib.sha256(PW.encode() + m.hash.salt.encode()).digest()
            lr.password = hashlib.sha256(first + m.hash.challenge.encode()).digest()
            lr.option.CopyFrom(pb.OptionMessage(
                supported_decoding=pb.SupportedDecoding(ability_vp8=1, ability_vp9=1,
                                                        prefer=pb.SupportedDecoding.VP8),
                disable_audio=pb.OptionMessage.Yes))
            self.send(pb.Message(login_request=lr))
            end = time.time() + 120
            while True:
                m = self.recv(max(1, end - time.time()))
                if m.WhichOneof('union') == 'login_response':
                    x = m.login_response
                    r['login'] = 'error: ' + x.error if x.WhichOneof('union') == 'error' else 'ok'
                    break
            self.logged.set()
            if r['login'] != 'ok':
                return
            while not self.stop.is_set():
                try:
                    self.recv(1)
                except TimeoutError:
                    pass
        except (TimeoutError, EOFError) as e:
            if not self.stop.is_set():
                r.setdefault('end', type(e).__name__ + (': %s' % e if str(e) else ''))
        except Exception as e:  # report, do not hide
            if not self.stop.is_set():
                r['error'] = '%s: %s' % (type(e).__name__, e)
        finally:
            self.logged.set()

    def close(self):
        self.stop.set()
        for f in (lambda: self.sock.shutdown(socket.SHUT_RDWR), lambda: self.sock.close()):
            try:
                f()
            except Exception:
                pass
        self.join(10)


def open_ctl(name, wait=60):
    c = Ctl(name)
    c.start()
    c.logged.wait(wait)
    return c


def paste_readback(want):
    """Paste into the Connection tab's ID field (non-numeric text is kept as typed) and look for
    `want` among the visible labels (a1.py step 7)."""
    ns = dump()
    tab = find(ns, r'^Connection\s+Tab 1 of')
    if not tab:
        keep(ns, 'clip-no-tab')
        return 'no Connection tab'
    tap(tab)
    time.sleep(3)
    ns = dump()
    edits = [n for n in ns if n['cls'].endswith('EditText')]
    if not edits:
        keep(ns, 'clip-no-edit')
        return 'no text field'
    field = center(edits[0])
    result = 'not pasted'
    seen = ''
    for how, cmd in (('ctrl+v', 'input keycombination 113 50'), ('KEYCODE_PASTE', 'input keyevent 279'),
                     ('long-press Paste', None)):
        tap(field)
        time.sleep(2)
        if cmd:
            sh(cmd)
        else:
            sh('input swipe %d %d %d %d 900' % (field + field))
            time.sleep(2)
            p = find(dump(), r'^(Paste|PASTE)$')
            if p:
                tap(p)
        time.sleep(2)
        ns = dump()
        texts = [label(n) for n in ns if n['cls'].endswith('EditText')]
        seen = texts[0][:60] if texts else ''
        if any(want in label(n) for n in ns):
            result = 'pasted (%s)' % how
            break
    keep(ns, 'clip-readback')
    if not result.startswith('pasted'):
        result += ' (field shows %r)' % seen
    sh('input keycombination 113 29')
    sh('input keyevent 67')
    sh('input keyevent 4')
    time.sleep(1)
    tab = find(dump(), r'^Share screen\s+Tab 3 of')
    if tab:
        tap(tab)
    return result
