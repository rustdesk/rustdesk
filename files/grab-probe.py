#!/usr/bin/env python3
# grab-probe.py <name>...: whether another process holds an exclusive grab on each named device.
import sys, errno, evdev
for p in evdev.list_devices():
    d = evdev.InputDevice(p)
    if d.name in sys.argv[1:]:
        try:
            d.grab(); d.ungrab(); print('GRAB', repr(d.name), 'free', flush=True)
        except OSError as ex:
            print('GRAB', repr(d.name), 'held' if ex.errno == errno.EBUSY else ex, flush=True)
