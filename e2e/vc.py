#!/usr/bin/env python3
"""r17407 follow-up, reproduction only (throwaway): on an Android device, does `stop_capture` (sent when
a host-side connection closes and no desktop session or tunnel remains) stop the microphone of a voice
call that the phone itself makes as a controller of another computer?

  vc.py <apk> <out dir>        (password in RD_PW)

The phone runs the sharing service as in a1.py. Its app then connects, as a controller, to a stand-in
controlled peer on the runner (10.0.2.2:21200 from the emulator) that logs in any controller, sends a
VP9 keyframe every second, accepts a voice call and counts the audio frames it receives. With the call
running, a protocol client opens a file-transfer connection to the phone's service (127.0.0.1:21118
through adb forward) and closes it. Each step records the app's active AudioRecord sessions and their
sources, the audio frames that reached the stand-in, and the capture/audio log lines.
"""
import base64
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
# The setup, UI and observation helpers of a1.py (everything before its run section).
exec(compile(open(os.path.join(HERE, 'a1.py')).read().split('# --- run ---')[0],
             os.path.join(HERE, 'a1.py'), 'exec'))

STANDIN_PORT = 21200
VP9_KEY = base64.b64decode(
    'gkmDQgAn8B32ADgkHBhcEAAoYPov0AAAAAAifKn//oUjP//+IAg///NSZXE74RvyI8eHHjx48OdzjtDAAHyp//6FIz///'
    'iAIP//zUmVxO+Eb8iPHhx48ePDnc47QwAA=')  # 640x480 one-colour frame from ffmpeg libvpx-vp9


class StandIn(threading.Thread):
    """A controlled peer that accepts one controller, without encryption (direct IP, no key)."""

    def __init__(self):
        super().__init__(daemon=True)
        self.srv = socket.socket()
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(('0.0.0.0', STANDIN_PORT))
        self.srv.listen(4)
        self.sock, self.buf, self.lock = None, b'', threading.Lock()
        self.logged, self.call_up = threading.Event(), threading.Event()
        self.audio = []  # arrival times of AudioFrame messages
        self.counts, self.events = {}, []

    def send(self, msg):
        with self.lock:
            self.sock.sendall(frame(msg.SerializeToString()))

    def recv(self):
        while True:
            if self.buf:
                head = (self.buf[0] & 3) + 1
                if len(self.buf) >= head:
                    n = int.from_bytes(self.buf[:head], 'little') >> 2
                    if len(self.buf) >= head + n:
                        msg = pb.Message()
                        msg.ParseFromString(self.buf[head:head + n])
                        self.buf = self.buf[head + n:]
                        return msg
            chunk = self.sock.recv(1 << 20)
            if not chunk:
                raise EOFError('controller closed')
            self.buf += chunk

    def video(self):
        pts = 0
        while True:
            time.sleep(1)
            pts += 1000
            try:
                self.send(pb.Message(video_frame=pb.VideoFrame(
                    vp9s=pb.EncodedVideoFrames(frames=[pb.EncodedVideoFrame(data=VP9_KEY, key=True, pts=pts)]),
                    display=0)))
            except OSError:
                return

    def run(self):
        self.sock, _ = self.srv.accept()
        self.events.append('%.1f accepted' % (time.time() - T0))
        try:
            # A direct-IP controller does no key exchange and waits for the peer's first message.
            self.send(pb.Message(hash=pb.Hash(salt='standin-salt', challenge='standin-challenge')))
            while True:
                m = self.recv()
                kind = m.WhichOneof('union')
                self.counts[kind] = self.counts.get(kind, 0) + 1
                if kind == 'login_request':
                    pi = pb.PeerInfo(username='peer', hostname='standin', platform='Linux', version='1.5.5',
                                     current_display=0, displays=[pb.DisplayInfo(
                                         x=0, y=0, width=640, height=480, name='0', online=True)])
                    self.send(pb.Message(login_response=pb.LoginResponse(peer_info=pi)))
                    self.logged.set()
                    threading.Thread(target=self.video, daemon=True).start()
                    self.events.append('%.1f logged in' % (time.time() - T0))
                elif kind == 'voice_call_request':
                    r = m.voice_call_request
                    self.events.append('%.1f voice call request connect=%s' % (time.time() - T0, r.is_connect))
                    if r.is_connect:
                        self.send(pb.Message(voice_call_response=pb.VoiceCallResponse(
                            accepted=True, req_timestamp=r.req_timestamp,
                            ack_timestamp=int(time.time() * 1000))))
                        self.call_up.set()
                elif kind == 'audio_frame':
                    self.audio.append(time.time())
                elif kind == 'misc':
                    sub = 'misc.%s' % m.misc.WhichOneof('union')
                    self.counts[sub] = self.counts.get(sub, 0) + 1
                elif kind == 'test_delay' and not m.test_delay.from_client:
                    self.send(m)
        except Exception as e:  # noqa: BLE001 - record why the stand-in stopped reading
            self.events.append('%.1f %s: %s' % (time.time() - T0, type(e).__name__, e))

    def frames_in(self, seconds):
        now = time.time()
        return sum(1 for t in self.audio if now - t <= seconds)


