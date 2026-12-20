"""Final integration e2e for rustdesk/rustdesk#17736 (arboard 417cc6c -> 08845a5), Windows side.

One direct-IP protocol controller session to the local `rustdesk.exe --server`. Every case prints one
line "<case>: key=value | ..." and the JSON of all results is printed at the end.

  A  arboard#15/#19  bitmap-only copies: ImageRgba sent, and CF_DIB that later local apps read
  B  arboard#21      indexed images: ImageRgba sent, with alpha
  C  arboard#16      host -> controller: a "PNG"-only copy, a bitmap + "PNG" (Snipping Tool) copy
  D  arboard#16      controller -> host: what local apps read after RGBA, PNG, RGBA + PNG arrive
  F  #17735          a WinForms SetImage copy: how many times it is sent
  E  arboard#16      GDI objects of the --server process over 20 image reads
"""
import ctypes
import ctypes.wintypes as wt
import io
import json
import os
import struct
import subprocess
import sys
import time
import zlib

import numpy as np
import psutil
from PIL import Image

import exp
import message_pb2 as pb
import palette_probe as pp
from rdproto import Conn, content, images, login, names, rgba_of

HERE = os.path.dirname(os.path.abspath(__file__))
RegisterClipboardFormatW = exp.sig(exp.u32.RegisterClipboardFormatW, wt.UINT, wt.LPCWSTR)
PNG_FMT = RegisterClipboardFormatW("PNG")
W, H = exp.W, exp.H
OUT = {}


def report(name, res, keys):
    OUT[name] = res
    print(f"{name}: " + " | ".join(f"{k}={res.get(k)}" for k in keys), flush=True)


def png_of(rgb):
    h, w, _ = rgb.shape
    rgba = np.concatenate([rgb, np.full((h, w, 1), 255, np.uint8)], axis=-1)
    raw = b"".join(b"\x00" + rgba[y].tobytes() for y in range(h))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def dib_of(rgb):
    px = exp.bottom_up_bgra(rgb)
    return exp.info_header(rgb.shape[1], rgb.shape[0], 32, 0, len(px)) + px


def place_multi(items):
    exp.open_cb()
    exp.EmptyClipboard()
    ok = True
    for fmt, data in items:
        hg = exp.GlobalAlloc(0x0042, len(data))
        p = exp.GlobalLock(hg)
        ctypes.memmove(p, data, len(data))
        exp.GlobalUnlock(hg)
        ok = bool(exp.SetClipboardData(fmt, hg)) and ok
    exp.CloseClipboard()
    return ok


def wait_image(conn, seconds=10):
    got = conn.pump(seconds, until=lambda: bool(images(conn.clips)))
    conn.pump(1.5)  # a second send of the same copy would arrive here
    return got


def rgb_alpha(c):
    a = rgba_of(c)
    if a is None:
        return None, "bad size"
    return a[:, :, :3].copy(), f"{a[:, :, 3].min()}..{a[:, :, 3].max()}"


def first_rgba(conn):
    for c in images(conn.clips):
        if c.format == pb.ImageRgba:
            return c
    return None


def host_readers(ref, readers):
    res = {}
    for r in readers:
        img, log = exp.run_reader(r)
        res[r] = exp.compare(img, ref)
        res[f"{r}_log"] = log
    return res


def section_a(conn):
    for src in ("bitmap", "prtsc", "v5spec", "dibrgb"):
        conn.pump(4)
        conn.clips.clear()
        res = {"place": exp.place(src)}
        if src == "prtsc" and res["place"].split("sequence ")[1].split(" -> ")[0] == res["place"].split(" -> ")[1]:
            res["controller"] = "PrtSc placed nothing on this image"
            report(f"A-{src}", res, ["controller"])
            continue
        res["formats"] = ", ".join(exp.formats())
        wait_image(conn)
        ref = exp.ref_bitmap() if src in ("bitmap", "prtsc") else exp.color_pattern(W, H, exp.SEED)
        c = first_rgba(conn)
        if c:
            rgb, res["alpha"] = rgb_alpha(c)
            res["controller"] = exp.compare(rgb, ref)
        else:
            res["controller"] = "no ImageRgba received"
        res["images_sent"] = len(images(conn.clips))
        res.update(host_readers(ref, ["rawdib", "pillow", "chrome"]))
        report(f"A-{src}", res, ["controller", "alpha", "images_sent", "rawdib", "pillow", "chrome", "formats"])


def section_b(conn):
    for name in ("dib8", "dib4", "dib1", "v5-8", "dib24-table16", "dib24"):
        conn.pump(4)
        conn.clips.clear()
        placer, expected = pp.case(name)
        placer()
        wait_image(conn)
        c = first_rgba(conn)
        res = {"formats": ", ".join(exp.formats()), "images_sent": len(images(conn.clips))}
        if c:
            rgb, alpha = rgb_alpha(c)
            res["controller"], res["alpha"] = exp.compare(rgb, expected), alpha
        else:
            res["controller"] = "no ImageRgba received"
        report(f"B-{name}", res, ["controller", "alpha", "images_sent", "formats"])


