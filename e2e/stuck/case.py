"""Post-merge smoke (master 65131e611): host-side release of held keys, plus a typing control.

Host turns keyboard permission off, or a controller drops, while a controller holds Left Ctrl.

One process plays three parts:
- a fake connection manager listening on the _cm pipe (Windows) or socket (Linux, macOS), so the
  server connects to it instead of starting `rustdesk --cm`; it sends SwitchPermission exactly as
  the CM's keyboard toggle does;
- one or two direct-IP controllers (127.0.0.1:21118, permanent password from RD_PW);
- a watcher of Left Ctrl's key state on this desktop, where the host injects input
  (GetAsyncKeyState on Windows, XQueryKeymap on X11, CGEventSourceKeyState on macOS).

Cases:
  default  one controller, "show remote cursor" off
  cursor   one controller, "show remote cursor" on
  second   controller A plus an idle second controller B (keyboard on, cursor off)
  other    controllers A and B (cursor off); B holds LCtrl while A's keyboard permission is
           turned off (B keeps its permission)
  drop       one controller A (cursor off) holds LCtrl, then its socket closes (no key-up)
  dropsecond the same with an idle second controller B that stays connected
  dropidle   A holds LCtrl; B, which never typed, drops; A keeps holding, then releases
  dropother  A types (the control press), B holds LCtrl, then A drops

Every case first types Shift+H, I in map mode (keys held 250 ms apart) and records the
transitions of LShift, H and I on the host: they must arrive in order and end up.

Environment switches for the stuck-key e2e:
  E2E_KEYS=evdev     read LCtrl from the kernel state of the "RustDesk UInput Keyboard" device
                     (Wayland host with the installed service; run as root)
  E2E_CM_UID=<uid>   bind the fake CM socket of that user and hand it over (Linux, run as root)
  E2E_CM_OPEN=1      create the Windows fake CM pipe with a DACL that lets any account connect
                     (portable host running as a standard user)
  E2E_ELEVATE=logon  controller A asks for elevation with BOB_USER/BOB_PW (portable service)
  E2E_MODE=translate send LCtrl in translate mode (same chr) instead of map mode
"""
import argparse
import ctypes
import glob
import hashlib
import json
import os
import queue
import secrets
import socket
import sys
import threading
import time

import message_pb2 as pb

WINDOWS = os.name == "nt"
MACOS = sys.platform == "darwin"
EVDEV = os.environ.get("E2E_KEYS") == "evdev"
TRANSLATE = os.environ.get("E2E_MODE") == "translate"
CM_UID = os.environ.get("E2E_CM_UID")
CM_OPEN = os.environ.get("E2E_CM_OPEN") == "1"
ELEVATE = os.environ.get("E2E_ELEVATE")
# Map mode carries the host's own code: Windows scan code, X11 keycode (evdev + 8), macOS virtual
# key code.
SC_LCTRL = 0x1D if WINDOWS else (0x3B if MACOS else 37)
EV_KEY_LEFTCTRL = 29
# name -> (map-mode chr sent, code read back on the host)
if WINDOWS:
    KEYS = {"LShift": (0x2A, 0xA0), "H": (0x23, 0x48), "I": (0x17, 0x49)}
elif MACOS:
    KEYS = {"LShift": (0x38, 0x38), "H": (0x04, 0x04), "I": (0x22, 0x22)}
elif EVDEV:
    KEYS = {"LShift": (50, 42), "H": (43, 35), "I": (31, 23)}
else:
    KEYS = {"LShift": (50, 50), "H": (43, 43), "I": (31, 31)}
# EVIOCGKEY(96): _IOC(_IOC_READ, 'E', 0x18, 96)
EVIOCGKEY = (2 << 30) | (96 << 16) | (ord("E") << 8) | 0x18
EVDEV_NAME = "RustDesk UInput Keyboard"

if EVDEV:
    import fcntl