def recording_sources():
    """Active AudioRecord sessions of the app and the source of each, from `dumpsys audio`."""
    text = sh('dumpsys audio')
    save('dumpsys-audio-%02d.txt' % STEP, text)
    m = re.search(r'RecordActivityMonitor dump time.*?(?=Events log|\Z)', text, re.S)
    active = re.findall(r'riid (\d+); active\? true', m.group(0)) if m else []
    srcs = {}
    for riid, src in re.findall(r'rec (?:update|start) riid:(\d+) uid:%s session:\d+ src:(\w+)' % APP_UID, text):
        srcs[riid] = src
    return [srcs.get(r, '?') for r in active]


AUDIO_RX = re.compile(r'(?i)voice ?call|audio ?record|AudioRecord|microphone|stop_capture|Stop Capture|'
                      r'Start Capture|createAudioRecorder|switchToVoiceCall|switchOutVoiceCall|tryRelease')


def step(tag, extra=None):
    global STEP
    STEP += 1
    lines = [re.sub(r'^\S+ (\S+)\s+\d+\s+\d+ (\w) ', r'\1 \2 ', l) for l in LC.new()
             if PKG in l or re.search(r' (LOG_SERVICE|mMainActivity|LOG_AUDIO_RECORD_HANDLE|AudioRecord)\s*:', l)]
    r = {'step': tag, 'active_recordings': recording_sources(), 'audio_frames_last_5s': SI.frames_in(5),
         'audio_frames_total': len(SI.audio), 'vd_state': vd_states(), 'standin_counts': dict(SI.counts),
         'standin_events': SI.events[-3:],
         'log': [l[:220] for l in lines if AUDIO_RX.search(l)][-14:]}
    if extra:
        r.update(extra)
    keep(dump(), tag)
    RESULTS.append(r)
    log('[%s]' % tag)
    for k, v in r.items():
        if k != 'step':
            log('    %s: %s' % (k, json.dumps(v)))
    return r


def connect_app():
    """Type the stand-in's address into the Connection tab's ID field and connect."""
    ns = dump()
    tab = find(ns, r'^Connection\s+Tab 1 of')
    if tab:
        tap(tab)
        time.sleep(3)
    ns = dump()
    edits = [n for n in ns if n['cls'].endswith('EditText')]
    if not edits:
        keep(ns, 'connect-no-field')
        return False
    tap(center(edits[0]))
    time.sleep(2)
    sh('input text 10.0.2.2:%d' % STANDIN_PORT)
    time.sleep(1)
    sh('input keyevent 66')
    return True


def start_call():
    """Open the remote page's chat menu (the phone icon, an ImageView in the bottom bar on Android
    when voice calls are supported) and pick "Voice call"."""
    for attempt in range(5):
        ns = dump()
        if handle_anr(ns):
            continue
        hit = find(ns, r'^Voice call$')
        if hit:
            keep(ns, 'call-menu')
            tap(hit)
            return True
        h = max(n['b'][3] for n in ns) if ns else 2400
        chat = [n for n in ns if n['click'] and n['enabled'] and n['b'][1] > 0.85 * h
                and n['cls'].endswith('ImageView')]
        keep(ns, 'call-bar-%d' % attempt)
        log('  chat buttons: %s' % [n['b'] for n in chat])
        if chat:
            tap(center(chat[0]))
        time.sleep(2)
    return False


def call_menu():
    """Which voice-call entry the remote page's chat menu offers now: "End voice call" while the app
    counts the call as connected. Closes the menu again."""
    for attempt in range(3):
        ns = dump()
        if handle_anr(ns):
            continue
        h = max(n['b'][3] for n in ns) if ns else 2400
        chat = [n for n in ns if n['click'] and n['enabled'] and n['b'][1] > 0.85 * h
                and n['cls'].endswith('ImageView')]
        if not chat:
            time.sleep(2)
            continue
        tap(center(chat[0]))
        time.sleep(2)
        ns = dump()
        keep(ns, 'chat-menu')
        state = 'End voice call' if find(ns, r'^End voice call$') else (
            'Voice call' if find(ns, r'^Voice call$') else 'no menu')
        sh('input keyevent 4')
        time.sleep(2)
        return state
    return 'no chat button'


