"""Final integration e2e for rustdesk/rustdesk#17736, macOS side (arboard#18).

A direct-IP protocol controller sends images to the local `RustDesk --server`, the way a Windows,
macOS or Linux peer does. After each, `pbpaste` (pbpaste.swift) lists the general pasteboard's items
and pastes it into an NSTextView the way Edit > Paste does, counting the inserted images.
"""
import json
import os
import struct
import subprocess
import sys
import zlib

import message_pb2 as pb
from rdproto import Conn, login

W, H = 64, 32


def pattern(seed):
    out = bytearray()
    for y in range(H):
        for x in range(W):
            out += bytes(((x * 37 + seed * 7) % 256, (y * 59 + seed * 13) % 256, ((x + y) * 17 + seed * 29) % 256, 255))
    return bytes(out)


def png_of(rgba):
    raw = b"".join(b"\x00" + rgba[y * W * 4:(y + 1) * W * 4] for y in range(H))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def main():
    conn = Conn(21118)
    status = login(conn, "Windows")
    print(f"login: {status}", flush=True)
    if status != "ok":
        return 1
    conn.pump(5)
    out = {}
    for i, kind in enumerate(["rgba-png", "rgba", "png", "rgba-png"]):
        rgba = pattern(50 + i)
        clips = []
        if "rgba" in kind:
            clips.append(pb.Clipboard(compress=False, content=rgba, width=W, height=H, format=pb.ImageRgba))
        if "png" in kind:
            clips.append(pb.Clipboard(compress=False, content=png_of(rgba), format=pb.ImagePng))
        conn.pump(2)
        conn.send_clipboards(clips)
        conn.pump(4)
        r = subprocess.run([os.environ["PBPASTE"], "general"], capture_output=True, text=True, timeout=60)
        try:
            res = json.loads(r.stdout)
        except ValueError:
            res = {"error": (r.stdout + r.stderr).strip()[-300:]}
        items = res.get("items", [])
        image_items = [it["types"] for it in items if any("png" in t or "tiff" in t for t in it["types"])]
        paste = res.get("paste", {})
        name = f"M{i + 1}-send-{kind}"
        out[name] = res
        print(f"{name}: pasted_images={paste.get('attachments')} | image_items={len(image_items)} | "
              f"items={[[t.split('=')[0] for t in it['types']] for it in items]} | detail={paste.get('detail')}",
              flush=True)
    print(json.dumps(out, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
