#!/usr/bin/env python3
# Another program writes identity ramps with DisplayConfig.SetCrtcGamma on every active CRTC.
import dbus
dc = dbus.Interface(dbus.SessionBus().get_object('org.gnome.Mutter.DisplayConfig', '/org/gnome/Mutter/DisplayConfig'), 'org.gnome.Mutter.DisplayConfig')
serial, crtcs = dc.GetResources()[:2]
for c in crtcs:
    if c[6] < 0:
        continue
    n = len(dc.GetCrtcGamma(serial, c[0])[0])
    ramp = dbus.Array([dbus.UInt16(i * 65535 // (n - 1)) for i in range(n)], signature='q')
    dc.SetCrtcGamma(serial, c[0], ramp, ramp, ramp)
    print('identity written on CRTC', int(c[0]), 'size', n)
