"""L3: log in to the session user's --server and print the displays it captures."""
import json
import sys
import time

sys.path.insert(0, "/h")
from rdproto import Conn, login  # noqa: E402

c = Conn()
lr = login(c, "Linux")
if lr.WhichOneof("union") == "error":
    print("login error:", lr.error)
    sys.exit(1)
pi = lr.peer_info
print(json.dumps({"displays": [{"name": d.name, "x": d.x, "y": d.y, "w": d.width, "h": d.height}
                               for d in pi.displays], "current": pi.current_display}))
t = time.time()
while time.time() - t < 15 and c.counts.get("video_frame", 0) == 0:
    time.sleep(0.2)
print("video frames received:", c.counts.get("video_frame", 0))
