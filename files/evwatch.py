#!/usr/bin/env python3
# Print every key/pointer event each input device delivers to an ordinary (non-grabbing) reader.
import select, evdev
from evdev import ecodes as e
devs = {}
def scan():
    for p in evdev.list_devices():
        if p not in devs:
            try:
                d = evdev.InputDevice(p); devs[p] = d; print('ADD', p, repr(d.name), flush=True)
            except OSError:
                pass
scan()
while True:
    r, _, _ = select.select([d.fd for d in devs.values()], [], [], 0.5)
    for p, d in list(devs.items()):
        if d.fd not in r:
            continue
        try:
            for ev in d.read():
                if ev.type in (e.EV_KEY, e.EV_REL, e.EV_ABS):
                    print('EV', repr(d.name), ev.type, ev.code, ev.value, flush=True)
        except BlockingIOError:
            pass
        except OSError:
            print('DEL', p, flush=True); d.close(); del devs[p]
    scan()
