#!/usr/bin/env python3
"""r17407 item A1 fix e2e (throwaway): an Android host must not start screen capture or audio recording
for an accepted TCP tunnel (port forward), must label it "TCP tunneling" in its notifications, and a
tunnel must not keep capture on after the desktop session ends. Run on a master APK and a fixed APK.

  a1.py <apk> <out dir>        (password in RD_PW)

The emulator runs the app as the controlled side with a permanent password. Protocol clients on the
runner connect to 127.0.0.1:21118 (adb forward): tunnels to an echo server on the runner
(10.0.2.2:18000 from the emulator) and remote-desktop sessions. Each step records the app's
capture log lines (logcat LOG_SERVICE), the state of its "RustDeskVD" virtual display, its audio
recordings, its notifications and the connection cards. Only filtered lines are printed; full dumps
go to <out dir> for sealing.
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

APK, OUT = (os.path.abspath(a) for a in sys.argv[1:3])
PW = os.environ['RD_PW']
PKG = 'com.carriez.flutter_hbb'
DATA = '/data/user/0/%s/app_flutter' % PKG
ECHO_PORT = 18000
os.makedirs(OUT, exist_ok=True)
T0 = time.time()
STEP = 0
RESULTS = []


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


def find(ns, rx, lowest=False):
    hits = [n for n in ns if n['enabled'] and re.search(rx, label(n))]
    if not hits:
        return None
    return center(max(hits, key=lambda n: n['b'][1]) if lowest else hits[0])


def tap(xy):
    sh('input tap %d %d' % xy)


def handle_anr(ns):
    labels = [label(n) for n in ns]
    if any("isn't responding" in l for l in labels) and find(ns, r'^Close app$'):
        log('  closing an app that is not responding')
        tap(find(ns, r'^Close app$'))
        time.sleep(6)
        return True
    return False


# --- app setup (from the #17407 approval harness) --------------------------------------------------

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


def configure():
    opts = {'direct-server': 'Y', 'enable-tunnel': 'Y', 'enable-lan-discovery': 'N',
            'enable-check-update': 'N', 'enable-hwcodec': 'N'}
    put('RustDesk2.toml', "rendezvous_server = ''\nnat_type = 0\nserial = 0\n\n[options]\n"
        + ''.join("%s = '%s'\n" % kv for kv in opts.items()))
    put('RustDesk.toml', "password = '%s'\n" % PW)
    log('  config: %s' % ' '.join(sh('ls -Z %s/RustDesk2.toml %s/RustDesk.toml' % (DATA, DATA)).split()))


# --- the target of the tunnels -------------------------------------------------------------------

class Echo(threading.Thread):
    def __init__(self):
        super().__init__(daemon=True)
        self.srv = socket.socket()
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(('0.0.0.0', ECHO_PORT))
        self.srv.listen(16)
        self.accepted = 0

    def run(self):
        while True:
            c, _ = self.srv.accept()
            self.accepted += 1
            threading.Thread(target=self.serve, args=(c,), daemon=True).start()

    @staticmethod
    def serve(c):
        try:
            while True:
                d = c.recv(65536)
                if not d:
                    break
                c.sendall(b'ECHO:' + d)
        except OSError:
            pass
        finally:
            c.close()


# --- the controllers -----------------------------------------------------------------------------

def frame(data):
    n = len(data)
    for size, tag in ((0x3F, 0), (0x3FFF, 1), (0x3FFFFF, 2)):
        if n <= size:
            return ((n << 2) | tag).to_bytes(tag + 1, 'little') + data
    return ((n << 2) | 3).to_bytes(4, 'little') + data


class Ctl(threading.Thread):
    """One direct-IP controller: a tunnel to the echo server or a remote-desktop session, logging in
    with the permanent password or without one (the host then asks in its approval dialog)."""

    def __init__(self, name, password, tunnel, my_id=None, file_transfer=False):
        super().__init__(daemon=True)
        self.name, self.password, self.tunnel = name, password, tunnel
        self.file_transfer = file_transfer
        self.my_id = my_id or name
        self.result, self.counts = {}, {}
        self.logged, self.stop = threading.Event(), threading.Event()
        self.sock, self.buf = None, b''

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
        self.sock.sendall(frame(msg.SerializeToString()))

    def run(self):
        r = self.result
        try:
            self.sock = socket.create_connection(('127.0.0.1', 21118), timeout=15)
            while True:
                m = self.recv(30)
                if m.WhichOneof('union') == 'hash':
                    break
            lr = pb.LoginRequest(username='127.0.0.1', my_id=self.my_id, my_name=self.name,
                                 my_platform='Linux', session_id=secrets.randbits(63) + 1, version='1.5.5')
            if self.password:
                first = hashlib.sha256(PW.encode() + m.hash.salt.encode()).digest()
                lr.password = hashlib.sha256(first + m.hash.challenge.encode()).digest()
            if self.tunnel:
                lr.port_forward.CopyFrom(pb.PortForward(host='10.0.2.2', port=ECHO_PORT))
            elif self.file_transfer:
                lr.file_transfer.CopyFrom(pb.FileTransfer(dir='', show_hidden=False))
            else:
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
            if r['login'] != 'ok' or self.tunnel:
                return  # the tunnel is raw from here; the main thread drives it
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

    def send_clipboard(self, text):
        """An ordinary text copy as a 1.5 controller sends it: one zstd-compressed Text entry."""
        import zstandard
        cb = pb.Clipboard(compress=True, content=zstandard.ZstdCompressor(level=3).compress(text.encode()),
                          format=pb.ClipboardFormat.Text)
        self.send(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[cb])))

    def echo(self):
        """Send a line through the tunnel and wait for the echo server's answer."""
        payload = b'ping-' + secrets.token_hex(6).encode() + b'\n'
        want = b'ECHO:' + payload
        data, end = self.buf, time.time() + 15
        try:
            self.sock.sendall(payload)
            while want not in data and time.time() < end:
                self.sock.settimeout(1)
                try:
                    chunk = self.sock.recv(65536)
                except socket.timeout:
                    continue
                if not chunk:
                    break
                data += chunk
        except OSError as e:
            return 'error %s' % type(e).__name__
        self.buf = b''
        return 'ok (%d bytes back)' % len(want) if want in data else 'no echo'

    def close(self):
        self.stop.set()
        try:
            self.sock.shutdown(socket.SHUT_RDWR)
        except Exception:
            pass
        try:
            self.sock.close()
        except Exception:
            pass
        self.join(10)


