#!/bin/bash
# host.sh <label> <colour> <id>: X11 host on Xvfb :99 (depth $DEPTH, default 24) whose whole screen is <colour>
# with <label>, then rustdesk --server.
export DISPLAY=:99 HOME=/home/ubuntu
L=$1; C=$2; ID=$3; PW=$(cat /work/pw)
Xvfb :99 -screen 0 1280x800x${DEPTH:-24} >/work/xvfb.log 2>&1 &
sleep 2
eval "$(dbus-launch --sh-syntax)"
convert -size 1280x800 xc:$C -gravity center -fill white -pointsize 260 -annotate 0 "$L" /tmp/bg.png
setsid openbox >/work/openbox.log 2>&1 </dev/null &
sleep 1
display -window root /tmp/bg.png
mkdir -p ~/.config/rustdesk
printf "id = '%s'\npassword = '%s'\n" "$ID" "$PW" > ~/.config/rustdesk/RustDesk.toml
printf "[options]\ndirect-server = 'Y'\ncustom-rendezvous-server = '127.0.0.1'\nenable-lan-discovery = 'N'\n" > ~/.config/rustdesk/RustDesk2.toml
setsid /usr/share/rustdesk/rustdesk --server >/work/server.log 2>&1 </dev/null &
sleep 3
echo "host $L started (depth ${DEPTH:-24}): $(pgrep -a -x rustdesk | head -3 | tr '\n' ';') xdpyinfo-depth=$(xdpyinfo | awk '/depth of root window/{print $5}')"