elif MACOS:
    cg = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    cg.CGEventSourceKeyState.restype = ctypes.c_bool
    cg.CGEventSourceKeyState.argtypes = [ctypes.c_int32, ctypes.c_uint16]
    cg.CGEventSourceFlagsState.restype = ctypes.c_uint64
    cg.CGEventSourceFlagsState.argtypes = [ctypes.c_int32]
elif not WINDOWS:
    x11 = ctypes.cdll.LoadLibrary("libX11.so.6")
    x11.XOpenDisplay.restype = ctypes.c_void_p
    x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
    X_DPY = x11.XOpenDisplay(None)
    if not X_DPY:
        raise RuntimeError("cannot open the X display")
    X_LOCK = threading.Lock()

if not WINDOWS:
    PIPE = f"/tmp/RustDesk-{CM_UID or os.geteuid()}/ipc_cm"
else:
    import ctypes.wintypes as wt
    PIPE = r"\\.\pipe\RustDesk\query_cm"
    VK_LCONTROL = 0xA2
    INVALID_HANDLE = ctypes.c_void_p(-1).value
    ERROR_PIPE_CONNECTED = 535
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    u32 = ctypes.WinDLL("user32", use_last_error=True)
    k32.CreateNamedPipeW.restype = wt.HANDLE
    k32.CreateNamedPipeW.argtypes = [wt.LPCWSTR, wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD,
                                     ctypes.c_void_p]
    k32.ConnectNamedPipe.restype = wt.BOOL
    k32.ConnectNamedPipe.argtypes = [wt.HANDLE, ctypes.c_void_p]
    k32.PeekNamedPipe.restype = wt.BOOL
    k32.PeekNamedPipe.argtypes = [wt.HANDLE, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD),
                                  ctypes.POINTER(wt.DWORD), ctypes.POINTER(wt.DWORD)]
    k32.ReadFile.restype = wt.BOOL
    k32.ReadFile.argtypes = [wt.HANDLE, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD), ctypes.c_void_p]
    k32.WriteFile.restype = wt.BOOL
    k32.WriteFile.argtypes = [wt.HANDLE, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD), ctypes.c_void_p]
    u32.GetAsyncKeyState.restype = ctypes.c_short
    u32.GetAsyncKeyState.argtypes = [ctypes.c_int]

    class SECURITY_ATTRIBUTES(ctypes.Structure):
        _fields_ = [("nLength", wt.DWORD), ("lpSecurityDescriptor", ctypes.c_void_p),
                    ("bInheritHandle", wt.BOOL)]

    PIPE_SA = None
    if CM_OPEN:
        adv = ctypes.WinDLL("advapi32", use_last_error=True)
        sd = ctypes.c_void_p()
        # Everyone: full access, so the standard user's server can connect to the job's pipe.
        if not adv.ConvertStringSecurityDescriptorToSecurityDescriptorW(
                "D:(A;;GA;;;WD)", 1, ctypes.byref(sd), None):
            raise OSError(ctypes.get_last_error(), "ConvertStringSecurityDescriptorToSecurityDescriptorW")
        PIPE_SA = SECURITY_ATTRIBUTES(ctypes.sizeof(SECURITY_ATTRIBUTES), sd, False)

T0 = time.time()
EVENTS = []


def now():
    return round(time.time() - T0, 3)


def log(text):
    EVENTS.append((now(), text))
    print(f"{now():9.3f} {text}", flush=True)


def frame(data):
    n = len(data)
    if n <= 0x3F:
        return (n << 2).to_bytes(1, "little") + data
    if n <= 0x3FFF:
        return ((n << 2) | 1).to_bytes(2, "little") + data
    if n <= 0x3FFFFF:
        return ((n << 2) | 2).to_bytes(3, "little") + data
    return ((n << 2) | 3).to_bytes(4, "little") + data


class Deframer:
    def __init__(self):
        self.buf = b""

    def feed(self, chunk):
        self.buf += chunk
        out = []
        while self.buf:
            head = (self.buf[0] & 3) + 1
            if len(self.buf) < head:
                break
            n = int.from_bytes(self.buf[:head], "little") >> 2
            if len(self.buf) < head + n:
                break
            out.append(self.buf[head:head + n])
            self.buf = self.buf[head + n:]
        return out


