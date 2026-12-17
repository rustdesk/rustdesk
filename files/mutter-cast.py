#!/usr/bin/env python3
# mutter-cast.py <connector> <out.png>: one frame of Mutter's own ScreenCast of a monitor.
import sys, dbus, gi
from dbus.mainloop.glib import DBusGMainLoop
gi.require_version('Gst', '1.0')
from gi.repository import GLib, Gst
DBusGMainLoop(set_as_default=True); Gst.init(None)
bus = dbus.SessionBus()
N = 'org.gnome.Mutter.ScreenCast'
sc = dbus.Interface(bus.get_object(N, '/org/gnome/Mutter/ScreenCast'), N)
sp = sc.CreateSession({})
sess = dbus.Interface(bus.get_object(N, sp), N + '.Session')
stp = sess.RecordMonitor(sys.argv[1], {'cursor-mode': dbus.UInt32(1)})
st = bus.get_object(N, stp)
loop = GLib.MainLoop()
res = {'r': 'timeout'}
def added(node):
    p = Gst.parse_launch(f'pipewiresrc path={node} always-copy=true ! videoconvert ! pngenc snapshot=true ! filesink location={sys.argv[2]}')
    p.set_state(Gst.State.PLAYING)
    m = p.get_bus().timed_pop_filtered(15 * Gst.SECOND, Gst.MessageType.EOS | Gst.MessageType.ERROR)
    res['r'] = str(m.type) if m else 'timeout'
    if m and m.type == Gst.MessageType.ERROR:
        res['r'] += ' ' + str(m.parse_error())
    p.set_state(Gst.State.NULL)
    loop.quit()
st.connect_to_signal('PipeWireStreamAdded', added, dbus_interface=N + '.Stream')
sess.Start()
GLib.timeout_add_seconds(25, loop.quit)
loop.run()
sess.Stop()
print('CAST', res['r'])
