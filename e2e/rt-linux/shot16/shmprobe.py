"""shmprobe.py: on DISPLAY, repeat the X11 capturer's request (MIT-SHM GetImage, ZPixmap, whole root) into a
segment of width*height*bytes_per_pixel bytes (what libs/scrap/src/x11/capturer.rs allocates) and into one of
padded_row*height bytes, and print the X error (if any) and whether the segment received pixels."""
import ctypes

xcb = ctypes.CDLL("libxcb.so.1")
shm = ctypes.CDLL("libxcb-shm.so.0")
libc = ctypes.CDLL("libc.so.6", use_errno=True)


class Iter(ctypes.Structure):
    _fields_ = [("data", ctypes.c_void_p), ("rem", ctypes.c_int), ("index", ctypes.c_int)]


class Cookie(ctypes.Structure):
    _fields_ = [("sequence", ctypes.c_uint)]


class Err(ctypes.Structure):
    _fields_ = [("response_type", ctypes.c_uint8), ("error_code", ctypes.c_uint8), ("sequence", ctypes.c_uint16),
                ("resource_id", ctypes.c_uint32), ("minor_code", ctypes.c_uint16), ("major_code", ctypes.c_uint8)]


xcb.xcb_connect.restype = ctypes.c_void_p
xcb.xcb_get_setup.restype = ctypes.c_void_p
xcb.xcb_get_setup.argtypes = [ctypes.c_void_p]
xcb.xcb_setup_roots_iterator.restype = Iter
xcb.xcb_setup_roots_iterator.argtypes = [ctypes.c_void_p]
xcb.xcb_generate_id.argtypes = [ctypes.c_void_p]
xcb.xcb_generate_id.restype = ctypes.c_uint32
shm.xcb_shm_attach_checked.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint8]
shm.xcb_shm_attach_checked.restype = Cookie
xcb.xcb_request_check.argtypes = [ctypes.c_void_p, Cookie]
xcb.xcb_request_check.restype = ctypes.POINTER(Err)
shm.xcb_shm_get_image.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int16, ctypes.c_int16, ctypes.c_uint16,
                                  ctypes.c_uint16, ctypes.c_uint32, ctypes.c_uint8, ctypes.c_uint32, ctypes.c_uint32]
shm.xcb_shm_get_image.restype = Cookie
shm.xcb_shm_get_image_reply.argtypes = [ctypes.c_void_p, Cookie, ctypes.POINTER(ctypes.POINTER(Err))]
shm.xcb_shm_get_image_reply.restype = ctypes.c_void_p
libc.shmget.restype = ctypes.c_int
libc.shmat.restype = ctypes.c_void_p
libc.shmat.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_int]

conn = xcb.xcb_connect(None, None)
it = xcb.xcb_setup_roots_iterator(xcb.xcb_get_setup(conn))
scr = ctypes.cast(it.data, ctypes.POINTER(ctypes.c_uint8 * 40)).contents
root = int.from_bytes(bytes(scr[0:4]), "little")
w = int.from_bytes(bytes(scr[20:22]), "little")
h = int.from_bytes(bytes(scr[22:24]), "little")
depth = scr[38]
bpp = 2 if depth == 16 else 4
padded = (w * bpp + 3) // 4 * 4
for label, size in (("capturer size w*h*bpp", w * h * bpp), ("padded_row*h", padded * h)):
    shmid = libc.shmget(0, size, 0o1000 | 0o777)
    addr = libc.shmat(shmid, None, 0)
    seg = xcb.xcb_generate_id(conn)
    a = xcb.xcb_request_check(conn, shm.xcb_shm_attach_checked(conn, seg, shmid, 0))
    e = ctypes.POINTER(Err)()
    r = shm.xcb_shm_get_image_reply(conn, shm.xcb_shm_get_image(conn, root, 0, 0, w, h, 0xFFFFFFFF, 2, seg, 0),
                                    ctypes.byref(e))
    buf = ctypes.string_at(addr, size)
    print(f"{w}x{h} depth {depth}, {label} = {size} B: attach_error={a.contents.error_code if a else None} "
          f"reply={'yes' if r else 'none'} x_error={e.contents.error_code if e else None} "
          f"(10 = BadAccess) nonzero_bytes={sum(1 for b in buf if b)}")
    libc.shmctl(shmid, 0, None)
