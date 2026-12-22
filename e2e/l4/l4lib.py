"""Shared helpers for the L4 retest on Windows (received clipboard decode budget, src/clipboard.rs).

Memory of the receiving RustDesk process is read with psutil: wset (working set), private (commit),
peak_wset and peak_private (lifetime peaks kept by Windows). Sizes and message shapes are those of the
Linux harness refs/e2e/fix-decomp-harness (200 MiB per entry, zstd level 3)."""
import ctypes
import hashlib
import io
import json
import os
import random
import re
import struct
import sys
import threading
import time

import numpy as np
import psutil
import zstandard

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import wclip  # noqa: E402
import message_pb2 as pb  # noqa: E402
from rdproto import frame  # noqa: E402

MiB = 1 << 20
SIZE = int(os.environ.get("SIZE", str(200 * MiB)))
SYS_LOG = r"C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\log"
USER_LOG = os.path.join(os.environ.get("APPDATA", ""), "RustDesk", "log")
DROP_LINE = "Dropping clipboard message"


def mem(pid):
    m = psutil.Process(pid).memory_info()
    return {"wset": m.wset / MiB, "private": m.private / MiB, "peak_wset": m.peak_wset / MiB,
            "peak_private": m.peak_pagefile / MiB}


class Sampler(threading.Thread):
    def __init__(self, pid, every=0.005):
        super().__init__(daemon=True)
        self.pid, self.every = pid, every
        self.samples = []
        self.stop = threading.Event()

    def run(self):
        p = psutil.Process(self.pid)
        while not self.stop.is_set():
            try:
                m = p.memory_info()
            except psutil.Error:
                break
            self.samples.append((time.time(), m.wset / MiB, m.private / MiB))
            time.sleep(self.every)


def summarize(base, after, samples, t0):
    pw = max(samples, key=lambda s: s[1]) if samples else (t0, base["wset"], base["private"])
    pp = max(samples, key=lambda s: s[2]) if samples else pw
    over = [s for s in samples if s[2] > base["private"] + 50]
    return {
        "base_wset": round(base["wset"], 1), "base_private": round(base["private"], 1),
        "sampled_peak_wset_delta": round(pw[1] - base["wset"], 1),
        "sampled_peak_private_delta": round(pp[2] - base["private"], 1), "peak_at_s": round(pp[0] - t0, 3),
        "peak_wset_lifetime_before": round(base["peak_wset"], 1), "peak_wset_lifetime_after": round(after["peak_wset"], 1),
        "peak_private_lifetime_before": round(base["peak_private"], 1),
        "peak_private_lifetime_after": round(after["peak_private"], 1),
        "private_held_after_15s": round(after["private"] - base["private"], 1),
        "wset_held_after_15s": round(after["wset"] - base["wset"], 1),
        "private_above_base+50MiB_window_s": [round(over[0][0] - t0, 3), round(over[-1][0] - t0, 3)] if over else None,
        "samples": len(samples)}


def log_count(root, needle=DROP_LINE):
    n = 0
    for dirpath, _dirs, files in os.walk(root):
        for f in files:
            if f.endswith(".log"):
                try:
                    with open(os.path.join(dirpath, f), encoding="utf-8", errors="replace") as fh:
                        n += sum(needle in line for line in fh)
                except OSError:
                    pass
    return n


def log_tail(root, needles, last=8):
    out = []
    for dirpath, _dirs, files in os.walk(root):
        for f in sorted(files):
            if f.endswith(".log"):
                try:
                    with open(os.path.join(dirpath, f), encoding="utf-8", errors="replace") as fh:
                        out.extend(re.sub(r"\b\d{9,10}\b", "<id>", line.rstrip()[:240])
                                   for line in fh if any(n in line for n in needles))
                except OSError:
                    pass
    return out[-last:]


# ---- what the flood cases send (as fix-decomp-harness h/clipflood.py) ----
def flood_wire(msgs, entries, fmt):
    raw = (b"\0" if fmt == "rgba-bad" else b"A") * SIZE
    comp = zstandard.ZstdCompressor(level=3).compress(raw)
    del raw
    if fmt == "rgba-bad":
        clip = pb.Clipboard(compress=True, content=comp, format=pb.ImageRgba, width=16, height=16)
    else:
        clip = pb.Clipboard(compress=True, content=comp, format=pb.Text)
    one = frame(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=[clip] * entries)).SerializeToString())
    return one * msgs, len(comp)


# ---- ordinary copies ----
def rich_text():
    rnd = random.Random(17760)
    words = ["remote", "desktop", "clipboard", "Größe", "日本語", "naïve", "budget", "frame", "copy", "paste"]
    lines = [" ".join(rnd.choice(words) for _ in range(12)) + f" #{i}" for i in range(2400)]
    text = "\n".join(lines)
    body = "".join(f"<p><b>{i}</b> <i>{l}</i></p>\n" for i, l in enumerate(lines))
    html = f"<div class=\"rt17760\">\n{body}</div>"
    return text, html