def end_call():
    """Pick "End voice call" in the remote page's chat menu."""
    for attempt in range(3):
        ns = dump()
        if handle_anr(ns):
            continue
        hit = find(ns, r'^End voice call$')
        if hit:
            tap(hit)
            return True
        h = max(n['b'][3] for n in ns) if ns else 2400
        chat = [n for n in ns if n['click'] and n['enabled'] and n['b'][1] > 0.85 * h
                and n['cls'].endswith('ImageView')]
        if chat:
            tap(center(chat[0]))
        time.sleep(2)
    return False


def host_call():
    """A remote controller's voice call to this phone as host (the path stop_capture must keep
    releasing): a desktop session asks for a call, the phone accepts it in its dialog, then the session
    closes."""
    c = open_ctl('e2edesk', True, False)
    time.sleep(8)
    step('B1-host-desktop-open', {'login': dict(c.result)})
    c.send(pb.Message(voice_call_request=pb.VoiceCallRequest(req_timestamp=int(time.time() * 1000),
                                                             is_connect=True)))
    ns = wait_dialog(30)
    title = dialog_title(ns) if ns else 'no dialog'
    if ns:
        keep(ns, 'host-call-dialog')
        tap(find(ns, r'^Accept$', lowest=True))
    time.sleep(6)
    step('B2-host-call-accepted', {'dialog': title})
    c.close()
    time.sleep(6)
    step('B3-host-desktop-closed')
    time.sleep(4)


def rust_log():
    """The app's own log file, kept in the encrypted output only."""
    files = sh('find /data/user/0/%s -path "*Logs*" -type f 2>/dev/null' % PKG).split()
    text = ''
    for f in files:
        text += '==> %s\n' % f + sh('cat %s' % f, timeout=60)
    save('rust.log', text)
    keys = re.compile(r'(?i)voice|audio|stop_capture|Connection closed|remove_connection')
    return [l[:200] for l in text.splitlines() if keys.search(l)][-40:]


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
SI = StandIn()
SI.start()
LC = Logcat()
time.sleep(3)
step('0-service-started')

host_call()

if not connect_app():
    log('FAIL: no ID field')
    sys.exit(1)
SI.logged.wait(60)
time.sleep(10)
step('1-app-controls-standin', {'standin': dict(SI.counts), 'events': SI.events[-4:]})
if not SI.logged.is_set():
    log('FAIL: the app did not log in to the stand-in')
    sys.exit(1)

if not start_call():
    log('FAIL: no Voice call entry')
    keep(dump(), 'no-call-entry')
    sys.exit(1)
SI.call_up.wait(30)
time.sleep(6)
step('2-call-started', {'call_accepted_by_standin': SI.call_up.is_set(), 'events': SI.events[-4:]})
time.sleep(10)
step('3-call-10s-later (control, nothing else happens)', {'chat_menu': call_menu()})

ft = Ctl('e2eft', True, False, file_transfer=True)
ft.start()
ft.logged.wait(60)
time.sleep(6)
step('4-host-file-transfer-open', {'file_transfer_login': dict(ft.result)})
ft.close()
time.sleep(4)
step('5-host-file-transfer-closed')
time.sleep(10)
step('6-10s-later', {'chat_menu': call_menu()})
time.sleep(4)
step('7-after-menu-check', {'standin_events_all': SI.events})

with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
time.sleep(2)
step('8-call-ended-in-menu', {'end_tapped': end_call()})
time.sleep(6)
step('9-6s-later', {'standin_events_all': SI.events})

FIXED = {'B2-host-call-accepted': True, 'B3-host-desktop-closed': False, '2-call-started': True,
         '3-call-10s-later (control, nothing else happens)': True, '4-host-file-transfer-open': True,
         '5-host-file-transfer-closed': True, '6-10s-later': True, '7-after-menu-check': True,
         '8-call-ended-in-menu': None, '9-6s-later': False}
log('--- verdicts against the fixed behaviour (voice recorder expected active?) VARIANT=%s'
    % os.environ.get('VARIANT', '?'))
ok = n = 0
for r in RESULTS:
    if r['step'] not in FIXED or FIXED[r['step']] is None:
        continue
    want = FIXED[r['step']]
    got = 'VOICE_COMMUNICATION' in r['active_recordings']
    n += 1
    ok += want == got
    log('%-48s %s want=%s got=%s rec=%s' % (r['step'], 'PASS' if want == got else 'FAIL', want, got,
                                             r['active_recordings']))
log('TOTAL %d/%d steps match the fixed behaviour' % (ok, n))
log('--- summary: active recordings (sources) / audio frames at the stand-in in the last 5 s')
for r in RESULTS:
    log('%-48s rec=%s frames5s=%d total=%d' % (r['step'], r['active_recordings'], r['audio_frames_last_5s'],
                                               r['audio_frames_total']))
log('--- app log lines (voice/audio/close)')
for l in rust_log():
    log('    ' + l)
LC.p.terminate()
sys.exit(0)