def evdev_path():
    for name_file in glob.glob("/sys/class/input/event*/device/name"):
        try:
            with open(name_file) as f:
                if f.read().strip() == EVDEV_NAME:
                    return "/dev/input/" + name_file.split("/")[4]
        except OSError:
            pass
    return None


def lctrl_down():
    if EVDEV:
        path = evdev_path()
        if not path:
            return False
        buf = bytearray(96)
        with open(path, "rb") as f:
            fcntl.ioctl(f.fileno(), EVIOCGKEY, buf, True)
        return bool(buf[EV_KEY_LEFTCTRL // 8] & (1 << (EV_KEY_LEFTCTRL % 8)))
    if WINDOWS:
        return bool(u32.GetAsyncKeyState(VK_LCONTROL) & 0x8000)
    if MACOS:
        # 1 = kCGEventSourceStateHIDSystemState, 0 = kCGEventSourceStateCombinedSessionState
        return bool(cg.CGEventSourceKeyState(1, SC_LCTRL) or cg.CGEventSourceKeyState(0, SC_LCTRL))
    keys = (ctypes.c_ubyte * 32)()
    with X_LOCK:
        x11.XQueryKeymap(ctypes.c_void_p(X_DPY), keys)
    return bool(keys[SC_LCTRL // 8] & (1 << (SC_LCTRL % 8)))


def keys_down(names):
    """Which of KEYS[names] are down on the host now."""
    if EVDEV:
        path = evdev_path()
        if not path:
            return set()
        buf = bytearray(96)
        with open(path, "rb") as f:
            fcntl.ioctl(f.fileno(), EVIOCGKEY, buf, True)
        return {n for n in names if buf[KEYS[n][1] // 8] & (1 << (KEYS[n][1] % 8))}
    if WINDOWS:
        return {n for n in names if u32.GetAsyncKeyState(KEYS[n][1]) & 0x8000}
    if MACOS:
        return {n for n in names if cg.CGEventSourceKeyState(0, KEYS[n][1])}
    keys = (ctypes.c_ubyte * 32)()
    with X_LOCK:
        x11.XQueryKeymap(ctypes.c_void_p(X_DPY), keys)
    return {n for n in names if keys[KEYS[n][1] // 8] & (1 << (KEYS[n][1] % 8))}


def key_detail():
    if MACOS:
        return {"hid": bool(cg.CGEventSourceKeyState(1, SC_LCTRL)),
                "combined": bool(cg.CGEventSourceKeyState(0, SC_LCTRL)),
                "hid_flags": hex(cg.CGEventSourceFlagsState(1)),
                "combined_flags": hex(cg.CGEventSourceFlagsState(0))}
    return None


def on_cm_frame(client, f):
    try:
        data = json.loads(f)
    except ValueError:
        log(f"cm[{client.idx}] <- {len(f)} bytes, not JSON")
        return
    kind = data.get("t") if isinstance(data, dict) else None
    if kind == "Login":
        c = data["c"]
        client.peer_id = c.get("peer_id")
        log(f"cm[{client.idx}] <- Login peer_id={client.peer_id} keyboard={c.get('keyboard')} "
            f"authorized={c.get('authorized')}")
    else:
        log(f"cm[{client.idx}] <- {kind}")


class UnixCmClient:
    """One server connection to the fake CM socket (Linux, macOS)."""

    def __init__(self, sock, idx):
        self.sock = sock
        self.idx = idx
        self.peer_id = None
        self.alive = True
        self.lock = threading.Lock()
        threading.Thread(target=self.loop, daemon=True).start()

    def send(self, data):
        text = json.dumps(data, separators=(",", ":"))
        log(f"cm[{self.idx}] -> {text}")
        with self.lock:
            self.sock.sendall(frame(text.encode()))

    def loop(self):
        deframer = Deframer()
        while True:
            try:
                chunk = self.sock.recv(65536)
            except OSError as e:
                log(f"cm[{self.idx}] recv ended ({e.__class__.__name__})")
                chunk = b""
            if not chunk:
                log(f"cm[{self.idx}] socket closed")
                self.alive = False
                return
            for f in deframer.feed(chunk):
                on_cm_frame(self, f)


class CmClient:
    """One server connection to the fake CM (one per RustDesk session)."""

    def __init__(self, handle, idx):
        self.h = handle
        self.idx = idx
        self.peer_id = None
        self.out = queue.Queue()
        self.alive = True
        threading.Thread(target=self.loop, daemon=True).start()

    def send(self, data):
        text = json.dumps(data, separators=(",", ":"))
        log(f"cm[{self.idx}] queue -> {text}")
        self.out.put(frame(text.encode()))

    def loop(self):
        deframer = Deframer()
        avail = wt.DWORD()
        while self.alive:
            if not k32.PeekNamedPipe(self.h, None, 0, None, ctypes.byref(avail), None):
                log(f"cm[{self.idx}] pipe closed (error {ctypes.get_last_error()})")
                self.alive = False
                return
            if avail.value:
                buf = ctypes.create_string_buffer(avail.value)
                got = wt.DWORD()
                if not k32.ReadFile(self.h, buf, avail.value, ctypes.byref(got), None):
                    log(f"cm[{self.idx}] ReadFile error {ctypes.get_last_error()}")
                    self.alive = False
                    return
                for f in deframer.feed(buf.raw[:got.value]):
                    try:
                        data = json.loads(f)
                    except ValueError:
                        log(f"cm[{self.idx}] <- {len(f)} bytes, not JSON")
                        continue
                    kind = data.get("t") if isinstance(data, dict) else None
                    if kind == "Login":
                        c = data["c"]
                        self.peer_id = c.get("peer_id")
                        log(f"cm[{self.idx}] <- Login peer_id={self.peer_id} keyboard={c.get('keyboard')} "
                            f"authorized={c.get('authorized')}")
                    else:
                        log(f"cm[{self.idx}] <- {kind}")
            while not self.out.empty():
                b = self.out.get()
                written = wt.DWORD()
                ok = k32.WriteFile(self.h, b, len(b), ctypes.byref(written), None)
                log(f"cm[{self.idx}] wrote {written.value}/{len(b)} bytes (ok={bool(ok)})")
            time.sleep(0.01)


class FakeCm:
    def __init__(self):
        self.clients = []
        self.ready = threading.Event()
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        if not WINDOWS:
            # Start only after the server listens: its own IPC setup clears unknown entries here.
            os.makedirs(os.path.dirname(PIPE), mode=0o700, exist_ok=True)
            if os.path.exists(PIPE):
                os.unlink(PIPE)
            srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            srv.bind(PIPE)
            if CM_UID:
                os.chown(PIPE, int(CM_UID), -1)
                os.chmod(PIPE, 0o666)
            srv.listen(16)
            self.ready.set()
            while True:
                conn, _ = srv.accept()
                client = UnixCmClient(conn, len(self.clients))
                self.clients.append(client)
                log(f"cm[{client.idx}] server connected to the fake CM")
        while True:
            h = k32.CreateNamedPipeW(PIPE, 3, 0, 255, 65536, 65536, 0,
                                     ctypes.byref(PIPE_SA) if PIPE_SA else None)
            if h in (None, INVALID_HANDLE):
                log(f"CreateNamedPipeW failed: {ctypes.get_last_error()}")
                time.sleep(1)
                continue
            self.ready.set()
            if not k32.ConnectNamedPipe(h, None) and ctypes.get_last_error() != ERROR_PIPE_CONNECTED:
                log(f"ConnectNamedPipe failed: {ctypes.get_last_error()}")
                continue
            client = CmClient(h, len(self.clients))
            self.clients.append(client)
            log(f"cm[{client.idx}] server connected to the fake CM")

    def by_peer(self, peer_id, timeout=30):
        deadline = time.time() + timeout
        while time.time() < deadline:
            for c in self.clients:
                if c.peer_id == peer_id and c.alive:
                    return c
            time.sleep(0.05)
        raise TimeoutError(f"no CM Login from {peer_id}")


class Ctl:
    def __init__(self, name, show_cursor):
        self.name = name
        self.show_cursor = show_cursor
        self.sock = socket.create_connection(("127.0.0.1", 21118), timeout=10)
        self.sock.settimeout(None)
        self.lock = threading.Lock()
        self.hash = None
        self.got_hash = threading.Event()
        self.login = threading.Event()
        self.login_error = None
        self.frames = 0
        self.permissions = []
        self.closed_reason = None
        self.elevation = threading.Event()
        self.elevation_error = None
        self.portable = None
        threading.Thread(target=self.reader, daemon=True).start()

    def send(self, msg):
        with self.lock:
            self.sock.sendall(frame(msg.SerializeToString()))

    def reader(self):
        deframer = Deframer()
        while True:
            try:
                chunk = self.sock.recv(1 << 20)
            except OSError as e:
                log(f"{self.name}: recv ended ({e.__class__.__name__})")
                return
            if not chunk:
                log(f"{self.name}: peer closed the connection")
                return
            for f in deframer.feed(chunk):
                msg = pb.Message()
                msg.ParseFromString(f)
                kind = msg.WhichOneof("union")
                if kind == "hash":
                    self.hash = msg.hash
                    self.got_hash.set()
                elif kind == "login_response":
                    lr = msg.login_response
                    if lr.WhichOneof("union") == "error":
                        self.login_error = lr.error
                    self.login.set()
                elif kind == "video_frame":
                    self.frames += 1
                elif kind == "test_delay" and not msg.test_delay.from_client:
                    self.send(msg)
                elif kind == "permission_info":
                    p = msg.permission_info
                    name = pb.PermissionInfo.Permission.Name(p.permission)
                    self.permissions.append((now(), name, p.enabled))
                    log(f"{self.name}: permission_info {name} enabled={p.enabled}")
                elif kind == "misc" and msg.misc.WhichOneof("union") == "close_reason":
                    self.closed_reason = msg.misc.close_reason
                    log(f"{self.name}: close_reason {self.closed_reason}")
                elif kind == "misc" and msg.misc.WhichOneof("union") == "elevation_response":
                    self.elevation_error = msg.misc.elevation_response
                    log(f"{self.name}: elevation_response {self.elevation_error!r}")
                    self.elevation.set()
                elif kind == "misc" and msg.misc.WhichOneof("union") == "portable_service_running":
                    self.portable = msg.misc.portable_service_running
                    log(f"{self.name}: portable_service_running {self.portable}")

    def log_in(self):
        if not self.got_hash.wait(20):
            raise TimeoutError(f"{self.name}: no hash")
        first = hashlib.sha256(os.environ["RD_PW"].encode() + self.hash.salt.encode()).digest()
        opt = pb.OptionMessage(
            supported_decoding=pb.SupportedDecoding(ability_vp8=1, prefer=pb.SupportedDecoding.VP8),
            disable_audio=pb.OptionMessage.Yes)
        if self.show_cursor:
            opt.show_remote_cursor = pb.OptionMessage.Yes
        self.send(pb.Message(login_request=pb.LoginRequest(
            username="127.0.0.1",
            password=hashlib.sha256(first + self.hash.challenge.encode()).digest(),
            my_id=self.name, my_name=self.name, session_id=secrets.randbits(63) + 1,
            version="1.5.5", my_platform="Windows", option=opt)))
        if not self.login.wait(30):
            raise TimeoutError(f"{self.name}: no login_response")
        if self.login_error:
            raise RuntimeError(f"{self.name}: login error {self.login_error}")
        log(f"{self.name}: logged in (show_remote_cursor={self.show_cursor})")

    def elevate_logon(self):
        req = pb.Message()
        req.misc.elevation_request.logon.username = os.environ["BOB_USER"]
        req.misc.elevation_request.logon.password = os.environ["BOB_PW"]
        self.send(req)
        log(f"{self.name}: sent elevation_request (logon)")
        if not self.elevation.wait(60):
            raise TimeoutError(f"{self.name}: no elevation_response")
        if self.elevation_error:
            raise RuntimeError(f"{self.name}: elevation failed: {self.elevation_error}")
        deadline = time.time() + 60
        while self.portable is not True and time.time() < deadline:
            time.sleep(0.2)
        if self.portable is not True:
            raise RuntimeError(f"{self.name}: portable service not running")

    def key(self, name, down):
        self.send(pb.Message(key_event=pb.KeyEvent(mode=pb.Map, chr=KEYS[name][0], down=down)))
        log(f"{self.name}: sent {name} {'down' if down else 'up'} (map mode, chr {KEYS[name][0]:#x})")

    def lctrl(self, down):
        mode = pb.Translate if TRANSLATE else pb.Map
        self.send(pb.Message(key_event=pb.KeyEvent(mode=mode, chr=SC_LCTRL, down=down)))
        log(f"{self.name}: sent LCtrl {'down' if down else 'up'} "
            f"({'translate' if TRANSLATE else 'map'} mode, chr {SC_LCTRL:#x})")


def watcher(stop):
    last = lctrl_down()
    log(f"watcher: LCtrl async state {'DOWN' if last else 'up'} at start")
    while not stop.is_set():
        cur = lctrl_down()
        if cur != last:
            log(f"watcher: LCtrl async state -> {'DOWN' if cur else 'up'}")
            last = cur
        time.sleep(0.02)


def typing_control(ctl):
    names = list(KEYS)
    seq = [("LShift", True), ("H", True), ("H", False), ("LShift", False), ("I", True), ("I", False)]
    seen = []
    stamps = []
    hold = float(os.environ.get("E2E_TYPE_HOLD", "0.25"))
    stop = threading.Event()

    def sample():
        last = keys_down(names)
        if last:
            seen.append(f"already down: {sorted(last)}")
        while not stop.is_set():
            cur = keys_down(names)
            for n in names:
                if (n in cur) != (n in last):
                    seen.append(f"{n} {'down' if n in cur else 'up'}")
                    stamps.append(f"{now()} {n} {'down' if n in cur else 'up'}")
            last = cur
            time.sleep(0.005)

    t = threading.Thread(target=sample, daemon=True)
    t.start()
    time.sleep(0.3)
    for name, down in seq:
        ctl.key(name, down)
        time.sleep(hold)
    time.sleep(0.5 + 2 * hold)
    stop.set()
    t.join()
    expected = [f"{n} {'down' if d else 'up'}" for n, d in seq]
    left = sorted(keys_down(names))
    ok = seen == expected and not left
    log(f"typing control {'ok' if ok else 'FAILED'}: seen {seen}, still down {left}")
    log(f"typing transitions: {stamps}")
    return {"ok": ok, "seen": seen, "expected": expected, "still_down": left}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--case", choices=["default", "cursor", "second", "other", "drop", "dropsecond", "dropidle",
                                       "dropother", "close"], required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--watch-timeout", type=int, default=420,
                    help="seconds after the held LCtrl down to wait for a release while still held")
    args = ap.parse_args()
    checks = {}

    def check(name):
        checks[name] = {"t": now(), "lctrl_down": lctrl_down()}
        if key_detail():
            checks[name]["detail"] = key_detail()
        log(f"check {name}: LCtrl {'DOWN' if checks[name]['lctrl_down'] else 'up'}")

    stop = threading.Event()
    threading.Thread(target=watcher, args=(stop,), daemon=True).start()
    cm = FakeCm()
    if not cm.ready.wait(10):
        raise RuntimeError("fake CM pipe not created")
    log(f"fake CM listening on {PIPE}")

    ctls = []
    typing = None
    try:
        b = None
        if args.case in ("second", "other", "dropsecond", "dropidle", "dropother"):
            b = Ctl("e2eB", show_cursor=False)
            ctls.append(b)
            b.log_in()
            cm.by_peer("e2eB")
        a = Ctl("e2eA", show_cursor=args.case == "cursor")
        ctls.append(a)
        a.log_in()
        cm_a = cm.by_peer("e2eA")
        if ELEVATE == "logon":
            a.elevate_logon()
            # Let the server switch its input and capture to the helper.
            time.sleep(5)
        holder = b if args.case == "other" else a
        log(f"holder: {holder.name}; keyboard permission toggled for e2eA")
        time.sleep(3)
        typing = typing_control(holder)
        time.sleep(1)
        check("baseline")

        # Control: map-mode LCtrl reaches the host and its release works while permission is on.
        holder.lctrl(True)
        time.sleep(1)
        check("control_down")
        holder.lctrl(False)
        time.sleep(1)
        check("control_up")

        if args.case == "dropother":
            holder = b
            log("holder for the held press: e2eB")
        holder.lctrl(True)
        t_held = time.time()
        time.sleep(1)
        check("held")
        if args.case in ("dropidle", "dropother"):
            dropped = b if args.case == "dropidle" else a
            dropped.sock.close()
            log(f"{dropped.name}: socket closed while {holder.name} holds LCtrl")
            time.sleep(2)
            check("after_drop")
            time.sleep(20)
            check("after_drop_20s")
            holder.lctrl(False)
            time.sleep(1)
            check("after_holder_up")
            return
        if args.case == "close":
            # What a second --server's takeover does: Close on the running server's main IPC.
            ipc = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            ipc.connect(os.path.join(os.path.dirname(PIPE), "ipc"))
            ipc.sendall(frame(b'{"t":"Close"}'))
            log("sent Close to the server's main IPC")
            time.sleep(2)
            check("after_close")
            time.sleep(10)
            check("after_close_10s")
            ipc.close()
            return
        if args.case in ("drop", "dropsecond"):
            # The controller goes away while holding the key (no key-up, no close message).
            a.sock.close()
            log("e2eA: socket closed while holding LCtrl")
            time.sleep(2)
            check("after_drop")
            time.sleep(20)
            check("after_drop_20s")
            if lctrl_down():
                while lctrl_down() and time.time() - t_held < args.watch_timeout:
                    time.sleep(0.5)
                checks["released_after_s"] = None if lctrl_down() else round(time.time() - t_held, 1)
                check("after_long_wait")
            return
        cm_a.send({"t": "SwitchPermission", "c": {"name": "keyboard", "enabled": False}})
        time.sleep(2)
        check("after_revoke")
        holder.lctrl(False)
        time.sleep(1)
        check("after_up_while_revoked")
        cm_a.send({"t": "SwitchPermission", "c": {"name": "keyboard", "enabled": True}})
        time.sleep(2)
        check("after_restore")
        time.sleep(20)
        check("after_restore_20s")

        if lctrl_down():
            log(f"LCtrl still down: waiting up to {args.watch_timeout} s after it went down")
            while lctrl_down() and time.time() - t_held < args.watch_timeout:
                time.sleep(0.5)
            checks["released_after_s"] = None if lctrl_down() else round(time.time() - t_held, 1)
            check("after_long_wait")
    finally:
        for c in ctls:
            try:
                c.sock.close()
            except OSError:
                pass
        time.sleep(5)
        check("after_disconnect")
        time.sleep(20)
        check("after_disconnect_20s")
        stop.set()
        summary = {
            "case": args.case,
            "mode": "translate" if TRANSLATE else "map",
            "typing": typing,
            "checks": checks,
            "permissions": {c.name: c.permissions for c in ctls},
            "frames": {c.name: c.frames for c in ctls},
            "cm_clients": [{"idx": c.idx, "peer_id": c.peer_id} for c in cm.clients],
            "events": EVENTS,
        }
        with open(args.out, "w") as f:
            json.dump(summary, f, indent=1)


if __name__ == "__main__":
    main()
