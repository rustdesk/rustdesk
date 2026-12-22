#!/bin/bash
# host.sh <label>: as uid 1000 on the Xorg :99 started by xorg.sh: draw the test pattern on the root window,
# take a reference dump of the frame buffer (xwd), then start rustdesk --server (direct IP, no rendezvous).
export DISPLAY=:99 HOME=/home/ubuntu
L=$1; PW=$(cat /work/pw)
eval "$(dbus-launch --sh-syntax)"
read -r W H < <(xdpyinfo | awk '/dimensions:/{split($2,a,"x"); print a[1], a[2]}')
python3 /work/pattern.py "$W" "$H" "$L" /tmp/pattern.png
setsid openbox >/work/openbox.log 2>&1 </dev/null &
sleep 1
display -window root /tmp/pattern.png
mkdir -p ~/.config/rustdesk
printf "id = '%s'\npassword = '%s'\n" 700002721 "$PW" > ~/.config/rustdesk/RustDesk.toml
printf "[options]\ndirect-server = 'Y'\ncustom-rendezvous-server = '127.0.0.1'\nenable-lan-discovery = 'N'\n" > ~/.config/rustdesk/RustDesk2.toml
setsid /usr/share/rustdesk/rustdesk --server >>/work/server.log 2>&1 </dev/null &
sleep 3
echo "host $L: $(xdpyinfo | grep -E 'dimensions|depth of root' | tr -s ' ' | tr '\n' ';') vendor=$(xdpyinfo | awk -F': *' '/vendor string/{print $2}') $(xdpyinfo | awk -F': *' '/vendor release/{print "release " $2}'); server=$(pgrep -f -x '/usr/share/rustdesk/rustdesk --server' | wc -l)"
