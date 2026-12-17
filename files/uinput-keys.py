#!/usr/bin/env python3
# uinput-keys.py <seconds>: a power button array (power, sleep) and a laptop hotkey device that also
# carries a power key (as "Intel HID events" does), kept for <seconds>.
import sys, time
from evdev import UInput, ecodes as e
a = UInput({e.EV_KEY: [e.KEY_POWER, e.KEY_SLEEP]}, name='E2E Power Array')
b = UInput({e.EV_KEY: [e.KEY_POWER, e.KEY_HOME, e.KEY_VOLUMEUP, e.KEY_SWITCHVIDEOMODE]}, name='E2E Hotkeys')
print('created', a.device.path, b.device.path, flush=True)
time.sleep(float(sys.argv[1]))
