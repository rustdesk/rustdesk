"""Win32 display helpers for the PR #17558 e2e: list displays and modes, change a mode, read and set the scale.

usage: disp.py state | set-mode <WxH> | set-scale <percent>
Run from the job (session 2, the session RustDesk's --server runs in).
"""
import ctypes
import json
import sys
from ctypes import wintypes as wt

user32 = ctypes.WinDLL("user32", use_last_error=True)
shcore = ctypes.WinDLL("shcore")
# Per-monitor v2, the same awareness RustDesk's Flutter manifest declares.
user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))

AMYUNI = "USB Mobile Monitor Virtual Display"
ATTACHED, PRIMARY, MIRRORING = 0x1, 0x4, 0x8
ENUM_CURRENT = 0xFFFFFFFF
DM_PELSWIDTH, DM_PELSHEIGHT = 0x80000, 0x100000
CDS_UPDATEREGISTRY = 0x1
SCALES = [100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500]


class DISPLAY_DEVICEW(ctypes.Structure):
    _fields_ = [("cb", wt.DWORD), ("DeviceName", wt.WCHAR * 32), ("DeviceString", wt.WCHAR * 128),
                ("StateFlags", wt.DWORD), ("DeviceID", wt.WCHAR * 128), ("DeviceKey", wt.WCHAR * 128)]


class DEVMODEW(ctypes.Structure):
    _fields_ = [
        ("dmDeviceName", wt.WCHAR * 32), ("dmSpecVersion", wt.WORD), ("dmDriverVersion", wt.WORD),
        ("dmSize", wt.WORD), ("dmDriverExtra", wt.WORD), ("dmFields", wt.DWORD),
        ("dmPositionX", wt.LONG), ("dmPositionY", wt.LONG), ("dmDisplayOrientation", wt.DWORD),
        ("dmDisplayFixedOutput", wt.DWORD), ("dmColor", ctypes.c_short), ("dmDuplex", ctypes.c_short),
        ("dmYResolution", ctypes.c_short), ("dmTTOption", ctypes.c_short), ("dmCollate", ctypes.c_short),
        ("dmFormName", wt.WCHAR * 32), ("dmLogPixels", wt.WORD), ("dmBitsPerPel", wt.DWORD),
        ("dmPelsWidth", wt.DWORD), ("dmPelsHeight", wt.DWORD), ("dmDisplayFlags", wt.DWORD),
        ("dmDisplayFrequency", wt.DWORD), ("dmICMMethod", wt.DWORD), ("dmICMIntent", wt.DWORD),
        ("dmMediaType", wt.DWORD), ("dmDitherType", wt.DWORD), ("dmReserved1", wt.DWORD),
        ("dmReserved2", wt.DWORD), ("dmPanningWidth", wt.DWORD), ("dmPanningHeight", wt.DWORD)]


assert ctypes.sizeof(DEVMODEW) == 220, ctypes.sizeof(DEVMODEW)


class LUID(ctypes.Structure):
    _fields_ = [("LowPart", wt.DWORD), ("HighPart", wt.LONG)]


class HEADER(ctypes.Structure):
    _fields_ = [("type", ctypes.c_int), ("size", wt.UINT), ("adapterId", LUID), ("id", wt.UINT)]


class SOURCE_NAME(ctypes.Structure):
    _fields_ = [("header", HEADER), ("viewGdiDeviceName", wt.WCHAR * 32)]


class DPI_GET(ctypes.Structure):
    _fields_ = [("header", HEADER), ("minScaleRel", ctypes.c_int), ("curScaleRel", ctypes.c_int),
                ("maxScaleRel", ctypes.c_int)]


class DPI_SET(ctypes.Structure):
    _fields_ = [("header", HEADER), ("scaleRel", ctypes.c_int)]


user32.MonitorFromPoint.argtypes = [wt.POINT, wt.DWORD]
user32.MonitorFromPoint.restype = ctypes.c_void_p
shcore.GetDpiForMonitor.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.POINTER(wt.UINT), ctypes.POINTER(wt.UINT)]


def _devmode(name, mode):
    dm = DEVMODEW()
    dm.dmSize = ctypes.sizeof(DEVMODEW)
    if not user32.EnumDisplaySettingsExW(name, mode, ctypes.byref(dm), 0):
        return None
    return dm


def devices():
    out, i = [], 0
    while True:
        dd = DISPLAY_DEVICEW()
        dd.cb = ctypes.sizeof(dd)
        if not user32.EnumDisplayDevicesW(None, i, ctypes.byref(dd), 0):
            return out
        i += 1
        if dd.StateFlags & MIRRORING:
            continue
        d = {"name": dd.DeviceName, "string": dd.DeviceString, "active": bool(dd.StateFlags & ATTACHED),
             "primary": bool(dd.StateFlags & PRIMARY), "amyuni": dd.DeviceString.startswith(AMYUNI)}
        dm = _devmode(dd.DeviceName, ENUM_CURRENT) if d["active"] else None
        if dm:
            d.update(mode=f"{dm.dmPelsWidth}x{dm.dmPelsHeight}", pos=[dm.dmPositionX, dm.dmPositionY],
                     dpi=monitor_dpi(dm.dmPositionX, dm.dmPositionY))
        if d["active"] or d["amyuni"]:
            out.append(d)