# --- observing the host --------------------------------------------------------------------------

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


CAPTURE_RX = re.compile(r'Start Capture|Stop Capture|stop_capture|audio recorder|startRawVideoRecorder|'
                        r'createOrSetVirtualDisplay|startCapture fail|MediaProjection stopped|'
                        r'destroy service|AudioRecord|createAudioRecorder|start recording|pause recording')


def vd_states():
    text = sh('dumpsys display')
    save('dumpsys-display-%02d.txt' % STEP, text)
    m = re.search(r'DisplayDeviceInfo\{"RustDeskVD".*?\bstate (\w+).*?\n(.*?)\n\n', text, re.S)
    if not m:
        return 'no RustDeskVD'
    surface = re.search(r'mCurrentSurface=(\S+)', m.group(2))
    stack = re.search(r'mCurrentLayerStack=(-?\d+)', m.group(2))
    return 'device state %s, surface %s, layer stack %s' % (
        m.group(1), ('null' if surface.group(1) == 'null' else 'set') if surface else '?',
        stack.group(1) if stack else '?')


def notifications():
    text = sh('dumpsys notification --noredact')
    save('dumpsys-notification-%02d.txt' % STEP, text)
    out = []
    for block in text.split('NotificationRecord(')[1:]:
        if 'pkg=' + PKG not in block.split('\n', 1)[0]:
            continue
        nid = re.search(r'\bid=(-?\d+)', block)
        title = re.search(r'android\.title=\w+ \((.*?)\)\n', block)
        body = re.search(r'android\.text=\w+ \((.*?)\)\n', block)
        out.append('id=%s "%s" / "%s"' % (nid.group(1) if nid else '?', title.group(1) if title else '',
                                         body.group(1) if body else ''))
    return out


