"""Stuck-modifier repro on a macOS host (nightly), one direct-IP protocol controller in map mode.

Reports: #16869 / #14447 (Windows or macOS controller -> macOS host, modifier stays down after
copying or clicking), discussion #15084 (Command), discussion #11842 (Fn after an F key).

Scenarios (each run three times, the sink logs what the focused app receives):
  CMDMOVE    Cmd down, pointer moves carrying Cmd (as the client sends while the key is held),
             pointer stops, Cmd up, then type a
  CMD        the same without the moves (control)
  SHIFTMOVE  Shift down, moves carrying Shift, Shift up, then type a
  F4         tap F4, then type d
  HOME       tap Home, then type d
After each "type", the HID / combined-session state of the key is logged, then one plain pointer move,
then another letter.
"""
import ctypes
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import case as C  # noqa: E402

pb, cg, log = C.pb, C.cg, C.log
cg.CGMainDisplayID.restype = ctypes.c_uint32
cg.CGDisplayPixelsWide.restype = ctypes.c_size_t
cg.CGDisplayPixelsWide.argtypes = [ctypes.c_uint32]
cg.CGDisplayPixelsHigh.restype = ctypes.c_size_t
cg.CGDisplayPixelsHigh.argtypes = [ctypes.c_uint32]
KC = {"Cmd": 0x37, "Shift": 0x38, "A": 0x00, "D": 0x02, "F4": 0x76, "Home": 0x73, "Space": 0x31, "Esc": 0x35}
CK = {"Cmd": pb.ControlKey.Value("Meta"), "Shift": pb.ControlKey.Value("Shift")}


def key(ctl, name, down):
    ctl.send(pb.Message(key_event=pb.KeyEvent(mode=pb.Map, chr=KC[name], down=down)))
    log(f"sent {name} {'down' if down else 'up'}")


def tap(ctl, name):
    key(ctl, name, True)
    time.sleep(0.06)
    key(ctl, name, False)


def mouse(ctl, x, y, mods=(), typ=0, btn=0):
    ctl.send(pb.Message(mouse_event=pb.MouseEvent(mask=typ | (btn << 3), x=x, y=y,
                                                  modifiers=[CK[m] for m in mods])))


def state(tag, code):
    log(f"state {tag}: hid_key={cg.CGEventSourceKeyState(1, code)} comb_key={cg.CGEventSourceKeyState(0, code)} "
        f"hid_flags={cg.CGEventSourceFlagsState(1):#x} comb_flags={cg.CGEventSourceFlagsState(0):#x}")


def held(ctl, mod, moves, tag, cx, cy):
    log(f"== {tag}: {mod} down, {'pointer moves carrying it, ' if moves else ''}{mod} up, then a")
    x = cx
    mouse(ctl, x, cy)
    time.sleep(0.4)
    key(ctl, mod, True)
    time.sleep(0.15)
    if moves:
        for _ in range(6):
            x += 4
            mouse(ctl, x, cy, mods=[mod])
            time.sleep(0.03)
        log(f"moved 6x carrying {mod}, pointer stops")
    time.sleep(0.2)
    key(ctl, mod, False)
    time.sleep(0.05)
    state("+50ms after release", KC[mod])
    time.sleep(0.45)
    state("+500ms after release", KC[mod])
    log("type a")
    tap(ctl, "A")
    time.sleep(0.6)
    state("after a", KC[mod])
    mouse(ctl, x + 3, cy)
    log("one plain pointer move")
    time.sleep(0.4)
    state("after plain move", KC[mod])
    log("type a")
    tap(ctl, "A")
    time.sleep(0.8)


def heldclick(ctl, mod, moves, tag, cx, cy):
    log(f"== {tag}: {mod} down, {'pointer moves carrying it, ' if moves else ''}{mod} up, then a click without moving")
    x = cx
    mouse(ctl, x, cy)
    time.sleep(0.4)
    key(ctl, mod, True)
    time.sleep(0.15)
    if moves:
        for _ in range(6):
            x += 4
            mouse(ctl, x, cy, mods=[mod])
            time.sleep(0.03)
    time.sleep(0.2)
    key(ctl, mod, False)
    time.sleep(0.5)
    state("+500ms after release", KC[mod])
    log("click (no move)")
    mouse(ctl, x, cy, typ=1, btn=1)
    time.sleep(0.08)
    mouse(ctl, x, cy, typ=2, btn=1)
    time.sleep(0.5)
    state("after click", KC[mod])
    log("move, then click")
    mouse(ctl, x + 3, cy)
    time.sleep(0.2)
    mouse(ctl, x + 3, cy, typ=1, btn=1)
    time.sleep(0.08)
    mouse(ctl, x + 3, cy, typ=2, btn=1)
    time.sleep(0.8)


