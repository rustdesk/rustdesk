"""Does arboard decode a CF_DIBV5 with a colour table from the right offset?

An app places a well-formed indexed (8, 4 or 1 bpp) or palette-carrying 24-bpp DIB, as CF_DIB
(Windows synthesizes CF_DIBV5) or as CF_DIBV5 itself. For each tree, get_formats([ImageRgba])
is compared with the image the app placed. Two decodings of the CF_DIBV5 on the clipboard are
compared too: pixels after the colour table (the documented layout) and pixels right after the
header (where arboard master starts).

  python palette_probe.py master=<dib_probe.exe> pr20=<...> ...
"""
import os
import struct
import subprocess
import sys

import numpy as np

import exp

TREES = dict(a.split("=", 1) for a in sys.argv[1:])
SRGB = 0x73524742
LCS_GM_IMAGES = 4


def info_header(w, h, bpp, clr_used, size_image):
    return struct.pack("<IiiHHIIiiII", 40, w, h, 1, bpp, 0, size_image, 0, 0, clr_used, 0)


def v5_header(w, h, bpp, clr_used, size_image):
    b = bytearray(struct.pack("<IiiHHIIiiII", 124, w, h, 1, bpp, 0, size_image, 0, 0, clr_used, 0))
    b += struct.pack("<IIIII", 0, 0, 0, 0, SRGB)
    b += bytes(36 + 12)
    b += struct.pack("<IIII", LCS_GM_IMAGES, 0, 0, 0)
    assert len(b) == 124
    return bytes(b)


def stride_of(w, bpp):
    return (w * bpp + 31) // 32 * 4


def pack_rows(idx, bpp):
    """idx: top-down (h, w) indices, or (h, w, 3) RGB for 24 bpp. Returns bottom-up rows."""
    h, w = idx.shape[:2]
    stride = stride_of(w, bpp)
    out = bytearray()
    for row in idx[::-1]:
        if bpp == 24:
            b = row[:, ::-1].astype(np.uint8).tobytes()
        elif bpp == 8:
            b = row.astype(np.uint8).tobytes()
        elif bpp == 4:
            r = row.astype(np.uint8)
            if w % 2:
                r = np.append(r, 0)
            b = ((r[0::2] << 4) | r[1::2]).astype(np.uint8).tobytes()
        elif bpp == 1:
            b = np.packbits(row.astype(np.uint8)).tobytes()
        else:
            raise ValueError(bpp)
        out += b + bytes(stride - len(b))
    return bytes(out)


def unpack_rows(data, w, h, bpp):
    """Bottom-up rows -> top-down (h, w) indices, or (h, w, 3) RGB for 24 bpp."""
    stride = stride_of(w, bpp)
    rows = []
    for y in range(h):
        row = np.frombuffer(data, np.uint8, count=stride, offset=y * stride)
        if bpp == 24:
            rows.append(row[: w * 3].reshape(w, 3)[:, ::-1])
        elif bpp == 8:
            rows.append(row[:w])
        elif bpp == 4:
            rows.append(np.stack([row >> 4, row & 15], axis=1).reshape(-1)[:w])
        elif bpp == 1:
            rows.append(np.unpackbits(row)[:w])
    return np.array(rows[::-1])


def make_case(w, h, bpp, clr_used, seed):
    rng = np.random.default_rng(seed)
    n = clr_used or (1 << bpp if bpp <= 8 else 0)
    palette = rng.choice(1 << 24, size=n, replace=False) if n else np.zeros(0, np.int64)
    pal_rgb = np.stack([(palette >> 16) & 255, (palette >> 8) & 255, palette & 255], axis=1).astype(np.uint8)
    table = b"".join(struct.pack("<BBBB", b, g, r, 0) for r, g, b in pal_rgb)
    if bpp <= 8:
        idx = rng.integers(0, n, size=(h, w))
        expected = pal_rgb[idx]
        bits = pack_rows(idx, bpp)
    else:
        expected = rng.integers(0, 256, size=(h, w, 3)).astype(np.uint8)
        bits = pack_rows(expected, bpp)
    return table, bits, expected


def decode_v5(data, start_after_table):
    hsize, w, h, _, bpp, comp, _, _, _, clr_used, _ = struct.unpack_from("<IiiHHIIiiII", data)
    if comp != 0 or bpp not in (1, 4, 8, 24):
        return None
    n = clr_used or (1 << bpp if bpp <= 8 else 0)
    pal = np.frombuffer(data, np.uint8, count=4 * n, offset=hsize).reshape(n, 4)[:, 2::-1] if n else None
    start = hsize + 4 * n if start_after_table else hsize
    need = stride_of(abs(w), bpp) * abs(h)
    if start + need > len(data):
        return None
    px = unpack_rows(data[start:start + need], abs(w), abs(h), bpp)
    if bpp <= 8:
        px = pal[np.minimum(px, n - 1)]
    return px if h > 0 else px[::-1]