def rec_active(text):
    """AudioRecord sessions AudioService reports active right now (RecordActivityMonitor)."""
    m = re.search(r'RecordActivityMonitor dump time.*?(?=Events log|\Z)', text, re.S)
    return len(re.findall(r'riid \d+; active\? true', m.group(0))) if m else -1


def audio(app_uid):
    text = sh('dumpsys audio')
    save('dumpsys-audio-%02d.txt' % STEP, text)
    REC[0] = rec_active(text)
    flinger = sh('dumpsys media.audio_flinger')
    save('dumpsys-audioflinger-%02d.txt' % STEP, flinger)
    rec = [l.strip() for l in text.splitlines()
           if ('uid:%s' % app_uid in l or PKG in l) and re.search(r'(?i)record|source|session', l)]
    active = re.findall(r'(\d+) Tracks? of which (\d+) (?:is|are) active', flinger)
    inputs = len(re.findall(r'Input thread', flinger))
    return {'audio_lines_for_app': rec[-4:], 'input_threads': inputs, 'tracks(total,active)': active}


def projection():
    text = sh('dumpsys media_projection')
    save('dumpsys-media_projection-%02d.txt' % STEP, text)
    return [l.strip() for l in text.splitlines() if l.strip()][:6]


def cards():
    ns = dump()
    keep(ns, 'cards')
    out = []
    for n in ns:
        l = label(n)
        if not l or 'Your device' in l or 'One-time' in l:
            continue
        if re.search(r'(?i)tunnel|share screen|10\.0\.2\.2|e2e|transfer|established', l):
            out.append(l.replace('\n', ' | '))
    return out


LC = None
APP_UID = ''
CPU = {}
REC = [-1]


def cpu():
    """App CPU ticks (utime + stime) since the previous step, and the seconds between."""
    pid = sh('pidof %s' % PKG).split()
    stat = sh('cat /proc/%s/stat' % pid[0]).rsplit(')', 1)[-1].split() if pid else []
    if len(stat) < 13:
        return None
    ticks, now = int(stat[11]) + int(stat[12]), time.time()
    prev = CPU.get(pid[0])
    CPU.clear()
    CPU[pid[0]] = (ticks, now)
    if not prev:
        return None
    return {'ticks': ticks - prev[0], 'seconds': round(now - prev[1], 1)}


def observe(tag, extra=None):
    c = cpu()
    lines = LC.new()
    cap = [l for l in lines if re.search(r' (LOG_SERVICE|mMainActivity|LOG_AUDIO_RECORD_HANDLE|WindowManager)\s*:', l)
           and CAPTURE_RX.search(l)]
    keep(dump(), tag)
    r = {'step': tag, 'app_cpu_since_last_step': c, 'capture_log': [re.sub(r'^\S+ (\S+)\s+\d+\s+\d+ (\w) ', r'\1 \2 ', l) for l in cap],
         'vd_state': vd_states(), 'notifications': notifications(), 'audio': audio(APP_UID)}
    r['capture_on'] = r['vd_state'].startswith('device state ON')
    r['recording_active'] = REC[0]
    if extra:
        r.update(extra)
    RESULTS.append(r)
    log('[%s]' % tag)
    for k, v in r.items():
        if k != 'step':
            log('    %s: %s' % (k, json.dumps(v)))
    return r


def wait_dialog(timeout=60):
    end = time.time() + timeout
    while time.time() < end:
        ns = dump()
        if handle_anr(ns):
            continue
        if find(ns, r'^Dismiss$') and any(re.search(r'^Do you accept\?', label(n)) for n in ns):
            return ns
        time.sleep(1)
    return None