def section_c(conn):
    rgb = exp.color_pattern(W, H, 7)
    png = png_of(rgb)
    conn.pump(4)
    conn.clips.clear()
    res = {"placed": place_multi([(PNG_FMT, png)]), "formats": ", ".join(exp.formats())}
    wait_image(conn, 8)
    res["received"] = names(conn.clips)
    pngs = [c for c in images(conn.clips) if c.format == pb.ImagePng]
    if pngs:
        data = content(pngs[0])
        res["png_equals_source"] = data == png
        res["controller"] = exp.compare(np.asarray(Image.open(io.BytesIO(data)).convert("RGB")), rgb)
    else:
        res["controller"] = "no ImagePng received"
    report("C-png-only", res, ["controller", "png_equals_source", "received", "formats"])

    rgb = exp.color_pattern(W, H, 8)
    conn.pump(4)
    conn.clips.clear()
    res = {"placed": place_multi([(PNG_FMT, png_of(rgb)), (exp.CF_DIB, dib_of(rgb))]),
           "formats": ", ".join(exp.formats())}
    wait_image(conn, 8)
    res["received"] = names(conn.clips)
    res["images_sent"] = len(images(conn.clips))
    c = first_rgba(conn)
    if c:
        got, res["alpha"] = rgb_alpha(c)
        res["controller"] = exp.compare(got, rgb)
    else:
        res["controller"] = "no ImageRgba received"
    report("C-bitmap-and-png", res, ["images_sent", "received", "controller", "alpha", "formats"])


def section_d(conn):
    cases = [("rgba", 9), ("png", 10), ("rgba-png", 11)]
    for kind, seed in cases:
        rgb = exp.color_pattern(W, H, seed)
        rgba = np.concatenate([rgb, np.full((H, W, 1), 255, np.uint8)], axis=-1).tobytes()
        clips = []
        if "rgba" in kind:
            clips.append(pb.Clipboard(compress=False, content=rgba, width=W, height=H, format=pb.ImageRgba))
        if "png" in kind:
            clips.append(pb.Clipboard(compress=False, content=png_of(rgb), format=pb.ImagePng))
        conn.pump(3)
        conn.clips.clear()
        conn.send_clipboards(clips)
        conn.pump(3)
        res = {"formats": ", ".join(exp.formats())}
        res.update(host_readers(rgb, ["winforms", "qt", "chrome", "pillow"]))
        report(f"D-send-{kind}", res, ["formats", "winforms", "qt", "chrome", "pillow"])
        conn.pump(2)


def section_f(conn):
    conn.pump(4)
    conn.clips.clear()
    r = subprocess.run(["powershell.exe", "-NoProfile", "-STA", "-File", os.path.join(HERE, "winforms_set.ps1"),
                        "-Kind", "image", "-Seed", "41"], capture_output=True, text=True, timeout=60)
    wait_image(conn, 8)
    conn.pump(3)
    res = {"writer": (r.stdout + r.stderr).strip(), "images_sent": len(images(conn.clips)),
           "received": names(conn.clips), "formats": ", ".join(exp.formats())}
    c = first_rgba(conn)
    if c:
        res["alpha"] = rgb_alpha(c)[1]
    report("F-winforms-setimage", res, ["images_sent", "writer", "alpha", "received"])


def gdi_by_pid():
    out = {}
    for p in psutil.process_iter(["name", "cmdline"]):
        if (p.info["name"] or "").lower() != "rustdesk.exe":
            continue
        h = exp.k32.OpenProcess(0x1000, False, p.pid)
        if not h:
            continue
        out[p.pid] = {"gdi": exp.u32.GetGuiResources(h, 0), "args": " ".join((p.info["cmdline"] or [])[1:])}
        exp.k32.CloseHandle(h)
    return out


def section_e(conn, rounds=20):
    conn.pump(4)
    before = gdi_by_pid()
    sent = 0
    for i in range(rounds):
        conn.clips.clear()
        exp.place_global(exp.CF_DIB, dib_of(exp.color_pattern(W, H, 300 + i)))
        sent += conn.pump(6, until=lambda: bool(images(conn.clips)))
        conn.pump(0.5)
    conn.pump(2)
    after = gdi_by_pid()
    per = {v["args"] or "(ui)": f"{v['gdi']}->{after.get(pid, {}).get('gdi')}" for pid, v in before.items()}
    server = [f"{v['gdi']}->{after.get(pid, {}).get('gdi')}" for pid, v in before.items() if "--server" in v["args"]]
    res = {"rounds": rounds, "rounds_sent": sent, "server_gdi": server, "all": per}
    report("E-gdi", res, ["server_gdi", "rounds_sent", "rounds", "all"])


def main():
    conn = Conn(21118)
    status = login(conn, "Windows")
    print(f"login: {status}", flush=True)
    if status != "ok":
        return 1
    conn.pump(5)
    for section in (section_a, section_b, section_c, section_d, section_f, section_e):
        try:
            section(conn)
        except Exception as e:  # noqa: BLE001
            print(f"{section.__name__}: failed: {e!r}", flush=True)
            OUT[section.__name__] = repr(e)
    print(json.dumps(OUT, indent=1, default=str))
    return 0


if __name__ == "__main__":
    sys.exit(main())
