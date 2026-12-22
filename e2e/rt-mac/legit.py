"""Ordinary copies received on macOS, each sent the way a RustDesk peer sends it (one
MultiClipboards message; every entry zstd-compressed with its content size when that is smaller):
plain text; rich text (text + HTML); a 1280x720 image, the 8K image of the two-peer test and the
heaviest 8K copy (random pixels), each as ImageRgba + ImagePng in one message. After each, the
general pasteboard is read back and compared with what was sent.

  legit.py host <server pid> <assets dir>   a protocol controller sends to `RustDesk --server`
  legit.py ctl <pid file> <assets dir>      a fake host on 127.0.0.1:21128 sends to `RustDesk --connect`
"""
import hashlib
import json
import os
import sys
import tempfile
import time

import zstandard
from PIL import Image

from rd import (OWNER, Conn, FakeHost, Sampler, frame, login, mem, pb, pb_find, pb_list, pb_save, pb_types,
                r1, sha, wait_pb_change)

SIDE, WHO, ASSETS = sys.argv[1], sys.argv[2], sys.argv[3]
Image.MAX_IMAGE_PIXELS = None


def entry(data, fmt, w=0, h=0):
    z = zstandard.ZstdCompressor(level=3, write_content_size=True).compress(data)
    small = len(z) < len(data)
    return pb.Clipboard(compress=small, content=z if small else data, format=fmt, width=w, height=h)


def rgba_sha(img):
    return hashlib.sha256(img.convert("RGBA").tobytes()).hexdigest()


def read(name):
    return open(os.path.join(ASSETS, name), "rb").read()


if SIDE == "host":
    pid = int(WHO)
    conn = Conn.connect("127.0.0.1", 21118)
    lr = login(conn, "Linux")
    assert lr.WhichOneof("union") != "error", lr.error
else:
    fh = FakeHost(21128)
    print("listening", flush=True)
    fh.accept_and_login()
    conn = fh.conn
    for _ in range(100):
        if os.path.exists(WHO) and open(WHO).read().strip():
            break
        time.sleep(0.1)
    pid = int(open(WHO).read().strip())
time.sleep(8)


def run(name, clips, check):
    msg = frame(pb.Message(multi_clipboards=pb.MultiClipboards(clipboards=clips)).SerializeToString())
    before = pb_list().get("changeCount")
    base = mem(pid)
    s = Sampler(pid, 0.02).start()
    conn.send_raw(msg)
    listing, secs = wait_pb_change(before, 150)
    time.sleep(3)
    s.stop()
    res = {"case": name, "side": SIDE, "wire_B": len(msg),
           "entries": [[pb.ClipboardFormat.Name(c.format), len(c.content), c.compress] for c in clips],
           "landed_after_s": secs if listing else None,
           "receiver_peak_footprint_delta": r1(s.peak("footprint") - base["footprint"]),
           "receiver_peak_rss_delta": r1(s.peak("rss") - base["rss"]),
           "receiver_footprint_after_delta": r1(mem(pid)["footprint"] - base["footprint"])}
    if listing:
        res["pasteboard_types"] = pb_types(listing)
        res["rustdesk_owner_marker"] = bool(pb_find(listing, OWNER))
        res.update(check(listing))
    else:
        res["result"] = "MISSING"
    print(json.dumps(res), flush=True)
    time.sleep(3)


def check_text(expected_txt):
    def f(listing):
        t = pb_find(listing, "public.utf8-plain-text")
        ok = bool(t) and t["sha256"] == sha(expected_txt)
        return {"text_B": t and t["size"], "text_equal": ok, "result": "PASS" if ok else "FAIL"}
    return f


def check_rich(expected_txt, expected_html):
    def f(listing):
        t = pb_find(listing, "public.utf8-plain-text")
        text_ok = bool(t) and t["sha256"] == sha(expected_txt)
        h = pb_find(listing, "public.html")
        got = b""
        if h:
            with tempfile.NamedTemporaryFile(delete=False) as tmp:
                path = tmp.name
            pb_save("public.html", path)
            got = open(path, "rb").read()
            os.unlink(path)
        html_equal = got == expected_html
        html_contains = expected_html in got
        ok = text_ok and html_contains
        return {"text_equal": text_ok, "html_B": len(got), "html_equal": html_equal,
                "html_contains_sent": html_contains, "html_extra_B": len(got) - len(expected_html) if html_contains else None,
                "result": "PASS" if ok else "FAIL"}
    return f


def check_image(png, rgba_hash, size):
    def f(listing):
        out = {}
        p = pb_find(listing, "public.png")
        out["png_B"] = p and p["size"]
        out["png_bytes_equal"] = bool(p) and p["sha256"] == sha(png)
        t = pb_find(listing, "public.tiff")
        out["tiff_B"] = t and t["size"]
        out["tiff_pixels_equal"] = None
        if t:
            with tempfile.NamedTemporaryFile(suffix=".tiff", delete=False) as tmp:
                path = tmp.name
            if pb_save("public.tiff", path):
                im = Image.open(path)
                out["tiff_size"] = list(im.size)
                out["tiff_pixels_equal"] = im.size == size and rgba_sha(im) == rgba_hash
            os.unlink(path)
        ok = out["png_bytes_equal"] and out["tiff_pixels_equal"]
        out["result"] = "PASS" if ok else "FAIL"
        return out
    return f


txt = read("text.txt")
run("text", [entry(txt, pb.Text)], check_text(txt))
rich_txt, rich_html = read("rich.txt"), read("rich.html")
run("rich-text+html", [entry(rich_txt, pb.Text), entry(rich_html, pb.Html)], check_rich(rich_txt, rich_html))
for name in ("img720", "img8k", "noise8k"):
    png = read(f"{name}.png")
    im = Image.open(os.path.join(ASSETS, f"{name}.png")).convert("RGBA")
    raw = im.tobytes()
    w, h = im.size
    rh = hashlib.sha256(raw).hexdigest()
    del im
    clips = [entry(raw, pb.ImageRgba, w, h), entry(png, pb.ImagePng, w, h)]
    del raw
    run(f"{name}-rgba+png", clips, check_image(png, rh, (w, h)))
    del clips
print(json.dumps({"side": SIDE, "conn_alive": conn.closed is None, "closed": conn.closed}), flush=True)