def dialog_title(ns):
    # The title row (Text + close IconButton) sits above "Do you accept?"; the card behind the
    # dialog has its own Dismiss/Accept buttons at about the same height.
    acc = next(n for n in ns if re.search(r'^Do you accept\?', label(n)))
    above = [n for n in ns if label(n) and n['b'][3] <= acc['b'][1]
             and not re.search(r'^(Dismiss|Accept)$', label(n))]
    return label(max(above, key=lambda n: n['b'][3])) if above else ''


def open_ctl(name, password, tunnel, wait=60, **kw):
    c = Ctl(name, password, tunnel, **kw)
    c.start()
    if password:
        c.logged.wait(wait)
    return c


# --- run -----------------------------------------------------------------------------------------

adb('wait-for-device')
log('Android %s, API %s, %s' % (sh('getprop ro.build.version.release').strip(),
                                sh('getprop ro.build.version.sdk').strip(), sh('wm size').strip()))
sh('settings put secure immersive_mode_confirmations confirmed')
sh('settings put global heads_up_notifications_enabled 0')
adb('root')
time.sleep(3)
adb('wait-for-device')
time.sleep(45)
log('install: %s' % adb('install', '-r', APK, timeout=300).strip().splitlines()[-1:])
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
configure()
APP_UID = uid()
log('app uid %s' % APP_UID)
if not start_service():
    log('FAIL: the service did not start')
    sys.exit(1)
adb('forward', 'tcp:21118', 'tcp:21118')
echo_srv = Echo()
echo_srv.start()
time.sleep(5)
LC = Logcat()
time.sleep(2)
observe('0-idle-service-started', {'media_projection': projection()})

# 1. Tunnel accepted by password.
t = open_ctl('e2etunpw', True, True)
log('tunnel/password login: %s' % json.dumps(t.result))
time.sleep(5)
fwd = t.echo()
observe('1a-tunnel-password-open', {'forward': fwd, 'echo_server_accepted': echo_srv.accepted,
                                    'cards': cards(), 'media_projection': projection()})
t.close()
time.sleep(6)
observe('1b-tunnel-password-closed')

# 2. Tunnel without password, rejected in the approval dialog.
t = open_ctl('e2etunrej', False, True)
ns = wait_dialog()
if ns:
    keep(ns, 'dialog-reject')
    time.sleep(2)
    observe('2a-tunnel-request-pending', {'dialog_title': dialog_title(ns)})
    tap(find(ns, r'^Dismiss$', lowest=True))
else:
    log('no approval dialog for e2etunrej: %s' % json.dumps(t.result))
t.logged.wait(30)
time.sleep(5)
observe('2b-tunnel-rejected', {'controller': dict(t.result), 'echo_server_accepted': echo_srv.accepted})
t.close()

# 3. Tunnel without password, accepted in the approval dialog.
t = open_ctl('e2etunacc', False, True)
ns = wait_dialog()
if ns:
    keep(ns, 'dialog-accept')
    time.sleep(2)
    observe('3a-tunnel-request-pending', {'dialog_title': dialog_title(ns)})
    tap(find(ns, r'^Accept$', lowest=True))
else:
    log('no approval dialog for e2etunacc: %s' % json.dumps(t.result))
t.logged.wait(30)
log('tunnel/manual login: %s' % json.dumps(t.result))
time.sleep(5)
fwd = t.echo() if t.result.get('login') == 'ok' else 'not logged in'
observe('3b-tunnel-manual-accepted', {'forward': fwd, 'cards': cards()})
t.close()
time.sleep(6)
observe('3c-tunnel-manual-closed')

# 4. Control: a remote-desktop session alone, then closed.
d = open_ctl('e2edesk1', True, False)
log('desktop login: %s' % json.dumps(d.result))
time.sleep(8)
observe('4a-desktop-open', {'desktop_msgs': dict(d.counts), 'cards': cards()})
d.close()
time.sleep(6)
observe('4b-desktop-closed')

