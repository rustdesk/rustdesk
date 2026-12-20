# Minimal RFB 3.8 client: asks QEMU to resize (w h > 0) or disable (0 0) the head the VNC server is
# bound to, through SetDesktopSize (msg 251), which QEMU forwards to virtio-gpu as UI info.
import socket, struct, sys, time
w, h, port = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
s = socket.create_connection(('127.0.0.1', port), timeout=10)
def recvn(n):
    b = b''
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c:
            raise EOFError('closed')
        b += c
    return b
recvn(12)
s.sendall(b'RFB 003.008\n')
n = recvn(1)[0]
if n == 0:
    raise SystemExit('refused')
types = recvn(n)
if 1 not in types:
    raise SystemExit('no None security: %r' % types)
s.sendall(b'\x01')
if struct.unpack('>I', recvn(4))[0] != 0:
    raise SystemExit('security failed')
s.sendall(b'\x01')
fbw, fbh = struct.unpack('>HH', recvn(4))
recvn(16)
recvn(struct.unpack('>I', recvn(4))[0])
encs = [0, -308, -223]
s.sendall(struct.pack('>BBH', 2, 0, len(encs)) + b''.join(struct.pack('>i', e) for e in encs))
s.sendall(struct.pack('>BBHHBB', 251, 0, w, h, 1, 0) + struct.pack('>IHHHHI', 0, 0, 0, w, h, 0))
time.sleep(1.5)
s.close()
print('vncsize: head fb was %dx%d, sent %dx%d' % (fbw, fbh, w, h))
