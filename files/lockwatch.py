#!/usr/bin/env python3
# lockwatch.py <session id> <seconds>: when the vkms output leaves the black frame it shows now, and
# when logind reports the session locked. Prints both with timestamps from one clock.
import glob
import os
import subprocess
import sys
import threading
import time

sid, secs = sys.argv[1], float(sys.argv[2])
dri = [d for d in glob.glob("/sys/kernel/debug/dri/*")
       if os.path.exists(d + "/name") and "vkms" in open(d + "/name").read()][0]
crc = sorted(glob.glob(dri + "/crtc-*/crc"))[0]
with open(crc + "/control", "w") as f:
    f.write("auto")
end = time.time() + secs
state = {"locked": None}


def locked():
    while time.time() < end:
        v = subprocess.run(["loginctl", "show-session", sid, "-p", "LockedHint", "--value"],
                           capture_output=True, text=True).stdout.strip()
        if v != state["locked"]:
            print(f"{time.time():.3f} LockedHint={v}", flush=True)
            state["locked"] = v
        time.sleep(0.02)


threading.Thread(target=locked, daemon=True).start()
black = None
shown = False
try:
  with open(crc + "/data") as data:
      for line in data:
          parts = line.split()
          if len(parts) < 2:
              continue
          if black is None:
              black = parts[1]
              print(f"{time.time():.3f} first crc {black}", flush=True)
          elif parts[1] != black and not shown:
              shown = True
              print(f"{time.time():.3f} SHOWN crc {parts[1]} while LockedHint={state['locked']}", flush=True)
          if time.time() > end:
              break
except OSError as err:
    print(f"{time.time():.3f} crc read stopped: {err}", flush=True)
print(f"{time.time():.3f} end LockedHint={state['locked']} shown={shown}", flush=True)
