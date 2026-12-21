"""r17407 M1/M2 scenario: a protocol controller turns macOS privacy mode on, displays are added,
removed and resized, and after each step the controller's messages, the gamma tables and local
input are recorded. Usage: pm.py <pmh helper> <out dir> <base|flap>"""
import os
import subprocess
import sys
import time

import rdc

PMH, OUT = sys.argv[1], sys.argv[2]
T0 = time.time()
VD = {"proc": None, "id": None}


def log(*a):
    line = f"[{time.strftime('%H:%M:%S', time.gmtime())} +{time.time() - T0:6.1f}s] " + " ".join(str(x) for x in a)
    print(line, flush=True)


def helper(*args, timeout=30):
    r = subprocess.run([PMH, *args], capture_output=True, text=True, timeout=timeout)
    return (r.stdout + r.stderr).strip()


def online():
    for line in helper("displays").splitlines():
        if line.startswith("online="):
            return int(line.split("=")[1])
    return 1


def measure(tag):
    for line in helper("displays").splitlines():
        log(f"  {tag} {line}")
    log(f"  {tag} {helper('input')}")
    n = online()
    shots = [os.path.join(OUT, "shots", f"{tag}-d{i + 1}.png") for i in range(n)]
    subprocess.run(["screencapture", "-x", *shots], capture_output=True, timeout=30)


def vd_start(serial):
    idf = os.path.join(OUT, f"vid-{serial}")
    if os.path.exists(idf):
        os.remove(idf)
    VD["proc"] = subprocess.Popen([PMH, "vd", "1280", "800", str(serial), idf],
                                  stdout=open(os.path.join(OUT, "vd.log"), "a"), stderr=subprocess.STDOUT)
    for _ in range(60):
        if os.path.exists(idf) and os.path.getsize(idf) > 0:
            VD["id"] = open(idf).read().strip()
            return VD["id"]
        time.sleep(0.25)
    return None


def vd_stop():
    if VD["proc"]:
        VD["proc"].terminate()
        VD["proc"].wait(10)
        VD["proc"] = None


def toggle(conn, on, tag):
    m = conn.mark()
    rdc.toggle_privacy(conn, on)
    got = conn.wait_privacy(m, 15)
    time.sleep(1)
    got = conn.privacy_since(m)
    log(f"R {tag}: sent turn-{'on' if on else 'off'} -> {[e[2] for e in got] or 'NO REPLY'}")
    return got


def watch(conn, seconds, tag):
    m = conn.mark()
    time.sleep(seconds)
    got = conn.privacy_since(m)
    log(f"R {tag}: privacy messages to the controller in {seconds}s: {[e[2] for e in got] or 'NONE'}"
        f"{' (connection closed: ' + conn.closed + ')' if conn.closed else ''}")
    return got


def second_login(tag):
    b = rdc.Conn("B")
    try:
        res = rdc.login(b)
    except Exception as e:  # noqa: BLE001
        res = f"exception {type(e).__name__}: {e}"
    log(f"R {tag}: second controller login -> {res}")
    b.close()
    return res


def nslog(pattern):
    try:
        return [l.strip() for l in open(os.path.join(OUT, "server.stderr"), errors="replace") if pattern in l]
    except OSError:
        return []


def main_gamma():
    for line in helper("displays").splitlines():
        if " main " in line:
            return line.rsplit(" ", 1)[-1]
    return "?"


def flap():
    os.makedirs(os.path.join(OUT, "shots"), exist_ok=True)
    log("S0 baseline, privacy mode off")
    measure("S0")
    a = rdc.Conn("A")
    log("R login A:", rdc.login(a))
    a.start_reader()
    time.sleep(3)
    log("F1 turn on")
    toggle(a, True, "F1")
    time.sleep(1)
    measure("F1")
    observed = False
    for i, life in enumerate([0, 0, 0, 10, 10, 10, 50, 50, 50, 200, 200, 200, 1000, 1000]):
        req0, exe0 = len(nslog("shutdown requested")), len(nslog("Executing deferred"))
        m = a.mark()
        out = helper("vdflap", str(17500 + i), str(life))
        time.sleep(4)
        req, exe = nslog("shutdown requested")[req0:], nslog("Executing deferred")[exe0:]
        got = a.privacy_since(m)
        log(f"R flap#{i} lifetime={life}ms ({out}): native shutdown requested={len(req)} executed={len(exe)} "
            f"main gamma={main_gamma()} controller privacy messages={[e[2] for e in got] or 'NONE'}")
        for line in req:
            log(f"    {line[-140:]}")
        if not exe:
            continue
        if not observed:
            observed = True
            watch(a, 10, f"flap#{i} +10s")
            measure("FX-after")
            second_login("FX-login")
            time.sleep(1)
            toggle(a, True, "FX-reon")
            time.sleep(1)
            measure("FX-reon")
            toggle(a, False, "FX-off")
            time.sleep(1)
            measure("FX-off")
        else:
            toggle(a, False, f"flap#{i} rearm-off")
        toggle(a, True, f"flap#{i} rearm-on")
        time.sleep(1)
    toggle(a, False, "F-end")
    time.sleep(1)
    measure("F-end")
    log(f"message counts A: {a.counts}")
    log(f"closed A: {a.closed}")
    a.close()