def describe(data):
    if data is None:
        return "absent"
    hsize, w, h, _, bpp, comp, simg, _, _, clr_used, _ = struct.unpack_from("<IiiHHIIiiII", data)
    n = clr_used or (1 << bpp if bpp <= 8 else 0)
    layout = hsize + 4 * n + stride_of(abs(w), bpp) * abs(h)
    masks = ""
    if hsize >= 108:
        masks = " masks(r,g,b,a)=" + ",".join(f"{m:08x}" for m in struct.unpack_from("<IIII", data, 40))
    return (f"hdr={hsize} {w}x{h} {bpp}bpp comp={comp} clrused={clr_used} sizeimage={simg} "
            f"global={len(data)} header+table+pixels={layout}{masks}")


def pillow_dib():
    from PIL import ImageGrab
    try:
        img = ImageGrab.grabclipboard()
    except Exception as e:  # noqa: BLE001
        return None, f"pillow error {e!r}"
    if img is None or isinstance(img, list):
        return None, "pillow got no image"
    return np.asarray(img.convert("RGB")), f"pillow mode {img.mode}"


def read_with(exe):
    if os.path.exists(exp.OUT):
        os.remove(exp.OUT)
    out = subprocess.run([exe, exp.OUT], capture_output=True, text=True, timeout=120).stdout.strip()
    if not os.path.exists(exp.OUT):
        return None, out
    with open(exp.OUT, "rb") as f:
        b = f.read()
    if b[:4] == b"RGBA":
        alpha = np.frombuffer(b, np.uint8, offset=12)[3::4]
        out += f" alpha={alpha.min()}..{alpha.max()}"
    return exp.read_out(), out


CASES = [
    # name, format the app places, width, height, bpp, bV5ClrUsed / biClrUsed
    ("dib8", exp.CF_DIB, 64, 32, 8, 0),
    ("dib8-odd", exp.CF_DIB, 37, 13, 8, 0),
    ("dib8-clrused20", exp.CF_DIB, 64, 32, 8, 20),
    ("dib4", exp.CF_DIB, 64, 32, 4, 0),
    ("dib1", exp.CF_DIB, 64, 32, 1, 0),
    ("dib24-table16", exp.CF_DIB, 64, 32, 24, 16),
    ("dib24", exp.CF_DIB, 64, 32, 24, 0),
    ("v5-8", exp.CF_DIBV5, 64, 32, 8, 0),
    ("v5-4", exp.CF_DIBV5, 64, 32, 4, 0),
    ("v5-24-table16", exp.CF_DIBV5, 64, 32, 24, 16),
]


def place(fmt, w, h, bpp, clr_used, table, bits):
    hdr = (info_header if fmt == exp.CF_DIB else v5_header)(w, h, bpp, clr_used, len(bits))
    assert exp.place_global(fmt, hdr + table + bits)


def case(name):
    """The placer and the expected image of the named case in CASES."""
    i = [c[0] for c in CASES].index(name)
    _, fmt, w, h, bpp, clr_used = CASES[i]
    table, bits, expected = make_case(w, h, bpp, clr_used, 100 + i)
    return (lambda: place(fmt, w, h, bpp, clr_used, table, bits)), expected


WPF_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "wpf_set.ps1")


def wpf_case(w=64, h=32, seed=200):
    """A WPF app copying an 8-bit indexed BitmapSource with Clipboard.SetImage."""
    rng = np.random.default_rng(seed)
    palette = rng.choice(1 << 24, size=256, replace=False)
    pal_rgb = np.stack([(palette >> 16) & 255, (palette >> 8) & 255, palette & 255], axis=1).astype(np.uint8)
    idx = rng.integers(0, 256, size=(h, w)).astype(np.uint8)
    path = os.path.join(os.path.dirname(exp.OUT), "wpf.bin")
    with open(path, "wb") as f:
        f.write(pal_rgb.tobytes() + idx.tobytes())

    def placer():
        r = subprocess.run(["powershell.exe", "-NoProfile", "-STA", "-File", WPF_SCRIPT, "-Data", path,
                            "-W", str(w), "-H", str(h)], capture_output=True, text=True, timeout=120)
        out = (r.stdout + r.stderr).strip().replace("\n", " | ")
        assert "SetImage done" in out, out
    return placer, pal_rgb[idx]


