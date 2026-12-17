#!/usr/bin/env python3
# portal-cast.py <out.png>: one frame of an xdg-desktop-portal ScreenCast monitor stream.
import os, sys, dbus, gi
from dbus.mainloop.glib import DBusGMainLoop
gi.require_version('Gst', '1.0')
from gi.repository import GLib, Gst
DBusGMainLoop(set_as_default=True); Gst.init(None)
bus = dbus.SessionBus()
sender = bus.get_unique_name()[1:].replace('.', '_')
obj = bus.get_object('org.freedesktop.portal.Desktop', '/org/freedesktop/portal/desktop')
sc = dbus.Interface(obj, 'org.freedesktop.portal.ScreenCast')
loop = GLib.MainLoop()
n = [0]
def call(method, *args, opts):
    n[0] += 1
    tok = f'privexp{os.getpid()}_{n[0]}'
    path = f'/org/freedesktop/portal/desktop/request/{sender}/{tok}'
    out = {}
    def resp(code, results):
        out['code'] = int(code); out['res'] = results; loop.quit()
    bus.add_signal_receiver(resp, 'Response', 'org.freedesktop.portal.Request', path=path)
    opts['handle_token'] = tok
    getattr(sc, method)(*args, opts)
    GLib.timeout_add_seconds(60, loop.quit)
    loop.run()
    print('PORTAL', method, out.get('code'), flush=True)
    return out.get('res', {})
s = call('CreateSession', opts={'session_handle_token': f'privexps{os.getpid()}'})['session_handle']
call('SelectSources', s, opts={'types': dbus.UInt32(1), 'multiple': False, 'persist_mode': dbus.UInt32(0)})
res = call('Start', s, '', opts={})
streams = res.get('streams', [])
print('STREAMS', [(int(a), dict(b)) for a, b in streams], flush=True)
if not streams:
    sys.exit(1)
fd = sc.OpenPipeWireRemote(s, {}).take()
secs = int(sys.argv[2]) if len(sys.argv) > 2 else 0
node = int(streams[0][0])
if secs:
    # one frame every 2 s for secs seconds: sys.argv[1] is a pattern like /tmp/pc-%03d.png
    p = Gst.parse_launch(f'pipewiresrc fd={fd} path={node} always-copy=true ! videoconvert ! videorate ! video/x-raw,framerate=1/2 ! pngenc ! multifilesink location={sys.argv[1]}')
    p.set_state(Gst.State.PLAYING)
    m = p.get_bus().timed_pop_filtered(secs * Gst.SECOND, Gst.MessageType.EOS | Gst.MessageType.ERROR)
    print('CAST', m.type if m else 'ran', m.parse_error() if m and m.type == Gst.MessageType.ERROR else '', flush=True)
else:
    p = Gst.parse_launch(f'pipewiresrc fd={fd} path={node} always-copy=true ! videoconvert ! pngenc snapshot=true ! filesink location={sys.argv[1]}')
    p.set_state(Gst.State.PLAYING)
    m = p.get_bus().timed_pop_filtered(20 * Gst.SECOND, Gst.MessageType.EOS | Gst.MessageType.ERROR)
    print('CAST', m.type if m else 'timeout', m.parse_error() if m and m.type == Gst.MessageType.ERROR else '', flush=True)
p.set_state(Gst.State.NULL)