def fkey(ctl, k, tag):
    log(f"== {tag}: tap {k}, then d")
    tap(ctl, k)
    time.sleep(0.4)
    log(f"state after {k}: comb_flags={cg.CGEventSourceFlagsState(0):#x} hid_flags={cg.CGEventSourceFlagsState(1):#x}")
    log("type d")
    tap(ctl, "D")
    time.sleep(0.8)
    log("type d")
    tap(ctl, "D")
    time.sleep(0.8)


def heldspace(ctl, moves, tag, cx, cy):
    log(f"== {tag}: Cmd down, {'pointer moves carrying it, ' if moves else ''}Cmd up, wait 2 s, then Space")
    x = cx
    mouse(ctl, x, cy)
    time.sleep(0.4)
    key(ctl, "Cmd", True)
    time.sleep(0.15)
    if moves:
        for _ in range(6):
            x += 4
            mouse(ctl, x, cy, mods=["Cmd"])
            time.sleep(0.03)
    time.sleep(0.2)
    key(ctl, "Cmd", False)
    time.sleep(2)
    state("+2s after release", KC["Cmd"])
    log("tap Space")
    tap(ctl, "Space")
    time.sleep(2.5)
    state("after Space", KC["Cmd"])
    log("Esc, then click to refocus")
    tap(ctl, "Esc")
    time.sleep(0.5)
    mouse(ctl, x, cy, typ=1, btn=1)
    mouse(ctl, x, cy, typ=2, btn=1)
    time.sleep(1.5)


def main():
    cm = C.FakeCm()
    if not cm.ready.wait(10):
        raise RuntimeError("fake CM not ready")
    a = C.Ctl("e2eA", show_cursor=False)
    a.log_in()
    cm.by_peer("e2eA")
    d = cg.CGMainDisplayID()
    w, h = cg.CGDisplayPixelsWide(d), cg.CGDisplayPixelsHigh(d)
    cx, cy = w // 2, h // 2
    log(f"display {w}x{h}, pointer at {cx},{cy}")
    time.sleep(3)
    mouse(a, cx, cy)
    time.sleep(0.2)
    mouse(a, cx, cy, typ=1, btn=1)
    mouse(a, cx, cy, typ=2, btn=1)
    time.sleep(1)
    if os.environ.get("E2E_SPACE"):
        log("== SPOTLIGHT positive control: Cmd held while Space is tapped")
        key(a, "Cmd", True)
        time.sleep(0.15)
        tap(a, "Space")
        time.sleep(0.15)
        key(a, "Cmd", False)
        time.sleep(2.5)
        log("Esc, then click to refocus")
        tap(a, "Esc")
        time.sleep(0.5)
        mouse(a, cx, cy, typ=1, btn=1)
        mouse(a, cx, cy, typ=2, btn=1)
        time.sleep(1.5)
        for i in (1, 2, 3):
            heldspace(a, True, f"CMDMOVESPACE-{i}", cx, cy)
            heldspace(a, False, f"CMDSPACE-{i}", cx, cy)
        log("== end")
        time.sleep(1)
        return
    if os.environ.get("E2E_CLICK"):
        for i in (1, 2, 3):
            heldclick(a, "Cmd", True, f"CMDMOVECLICK-{i}", cx, cy)
            heldclick(a, "Cmd", False, f"CMDCLICK-{i}", cx, cy)
            heldclick(a, "Shift", True, f"SHIFTMOVECLICK-{i}", cx, cy)
        log("== end")
        time.sleep(1)
        return
    for i in (1, 2, 3):
        held(a, "Cmd", True, f"CMDMOVE-{i}", cx, cy)
        held(a, "Cmd", False, f"CMD-{i}", cx, cy)
        held(a, "Shift", True, f"SHIFTMOVE-{i}", cx, cy)
        fkey(a, "F4", f"F4-{i}")
        fkey(a, "Home", f"HOME-{i}")
    log("== end")
    time.sleep(1)


if __name__ == "__main__":
    main()
