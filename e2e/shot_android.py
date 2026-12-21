#!/usr/bin/env python3
"""Screenshot colour check on an Android host (throwaway): does "Take screenshot" of an Android host
come out with red and blue swapped? The Android capturer hands RustDesk RGBA frames; a frame whose
row pitch is larger than width*4 takes the padded-stride branch of the host's screenshot conversion.

  shot_android.py <apk> <out dir> [<scenario> ...]     (password in RD_PW)

Scenarios (each restarts the app with its own options):
  half      default options with software encoding (half scale above 1200 px)
  full      half scale off
  odd       half scale on, display width overridden with `wm size` to an odd half width
For each: a known pattern (left half pure red, right half pure blue, in the WebView shell), a
direct-IP protocol client logs in (remote desktop) and sends a
ScreenshotRequest; the PNG in the ScreenshotResponse is compared with `screencap` taken right after,
as it is and with red and blue exchanged. Pixel numbers go to stdout; images stay in <out dir>.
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
from PIL import Image, ImageChops, ImageStat  # noqa: E402

APK, OUT = (os.path.abspath(a) for a in sys.argv[1:3])
SCENARIOS = sys.argv[3:] or ['half', 'full', 'odd']
PW = os.environ['RD_PW']
PKG = 'com.carriez.flutter_hbb'
DATA = '/data/user/0/%s/app_flutter' % PKG
os.makedirs(OUT, exist_ok=True)
T0 = time.time()
STEP = 0
SUMMARY = []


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


def screencap(path):
    with open(path, 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True,
                               timeout=60).stdout)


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
    screencap(base + '.png')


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
                return True
            time.sleep(2)
            continue
        if hit:
            log('  answering "%s"' % [l for l in labels if re.search(hit, l)][0])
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


def configure(extra):
    opts = {'direct-server': 'Y', 'enable-lan-discovery': 'N', 'enable-check-update': 'N',
            'enable-hwcodec': 'N'}
    opts.update(extra)
    put('RustDesk2.toml', "rendezvous_server = ''\nnat_type = 0\nserial = 0\n\n[options]\n"
        + ''.join("%s = '%s'\n" % kv for kv in opts.items()))
    put('RustDesk.toml', "password = '%s'\n" % PW)
    log('  options: %s' % json.dumps(opts))


def frame(data):
    n = len(data)
    for size, tag in ((0x3F, 0), (0x3FFF, 1), (0x3FFFFF, 2)):
        if n <= size:
            return ((n << 2) | tag).to_bytes(tag + 1, 'little') + data
    return ((n << 2) | 3).to_bytes(4, 'little') + data


class Ctl:
    """A direct-IP remote-desktop client that logs in with the permanent password."""

    def __init__(self):
        self.sock = socket.create_connection(('127.0.0.1', 21118), timeout=15)
        self.buf = b''
        self.counts = {}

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
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError
            self.sock.settimeout(min(left, 1))
            try:
                chunk = self.sock.recv(1 << 20)
            except socket.timeout:
                continue
            if not chunk:
                raise EOFError('closed by the host')
            self.buf += chunk

    def send(self, msg):
        self.sock.sendall(frame(msg.SerializeToString()))

    def login(self):
        while True:
            m = self.recv(30)
            if m.WhichOneof('union') == 'hash':
                break
        lr = pb.LoginRequest(username='127.0.0.1', my_id='fixshot', my_name='fixshot',
                             my_platform='Linux', session_id=secrets.randbits(63) + 1, version='1.5.5')
        first = hashlib.sha256(PW.encode() + m.hash.salt.encode()).digest()
        lr.password = hashlib.sha256(first + m.hash.challenge.encode()).digest()
        lr.option.CopyFrom(pb.OptionMessage(
            supported_decoding=pb.SupportedDecoding(ability_vp8=1, ability_vp9=1,
                                                    prefer=pb.SupportedDecoding.VP8),
            disable_audio=pb.OptionMessage.Yes))
        self.send(pb.Message(login_request=lr))
        end = time.time() + 60
        while time.time() < end:
            m = self.recv(max(1, end - time.time()))
            if m.WhichOneof('union') == 'login_response':
                x = m.login_response
                if x.WhichOneof('union') == 'error':
                    return 'error: ' + x.error
                pi = x.peer_info
                return 'ok, displays %s' % [(d.width, d.height) for d in pi.displays]
        return 'no login response'

    def screenshot(self, timeout):
        self.send(pb.Message(screenshot_request=pb.ScreenshotRequest(display=0, sid='fixshot')))
        end = time.time() + timeout
        while time.time() < end:
            try:
                m = self.recv(max(1, end - time.time()))
            except TimeoutError:
                break
            if m.WhichOneof('union') == 'screenshot_response':
                return m.screenshot_response
        return None

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass


def compare(shot_path, ref_path):
    shot = Image.open(shot_path)
    mode = shot.mode
    shot_rgb = shot.convert('RGB')
    ref = Image.open(ref_path).convert('RGB').resize(shot_rgb.size, Image.BILINEAR)
    r, g, b = ref.split()
    ref_swapped = Image.merge('RGB', (b, g, r))
    same = sum(ImageStat.Stat(ImageChops.difference(shot_rgb, ref)).mean) / 3
    swapped = sum(ImageStat.Stat(ImageChops.difference(shot_rgb, ref_swapped)).mean) / 3
    out = {'shot_size': shot.size, 'shot_mode': mode, 'ref_size': Image.open(ref_path).size,
           'shot_mean_rgb': [round(v, 1) for v in ImageStat.Stat(shot_rgb).mean],
           'ref_mean_rgb': [round(v, 1) for v in ImageStat.Stat(ref).mean],
           'mean_abs_diff_vs_ref': round(same, 2), 'mean_abs_diff_vs_ref_with_red_blue_exchanged': round(swapped, 2)}
    if shot.mode == 'RGBA':
        out['shot_alpha_mean'] = round(ImageStat.Stat(shot.split()[3]).mean[0], 1)
    out['verdict'] = ('red and blue swapped' if swapped < same * 0.5 else
                      'colours match' if same < swapped * 0.5 else 'unclear')
    # Side by side for the eye: reference (scaled to the screenshot size) | screenshot.
    sbs = Image.new('RGB', (shot_rgb.width * 2 + 10, shot_rgb.height), (255, 255, 255))
    sbs.paste(ref, (0, 0))
    sbs.paste(shot_rgb, (shot_rgb.width + 10, 0))
    sbs.save(shot_path.replace('.png', '-side-by-side.png'))
    return out


PATTERN = ('data:text/html,<body style="margin:0;background:rgb(255,0,0)"><div style="position:fixed;'
           'right:0;top:0;width:50%;height:100%;background:rgb(0,0,255)"></div></body>')
SHELL = 'org.chromium.webview_shell'


def show_pattern():
    """Left half pure red, right half pure blue, in the WebView shell; the home screen otherwise."""
    if SHELL not in sh('pm list packages %s' % SHELL):
        sh('input keyevent 3')
        return 'home screen (no WebView shell)'
    sh("am start -W -n %s/.WebViewBrowserActivity -d '%s'" % (SHELL, PATTERN))
    time.sleep(6)
    return 'red | blue page in the WebView shell'


def samples(path):
    im = Image.open(path).convert('RGB')
    w, h = im.size
    return {'left(25%,60%)': im.getpixel((w // 4, h * 6 // 10)),
            'right(75%,60%)': im.getpixel((w * 3 // 4, h * 6 // 10))}


def buffers(tag):
    """What the system reports about graphic buffers (for the ImageReader's row pitch)."""
    sf = sh('dumpsys SurfaceFlinger', timeout=60)
    save('dumpsys-surfaceflinger-%s.txt' % tag, sf)
    lines = [l.strip() for l in sf.splitlines() if re.search(r'ImageReader|RustDesk|VirtualDisplay', l)]
    alloc = sh('dumpsys android.hardware.graphics.allocator.IAllocator/default 2>&1 | head -200', timeout=60)
    save('dumpsys-allocator-%s.txt' % tag, alloc)
    return lines[:20]


def scenario(name):
    log('== scenario %s' % name)
    sh('am force-stop ' + PKG)
    time.sleep(2)
    sh('wm size reset')
    extra = {}
    if name == 'full':
        extra['enable-android-software-encoding-half-scale'] = 'N'
    if name == 'odd':
        sh('wm size 1082x2400')
    time.sleep(3)
    log('  %s' % sh('wm size').strip().replace('\n', '; '))
    configure(extra)
    if not start_service():
        log('  FAIL: the service did not start')
        SUMMARY.append({'scenario': name, 'result': 'service did not start'})
        return
    adb('forward', 'tcp:21118', 'tcp:21118')
    res = {'scenario': name, 'screen': show_pattern()}
    time.sleep(2)
    ctl = Ctl()
    try:
        res['login'] = ctl.login()
        log('  login: %s' % res['login'])
        time.sleep(4)
        t = time.time()
        resp = ctl.screenshot(90)
        res['reply_after_s'] = round(time.time() - t, 1)
        ref = os.path.join(OUT, 'ref-%s.png' % name)
        screencap(ref)
        res['frames_seen'] = ctl.counts
        if resp is None:
            res['result'] = 'no ScreenshotResponse'
        elif resp.msg:
            res['result'] = 'error reply: %s' % resp.msg
        else:
            shot = os.path.join(OUT, 'shot-%s.png' % name)
            with open(shot, 'wb') as f:
                f.write(resp.data)
            res['png_bytes'] = len(resp.data)
            res.update(compare(shot, ref))
            res['pixels_screenshot'] = samples(shot)
            res['pixels_screencap'] = samples(ref)
    except Exception as e:  # report, do not hide
        res['error'] = '%s: %s' % (type(e).__name__, e)
    finally:
        ctl.close()
    lc = sh("logcat -d | grep -E 'fixshot plane|ImageReader.newInstance|scale_soft|old_scale' | tail -12")
    res['app_log'] = [re.sub(r'^\S+ \S+\s+\d+\s+\d+ ', '', l) for l in lc.splitlines()]
    res['buffers'] = buffers(name)
    SUMMARY.append(res)
    for k, v in res.items():
        log('    %s: %s' % (k, json.dumps(v)))


adb('wait-for-device')
log('Android %s, API %s, %s' % (sh('getprop ro.build.version.release').strip(),
                                sh('getprop ro.build.version.sdk').strip(), sh('wm size').strip()))
sh('settings put secure immersive_mode_confirmations confirmed')
log('gralloc: %s' % ' | '.join(l.strip() for l in sh('getprop').splitlines()
                               if re.search(r'gralloc|hardware\.egl|hardware\.vulkan|gfxstream|ro\.kernel\.qemu\.gles', l)))
log('allocator binaries: %s' % [x for x in sh('ls /vendor/bin/hw').split() if 'allocator' in x])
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
for s in SCENARIOS:
    scenario(s)
sh('wm size reset')
save('summary.json', json.dumps(SUMMARY, indent=1))
log('SUMMARY')
for r in SUMMARY:
    log('  %s: %s' % (r.get('scenario'), r.get('verdict') or r.get('result') or r.get('error')))
