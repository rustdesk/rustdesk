#!/bin/bash
# Real discoverer: the Flutter UI as user ubuntu, opened on the Discovered tab (one scan per launch).
# Prints the saved LAN peers with identifying fields masked. Usage: l1-disc.sh <label>
set -u
LABEL=$1
U=ubuntu; HOMEU=/home/$U
pkill -x rustdesk 2>/dev/null; sleep 1
rm -rf $HOMEU/.config/rustdesk $HOMEU/.local/share/logs/RustDesk
mkdir -p $HOMEU/.config/rustdesk
printf "rendezvous_server = '127.0.0.1'\n\n[options]\ncustom-rendezvous-server = '127.0.0.1'\n" > $HOMEU/.config/rustdesk/RustDesk2.toml
printf "[ui_flutter]\npeer-tab-index = '2'\n" > $HOMEU/.config/rustdesk/RustDesk_local.toml
chown -R $U: $HOMEU/.config
pgrep -f "Xvfb :1 " >/dev/null || { sudo -u $U Xvfb :1 -screen 0 1280x800x24 -nolisten tcp >/tmp/xvfb1.log 2>&1 & sleep 1; }
sudo -u $U env HOME=$HOMEU DISPLAY=:1 LIBGL_ALWAYS_SOFTWARE=1 dbus-launch --exit-with-session /usr/bin/rustdesk >/tmp/ui-$LABEL.log 2>&1 &
for i in $(seq 1 40); do
  grep -rqs "discover ping done" $HOMEU/.local/share/logs/RustDesk/ /tmp/ui-$LABEL.log && break
  sleep 1
done
sleep 1
python3 - "$LABEL" <<'PY'
import glob, json, sys, tomllib
def mask(s):
    return s if len(s) <= 2 else f"{s[0]}{'*' * (len(s) - 2)}{s[-1]} (len {len(s)})"
def mask_mac(m):
    p = m.split(":")
    return ":".join([p[0]] + ["**"] * (len(p) - 2) + [p[-1]]) if len(p) > 2 else m
logs = "".join(open(f, errors="replace").read() for f in glob.glob("/home/ubuntu/.local/share/logs/RustDesk/**/*.log", recursive=True)
               + [f"/tmp/ui-{sys.argv[1]}.log"])
try:
    data = tomllib.load(open("/home/ubuntu/.config/rustdesk/RustDesk_lan_peers.toml", "rb"))
except OSError:
    data = {}
peers = [{"id": mask(p.get("id", "")), "username": mask(p.get("username", "")), "hostname": mask(p.get("hostname", "")),
          "platform": p.get("platform", ""), "ip_mac": {ip: mask_mac(mac) for ip, mac in p.get("ip_mac", {}).items()}}
         for p in data.get("peers", [])]
print(json.dumps({"case": sys.argv[1], "ping_sent": "discover ping sent" in logs,
                  "ping_done": "discover ping done" in logs, "saved_peers": peers}))
PY
pkill -x rustdesk 2>/dev/null; true