# 5. A remote-desktop session and a tunnel at once; the desktop session ends first.
d = open_ctl('e2edesk2', True, False)
log('desktop login: %s' % json.dumps(d.result))
time.sleep(6)
t = open_ctl('e2etunmix', True, True)
log('tunnel login: %s' % json.dumps(t.result))
time.sleep(4)
fwd = t.echo()
observe('5a-desktop-and-tunnel', {'forward': fwd, 'desktop_msgs': dict(d.counts), 'cards': cards()})
d.close()
time.sleep(8)
fwd = t.echo()
observe('5b-desktop-closed-tunnel-open', {'forward': fwd, 'cards': cards()})
time.sleep(20)
fwd = t.echo()
observe('5c-tunnel-alone-20s-later', {'forward': fwd})
t.close()
time.sleep(6)
observe('5d-tunnel-closed', {'media_projection': projection()})
time.sleep(20)
observe('5e-idle-20s-later')

# 6. A tunnel first, then a remote-desktop session joins and leaves; the tunnel keeps forwarding.
t = open_ctl('e2etunfirst', True, True)
log('tunnel login: %s' % json.dumps(t.result))
time.sleep(5)
fwd = t.echo()
observe('6a-tunnel-first', {'forward': fwd})
d = open_ctl('e2edesk3', True, False)
log('desktop login: %s' % json.dumps(d.result))
time.sleep(8)
fwd = t.echo()
observe('6b-tunnel-then-desktop', {'forward': fwd, 'desktop_msgs': dict(d.counts), 'cards': cards()})
d.close()
time.sleep(8)
fwd = t.echo()
observe('6c-desktop-closed-tunnel-open', {'forward': fwd})
t.close()
time.sleep(6)
observe('6d-tunnel-closed')

# 7. Clipboard check for the decompression budget commit: a compressed text copy from the controller
#    of a remote-desktop session must reach the Android clipboard. Read back by pasting into the
#    Connection tab's ID field (non-numeric text is kept as typed).
def paste_readback(want):
    ns = dump()
    tab = find(ns, r'^Connection\s+Tab 1 of')
    if not tab:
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
        if any(want in label(n) for n in ns):
            result = 'pasted (%s)' % how
            break
    keep(ns, 'clip-readback')
    sh('input keycombination 113 29')
    sh('input keyevent 67')
    sh('input keyevent 4')
    time.sleep(1)
    tab = find(dump(), r'^Share screen\s+Tab 3 of')
    if tab:
        tap(tab)
    return result


d = open_ctl('e2edesk4', True, False)
log('desktop login: %s' % json.dumps(d.result))
time.sleep(8)
clip = 'rdclipcheck' + ''.join(secrets.choice('abcdefghijklmnopqrstuvwxyz') for _ in range(10))
d.send_clipboard(clip)
time.sleep(4)
readback = paste_readback(clip)
clip_log = [l for l in LC.new() if re.search(r'(?i)clipboard', l)]
save('clipboard-logcat.txt', '\n'.join(clip_log))
log('[7-clipboard] sent a compressed Text entry, readback: %s' % readback)
for l in clip_log[-12:]:
    log('    %s' % re.sub(r'^\S+ (\S+)\s+\d+\s+\d+ (\w) ', r'\1 \2 ', l)[:200])
d.close()
time.sleep(4)
CLIP = {'readback': readback, 'logcat_lines': len(clip_log)}

with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS + [{'step': '7-clipboard', **CLIP}], f, indent=1)