def modes(name):
    seen, i = [], 0
    while True:
        dm = _devmode(name, i)
        if dm is None:
            return seen
        i += 1
        m = f"{dm.dmPelsWidth}x{dm.dmPelsHeight}"
        if m not in seen:
            seen.append(m)


def monitor_dpi(x, y):
    mon = user32.MonitorFromPoint(wt.POINT(x, y), 0)
    if not mon:
        return None
    dx, dy = wt.UINT(), wt.UINT()
    if shcore.GetDpiForMonitor(mon, 0, ctypes.byref(dx), ctypes.byref(dy)) != 0:
        return None
    return dx.value


def primary():
    return next((d for d in devices() if d["primary"]), None)


def set_mode(name, w, h):
    dm = DEVMODEW()
    dm.dmSize = ctypes.sizeof(DEVMODEW)
    dm.dmPelsWidth, dm.dmPelsHeight = w, h
    dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT
    return user32.ChangeDisplaySettingsExW(name, ctypes.byref(dm), None, CDS_UPDATEREGISTRY, None)


def _source(gdi_name):
    np_, nm = wt.UINT(), wt.UINT()
    if user32.GetDisplayConfigBufferSizes(2, ctypes.byref(np_), ctypes.byref(nm)):
        raise OSError("GetDisplayConfigBufferSizes")
    paths = (ctypes.c_ubyte * (72 * np_.value))()
    modes_ = (ctypes.c_ubyte * (64 * nm.value))()
    if user32.QueryDisplayConfig(2, ctypes.byref(np_), paths, ctypes.byref(nm), modes_, None):
        raise OSError("QueryDisplayConfig")
    for i in range(np_.value):
        luid = LUID.from_buffer_copy(bytes(paths[i * 72:i * 72 + 8]))
        sid = wt.UINT.from_buffer_copy(bytes(paths[i * 72 + 8:i * 72 + 12])).value
        sn = SOURCE_NAME()
        sn.header = HEADER(1, ctypes.sizeof(SOURCE_NAME), luid, sid)
        if user32.DisplayConfigGetDeviceInfo(ctypes.byref(sn)) == 0 and sn.viewGdiDeviceName == gdi_name:
            return luid, sid
    raise OSError(f"no display config source for {gdi_name}")


def get_scale(gdi_name):
    luid, sid = _source(gdi_name)
    g = DPI_GET()
    g.header = HEADER(-3, ctypes.sizeof(DPI_GET), luid, sid)
    if user32.DisplayConfigGetDeviceInfo(ctypes.byref(g)):
        raise OSError("get dpi scale")
    rec = -g.minScaleRel
    return {"current": SCALES[rec + g.curScaleRel], "recommended": SCALES[rec],
            "max": SCALES[min(rec + g.maxScaleRel, len(SCALES) - 1)]}


def set_scale(gdi_name, percent):
    """Undocumented DISPLAYCONFIG_DEVICE_INFO_SET_DPI_SCALE, the call the Settings app makes. Test-only."""
    luid, sid = _source(gdi_name)
    g = DPI_GET()
    g.header = HEADER(-3, ctypes.sizeof(DPI_GET), luid, sid)
    if user32.DisplayConfigGetDeviceInfo(ctypes.byref(g)):
        raise OSError("get dpi scale")
    s = DPI_SET()
    s.header = HEADER(-4, ctypes.sizeof(DPI_SET), luid, sid)
    s.scaleRel = SCALES.index(percent) + g.minScaleRel
    return user32.DisplayConfigSetDeviceInfo(ctypes.byref(s))


def state():
    devs = devices()
    for d in devs:
        if d.get("mode"):
            d["modes"] = modes(d["name"])
            if d["primary"] and not d["amyuni"]:
                try:
                    d["scale"] = get_scale(d["name"])
                except OSError as e:
                    d["scale"] = str(e)
    return devs


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "state":
        print(json.dumps(state()))
    elif cmd == "set-mode":
        w, h = map(int, sys.argv[2].split("x"))
        p = primary()
        print(json.dumps({"set_mode": sys.argv[2], "rc": set_mode(p["name"], w, h), "now": primary()}))
    elif cmd == "set-scale":
        p = primary()
        print(json.dumps({"set_scale": int(sys.argv[2]), "rc": set_scale(p["name"], int(sys.argv[2])),
                          "now": primary()}))