def report_wpf():
    placer, expected = wpf_case()
    placer()
    print(f"wpf8: formats after place: {', '.join(exp.formats())}", flush=True)
    dib, _ = exp.raw(exp.CF_DIB)
    print(f"wpf8: CF_DIB written by WPF: {describe(dib)}", flush=True)
    for tree, exe in TREES.items():
        placer()
        got, log = read_with(exe)
        print(f"wpf8 {tree}: arboard {exp.compare(got, expected)} | {log}", flush=True)
    v5, _ = exp.raw(exp.CF_DIBV5)
    print(f"wpf8: CF_DIBV5 on the clipboard: {describe(v5)}", flush=True)
    placer()
    img, log = pillow_dib()
    print(f"wpf8: Pillow (CF_DIB): {exp.compare(img, expected)} | {log}", flush=True)


def bitfields_table_case(w=64, h=32, seed=300, table_repeats_masks=True):
    """A 32-bit BI_BITFIELDS CF_DIBV5 with the standard RGB masks and a 3-entry colour table, either
    red, green and blue (whose bytes equal the masks) or three other colours. Pixels follow the
    table."""
    rng = np.random.default_rng(seed)
    expected = rng.integers(0, 256, size=(h, w, 3)).astype(np.uint8)
    bits = b"".join(np.concatenate([row[:, ::-1], np.zeros((w, 1), np.uint8)], axis=1).tobytes()
                    for row in expected[::-1])
    hdr = bytearray(struct.pack("<IiiHHIIiiII", 124, w, h, 1, 32, 3, len(bits), 0, 0, 3, 0))
    hdr += struct.pack("<IIIII", 0x00FF0000, 0x0000FF00, 0x000000FF, 0, SRGB)
    hdr += bytes(36 + 12)
    hdr += struct.pack("<IIII", LCS_GM_IMAGES, 0, 0, 0)
    table = struct.pack("<III", 0x00FF0000, 0x0000FF00, 0x000000FF) if table_repeats_masks else \
        struct.pack("<III", 0x00123456, 0x00654321, 0x00ABCDEF)
    data = bytes(hdr) + table + bits

    def placer():
        assert exp.place_global(exp.CF_DIBV5, data)
    return placer, expected


def report_bitfields_table():
    for name, repeats in (("bitfields-table3", True), ("bitfields-table3-other", False)):
        placer, expected = bitfields_table_case(table_repeats_masks=repeats)
        placer()
        v5, _ = exp.raw(exp.CF_DIBV5)
        print(f"{name}: CF_DIBV5 on the clipboard: {describe(v5)}", flush=True)
        placer()
        windows = exp.ref_bitmap()
        print(f"{name}: Windows CF_BITMAP via GetDIBits: {exp.compare(windows, expected)}", flush=True)
        for tree, exe in TREES.items():
            placer()
            got, log = read_with(exe)
            print(f"{name} {tree}: arboard {exp.compare(got, expected)} | vs Windows CF_BITMAP: "
                  f"{exp.compare(got, windows)} | {log}", flush=True)


def main():
    for i, (name, fmt, w, h, bpp, clr_used) in enumerate(CASES):
        table, bits, expected = make_case(w, h, bpp, clr_used, 100 + i)
        place(fmt, w, h, bpp, clr_used, table, bits)
        print(f"{name}: formats after place: {', '.join(exp.formats())}", flush=True)
        for tree, exe in TREES.items():
            place(fmt, w, h, bpp, clr_used, table, bits)
            got, log = read_with(exe)
            print(f"{name} {tree}: arboard {exp.compare(got, expected)} | {log}", flush=True)
        v5, _ = exp.raw(exp.CF_DIBV5)
        print(f"{name}: CF_DIBV5 on the clipboard: {describe(v5)}", flush=True)
        if v5 is not None:
            print(f"{name}: CF_DIBV5 decoded after the table: {exp.compare(decode_v5(v5, True), expected)} | "
                  f"decoded right after the header: {exp.compare(decode_v5(v5, False), expected)}", flush=True)
        place(fmt, w, h, bpp, clr_used, table, bits)
        print(f"{name}: Windows CF_BITMAP via GetDIBits: {exp.compare(exp.ref_bitmap(), expected)}", flush=True)
        place(fmt, w, h, bpp, clr_used, table, bits)
        img, log = pillow_dib()
        print(f"{name}: Pillow (CF_DIB): {exp.compare(img, expected)} | {log}", flush=True)
        # Is arboard's output the right-after-header decoding?
        if v5 is not None:
            place(fmt, w, h, bpp, clr_used, table, bits)
            wrong = decode_v5(v5, False)
            for tree, exe in TREES.items():
                place(fmt, w, h, bpp, clr_used, table, bits)
                got, _ = read_with(exe)
                print(f"{name} {tree}: arboard vs right-after-header decoding: {exp.compare(got, wrong)}", flush=True)
    report_wpf()
    report_bitfields_table()


if __name__ == "__main__":
    main()