# Expected on a fixed build. A tunnel alone: no capture, no recording, "TCP tunneling" labels.
OFF, ON = (False, 0), (True, 1)
TUN_EST = r'^TCP tunneling Established / '
TUN_REQ = r'^Do you accept\? / TCP tunneling:'
DESK_EST = r'^Share screen Established / '
EXPECT = {
    '0-idle-service-started': (OFF, None, []),
    '1a-tunnel-password-open': (OFF, True, [TUN_EST]),
    '1b-tunnel-password-closed': (OFF, None, []),
    '2a-tunnel-request-pending': (OFF, None, [TUN_REQ]),
    '2b-tunnel-rejected': (OFF, None, []),
    '3a-tunnel-request-pending': (OFF, None, [TUN_REQ]),
    '3b-tunnel-manual-accepted': (OFF, True, []),
    '3c-tunnel-manual-closed': (OFF, None, []),
    '4a-desktop-open': (ON, None, [DESK_EST]),
    '4b-desktop-closed': (OFF, None, []),
    '5a-desktop-and-tunnel': (ON, True, [DESK_EST, TUN_EST]),
    '5b-desktop-closed-tunnel-open': (OFF, True, [TUN_EST]),
    '5c-tunnel-alone-20s-later': (OFF, True, [TUN_EST]),
    '5d-tunnel-closed': (OFF, None, []),
    '5e-idle-20s-later': (OFF, None, []),
    '6a-tunnel-first': (OFF, True, [TUN_EST]),
    '6b-tunnel-then-desktop': (ON, True, [DESK_EST, TUN_EST]),
    '6c-desktop-closed-tunnel-open': (OFF, True, [TUN_EST]),
    '6d-tunnel-closed': (OFF, None, []),
}
VERDICTS = []
for r in RESULTS:
    (cap, rec), fwd_ok, notes = EXPECT[r['step']]
    shown = [re.sub(r'^id=\S+ "(.*)" / "(.*)"$', r'\1 / \2', n) for n in r['notifications']]
    bad = []
    if r['capture_on'] != cap:
        bad.append('capture %s' % ('on' if r['capture_on'] else 'off'))
    if (r['recording_active'] > 0) != bool(rec):
        bad.append('recording %d' % r['recording_active'])
    if fwd_ok and not str(r.get('forward', '')).startswith('ok'):
        bad.append('forward %s' % r.get('forward'))
    for rx in notes:
        if not any(re.search(rx, n) for n in shown):
            bad.append('no notification %s' % rx)
    if any(re.search(r'^Share screen (Established|:)', n) or re.search(r'Share screen:e2etun', n)
           for n in shown if 'e2etun' in n):
        bad.append('tunnel labelled Share screen')
    if 'desktop_msgs' in r and not r['desktop_msgs'].get('video_frame'):
        bad.append('desktop got no video')
    VERDICTS.append({'step': r['step'], 'ok': not bad, 'problems': bad, 'capture_on': r['capture_on'],
                     'recording_active': r['recording_active'], 'forward': r.get('forward'),
                     'notifications': shown, 'dialog_title': r.get('dialog_title')})
with open(os.path.join(OUT, 'verdicts.json'), 'w') as f:
    json.dump(VERDICTS, f, indent=1)
log('--- verdicts against the fixed behaviour (VARIANT=%s)' % os.environ.get('VARIANT', '?'))
for v in VERDICTS:
    log('%-32s %s capture=%s rec=%d forward=%s %s' % (
        v['step'], 'PASS' if v['ok'] else 'FAIL', 'on' if v['capture_on'] else 'off',
        v['recording_active'], v['forward'] or '-', '; '.join(v['problems'])))
log('notifications/dialog titles:')
for v in VERDICTS:
    if v['notifications'] or v['dialog_title']:
        log('  %-30s %s %s' % (v['step'], v['notifications'],
                               ('title=%r' % v['dialog_title']) if v['dialog_title'] else ''))
log('TOTAL %d/%d steps match the fixed behaviour' % (sum(v['ok'] for v in VERDICTS), len(VERDICTS)))
log('CLIPBOARD %s' % CLIP['readback'])
log('--- summary (capture log lines per step; VD state)')
for r in RESULTS:
    log('%-32s vd=%s capture=%s' % (r['step'], r['vd_state'],
                                    [re.sub(r'^.*?(LOG_SERVICE|mMainActivity): ', '', l) for l in r['capture_log']]))

# 8. Screenshots for the PR: a tunnel pending approval (notification shade + in-app dialog) and a
#    tunnel accepted by password (notification shade). The controller is named "controller" with the
#    made-up ID 123456789. The host's ID and one-time password are blacked out wherever they show.
from PIL import Image, ImageDraw, ImageFont  # noqa: E402

SHOTS = os.path.join(OUT, 'screens')
os.makedirs(SHOTS, exist_ok=True)
VAR = 'branch' if os.environ.get('VARIANT') == 'fix' else 'master'