def photo_rgba(w, h, seed):
    rng = np.random.default_rng(seed)
    xs = (np.arange(w, dtype=np.uint32) * 37 // 64 % 256).astype(np.uint8)
    ys = (np.arange(h, dtype=np.uint32) * 59 // 64 % 256).astype(np.uint8)
    img = np.empty((h, w, 4), np.uint8)
    img[:, :, 0] = np.add.outer(ys, xs)
    img[:, :, 1] = ys[:, None]
    img[:, :, 2] = xs[None, :]
    img[:, :, 3] = 255
    img[:, :, :3] ^= rng.integers(0, 32, size=(h, w, 3), dtype=np.uint8)
    return img


def noise_rgba(w, h, seed):
    rng = np.random.default_rng(seed)
    img = rng.integers(0, 256, size=(h, w, 4), dtype=np.uint8)
    img[:, :, 3] = 255
    return img


def png_of(img):
    from PIL import Image
    buf = io.BytesIO()
    Image.fromarray(img, "RGBA").save(buf, format="PNG", compress_level=1)
    return buf.getvalue()


def entry(data, fmt, w=0, h=0):
    """Like the sender (clipboard.rs plain_to_proto / image_to_proto): compressed only when smaller."""
    z = zstandard.ZstdCompressor(level=3, write_content_size=True).compress(data)
    small = len(z) < len(data)
    return pb.Clipboard(compress=small, content=z if small else data, format=fmt, width=w, height=h)


def msg_of(clips):
    return pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=clips))


# ---- reading this session's clipboard ----
CF_DIBV5 = 17


def read_bytes(fmt):
    wclip.open_cb()
    try:
        h = wclip.GetClipboardData(fmt)
        if not h:
            return None
        n = wclip.GlobalSize(h)
        p = wclip.GlobalLock(h)
        try:
            return ctypes.string_at(p, n)
        finally:
            wclip.GlobalUnlock(h)
    finally:
        wclip.CloseClipboard()


def text_size():
    ok, size, _ = wclip.read_format(wclip.CF_UNICODETEXT)
    return size if ok else None


def read_dibv5_rgb():
    """(w, h, RGB array top-down) from CF_DIBV5, or None."""
    data = read_bytes(CF_DIBV5)
    if not data:
        return None
    hsize, w, h, _planes, bpp, comp = struct.unpack("<IiiHHI", data[:20])
    clr_used = struct.unpack("<I", data[32:36])[0]
    off = hsize + (12 if comp == 3 and hsize == 40 else 0) + clr_used * 4
    if bpp != 32:
        return {"error": f"bpp {bpp} comp {comp}"}
    px = np.frombuffer(data, np.uint8, count=abs(h) * w * 4, offset=off).reshape(abs(h), w, 4)
    if h > 0:
        px = px[::-1]
    return w, abs(h), px[:, :, [2, 1, 0]], comp


def check_image(img, png):
    """Compare this session's clipboard with the image sent: CF_DIBV5 pixels and the image/png bytes."""
    res = {}
    try:
        got = read_dibv5_rgb()
        if got is None:
            res["dibv5"] = "absent"
        elif isinstance(got, dict):
            res["dibv5"] = got["error"]
        else:
            w, h, rgb, comp = got
            same = (w, h) == (img.shape[1], img.shape[0]) and np.array_equal(rgb, img[:, :, :3])
            res["dibv5"] = f"{w}x{h} comp={comp} pixels_equal={same}"
        pngfmt = wclip.RegisterClipboardFormatW("image/png")
        b = read_bytes(pngfmt)
        if b is None:
            res["image/png"] = "absent"
        else:
            # GlobalSize can round up; compare the PNG's own length.
            res["image/png"] = f"{len(b)}B sha_equal={hashlib.sha256(b[:len(png)]).hexdigest() == hashlib.sha256(png).hexdigest()}"
        res["formats"] = wclip.formats()
    except Exception as e:  # noqa: BLE001
        res["error"] = repr(e)
    return res


def check_text(text, html):
    res = {}
    try:
        t = wclip.read_text()
        res["text"] = f"{len(t)} chars equal={t == text}" if t is not None else "absent"
        hf = wclip.RegisterClipboardFormatW("HTML Format")
        b = read_bytes(hf)
        if b is None:
            res["html"] = "absent"
        else:
            s = b.rstrip(b"\0").decode("utf-8", "replace")
            frag = s.split("<!--StartFragment-->", 1)[-1].split("<!--EndFragment-->", 1)[0]
            res["html"] = f"cf_html {len(b)}B fragment_equal={frag.strip() == html.strip()} contains={html in s}"
        res["formats"] = wclip.formats()
    except Exception as e:  # noqa: BLE001
        res["error"] = repr(e)
    return res


def wait_for(pred, timeout, every=0.5):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            v = pred()
            if v:
                return v
        except Exception:  # noqa: BLE001
            pass
        time.sleep(every)
    return None


def wait_seq(seq0, timeout, tick):
    """Wait for the clipboard sequence number to move past seq0 without opening the clipboard (opening it
    while RustDesk writes a large image can make RustDesk's own OpenClipboard attempts fail), then let
    it settle. tick(seconds) keeps the peer connection serviced."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        if wclip.GetClipboardSequenceNumber() != seq0:
            tick(1.5)
            return True
        tick(0.25)
    return False


def emit(tag, obj):
    print(f"{tag}: {json.dumps(obj)}", flush=True)