def native_lines(tag, req0, exe0):
    req, exe = nslog("shutdown requested")[req0:], nslog("Executing deferred")[exe0:]
    log(f"R {tag}: native 'shutdown requested'={len(req)} 'Executing deferred privacy mode shutdown'={len(exe)}")
    for line in req + exe:
        log(f"    {line[-150:]}")


def shim():
    """The server runs with R17407_NO_GAMMA=vendor: the harness's virtual displays have no gamma
    table as RustDesk sees them; the runner display is unchanged."""
    os.makedirs(os.path.join(OUT, "shots"), exist_ok=True)
    log("S0 baseline, privacy mode off")
    measure("S0")
    a = rdc.Conn("A")
    log("R login A:", rdc.login(a))
    a.start_reader()
    time.sleep(3)
    log("N1 turn on with the runner display only")
    toggle(a, True, "N1")
    time.sleep(1)
    measure("N1")
    log("N2 add a display that has no gamma table while privacy mode is on (M1 trigger)")
    req0, exe0 = len(nslog("shutdown requested")), len(nslog("Executing deferred"))
    vid = vd_start(17407)
    log(f"  virtual display id={vid}")
    watch(a, 12, "N2")
    native_lines("N2", req0, exe0)
    measure("N2")
    log("N3 a second controller logs in")
    second_login("N3")
    time.sleep(1)
    log("N4 the owner turns privacy mode on again")
    toggle(a, True, "N4")
    time.sleep(1)
    measure("N4")
    watch(a, 5, "N4 +5s")
    log("N5 the owner turns privacy mode off")
    toggle(a, False, "N5")
    time.sleep(1)
    measure("N5")
    log("N6 turn on with the runner display + the gamma-less display (M2 'mix')")
    req0, exe0 = len(nslog("shutdown requested")), len(nslog("Executing deferred"))
    toggle(a, True, "N6")
    time.sleep(1)
    measure("N6")
    log("N7 a second controller logs in")
    second_login("N7")
    log("N8 turn off, remove the display")
    toggle(a, False, "N8")
    vd_stop()
    time.sleep(3)
    measure("N8")
    native_lines("N6-N8", req0, exe0)
    log(f"message counts A: {a.counts}")
    log(f"closed A: {a.closed}")
    a.close()


def shimall():
    """The server runs with R17407_NO_GAMMA=all: no display has a gamma table as RustDesk sees it,
    like a headless Mac whose only displays lack one (M2 'gamma-less only')."""
    os.makedirs(os.path.join(OUT, "shots"), exist_ok=True)
    log("S0 baseline, privacy mode off")
    measure("S0")
    a = rdc.Conn("A")
    log("R login A:", rdc.login(a))
    a.start_reader()
    time.sleep(3)
    log("G1 turn on, only gamma-less displays")
    toggle(a, True, "G1")
    time.sleep(1)
    measure("G1")
    log("G2 a second controller logs in")
    second_login("G2")
    toggle(a, False, "G3")
    time.sleep(1)
    measure("G3")
    log(f"message counts A: {a.counts}")
    a.close()


def main():
    os.makedirs(os.path.join(OUT, "shots"), exist_ok=True)
    log("S0 baseline, privacy mode off")
    measure("S0")

    a = rdc.Conn("A")
    log("R login A:", rdc.login(a))
    a.start_reader()
    time.sleep(3)

    log("S1 turn on with the runner display only (M2 'runner display only')")
    toggle(a, True, "S1")
    time.sleep(1)
    measure("S1")

    log("S2 add a CGVirtualDisplay while privacy mode is on (M1 trigger)")
    vid = vd_start(17407)
    log(f"  virtual display id={vid}")
    watch(a, 12, "S2")
    measure("S2")

    log("S3 a second controller logs in")
    second_login("S3")
    time.sleep(1)

    log("S4 the owner turns privacy mode on again")
    toggle(a, True, "S4")
    time.sleep(1)
    measure("S4")

    log("S5 the owner turns privacy mode off")
    toggle(a, False, "S5")
    time.sleep(1)
    measure("S5")

    log("S6 turn on with the runner display + the CGVirtualDisplay (M2 'mix')")
    toggle(a, True, "S6")
    time.sleep(1)
    measure("S6")

    log("S7 control: switch the virtual display to its other mode while privacy mode is on")
    if vid:
        log("  " + " | ".join(helper("setmode", vid, "960", "600").splitlines()))
    watch(a, 8, "S7")
    measure("S7")

    log("S8 control: remove the virtual display while privacy mode is on")
    vd_stop()
    watch(a, 10, "S8")
    measure("S8")

    log("S9 the owner turns privacy mode off")
    toggle(a, False, "S9")
    time.sleep(1)
    measure("S9")

    log("S10 add the virtual display while privacy mode is off, then turn on (M2 'mix', fresh)")
    vid = vd_start(17408)
    log(f"  virtual display id={vid}")
    time.sleep(6)
    toggle(a, True, "S10")
    time.sleep(1)
    measure("S10")
    toggle(a, False, "S10off")
    vd_stop()

    log(f"message counts A: {a.counts}")
    log(f"closed A: {a.closed}")
    a.close()


if __name__ == "__main__":
    try:
        {"flap": flap, "shim": shim, "shimall": shimall}.get((sys.argv[3:] or ["base"])[0], main)()
    finally:
        vd_stop()