def host_secrets():
    """The host's ID (with and without the group spaces) and one-time password from the card."""
    out = []
    for n in dump():
        l = label(n)
        if l.startswith('Your device'):
            parts = l.split('\n')
            for i, part in enumerate(parts):
                if part in ('ID', 'One-time password') and i + 1 < len(parts):
                    out += [parts[i + 1], parts[i + 1].replace(' ', '')]
    return [x for x in out if len(x) >= 4]


SECRETS = []


def shot(name, caption=None):
    ns = dump()
    png = os.path.join(SHOTS, name + '.raw.png')
    with open(png, 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True,
                               timeout=60).stdout)
    img = Image.open(png).convert('RGB')
    os.remove(png)
    draw = ImageDraw.Draw(img)
    masked = 0
    for n in ns:
        l = label(n)
        if l.startswith('Your device') or any(x in l or x in l.replace(' ', '') for x in SECRETS):
            draw.rectangle(n['b'], fill=(0, 0, 0))
            masked += 1
    if caption:
        font = ImageFont.load_default(size=34)
        band = Image.new('RGB', (img.width, 60 + 46 * len(caption)), (255, 255, 224))
        d2 = ImageDraw.Draw(band)
        for i, line in enumerate(caption):
            d2.text((24, 24 + 46 * i), line, fill=(0, 0, 0), font=font)
        out = Image.new('RGB', (img.width, img.height + band.height), (255, 255, 255))
        out.paste(img, (0, 0))
        out.paste(band, (0, img.height))
        img = out
    img.save(os.path.join(SHOTS, '%s-%s.png' % (VAR, name)))
    labels = [label(n).replace('\n', ' | ') for n in ns if label(n)]
    leaked = [l for l in labels if any(x in l or x in l.replace(' ', '') for x in SECRETS)]
    log('  shot %s-%s: %d nodes masked, %d visible labels hold the host ID or password (masked)' % (
        VAR, name, masked, len(leaked)))
    with open(os.path.join(SHOTS, '%s-%s.labels.txt' % (VAR, name)), 'w') as f:
        f.write('\n'.join(labels))


def to_app():
    sh('cmd statusbar collapse')
    sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
    time.sleep(4)
    tab = find(dump(), r'^Share screen\s+Tab 3 of')
    if tab:
        tap(tab)
        time.sleep(2)


try:
    to_app()
    SECRETS = host_secrets()
    log('[8-screenshots] host secrets found on the card: %d' % len(SECRETS))
    # Pending manual approval.
    t = open_ctl('controller', False, True, my_id='123456789')
    ns = wait_dialog()
    if ns:
        time.sleep(2)
        shot('dialog')
        sh('input keyevent 3')
        time.sleep(2)
        sh('cmd statusbar expand-notifications')
        time.sleep(3)
        shot('pending')
        to_app()
        d = find(dump(), r'^Dismiss$', lowest=True)
        if d:
            tap(d)
    else:
        log('  no approval dialog for the screenshot tunnel: %s' % json.dumps(t.result))
    t.close()
    time.sleep(6)
    # Accepted by password.
    t = open_ctl('controller', True, True, my_id='123456789')
    log('  screenshot tunnel login: %s' % json.dumps(t.result))
    time.sleep(5)
    fwd = t.echo()
    vd = vd_states()
    audio(APP_UID)
    rec = REC[0]
    sh('input keyevent 3')
    time.sleep(2)
    sh('cmd statusbar expand-notifications')
    time.sleep(3)
    shot('established', ['Harness measurement at this moment (%s build):' % VAR,
                         'capture virtual display: %s' % ('ON' if vd.startswith('device state ON') else 'off'),
                         'active AudioRecord sessions: %d' % rec,
                         'tunnel forwarding: %s' % fwd])
    log('  established: vd=%s rec=%d forward=%s' % (vd, rec, fwd))
    to_app()
    t.close()
    time.sleep(4)
except Exception as e:  # report, do not hide
    log('screenshots failed: %s: %s' % (type(e).__name__, e))

LC.p.terminate()
sys.exit(0)
