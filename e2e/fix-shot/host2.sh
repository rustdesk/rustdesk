#!/bin/bash
# host2.sh <id>: X11 host with two RandR monitors on one Xvfb screen (2560x800):
# display 0 = left half, blue "HOST B"; display 1 = right half, green "B DISPLAY 2". Then rustdesk --server.
export DISPLAY=:99 HOME=/home/ubuntu
ID=$1; PW=$(cat /work/pw)
Xvfb :99 -screen 0 2560x800x24 +extension RANDR >/work/xvfb.log 2>&1 &
sleep 2
eval "$(dbus-launch --sh-syntax)"
convert -size 1280x800 xc:blue -gravity center -fill white -pointsize 260 -annotate 0 "HOST B" /tmp/l.png
convert -size 1280x800 xc:green -gravity center -fill white -pointsize 160 -annotate 0 "B DISPLAY 2" /tmp/r.png
convert /tmp/l.png /tmp/r.png +append /tmp/bg.png
setsid openbox >/work/openbox.log 2>&1 </dev/null &
sleep 1
display -window root /tmp/bg.png
# A small ticking clock on display 2: the X11 capturer sends frames only when the screen changes.
setsid xclock -digital -update 1 -geometry 220x30+1300+20 >/dev/null 2>&1 </dev/null &
xrandr --setmonitor B-0 1280/339x800/212+0+0 screen
xrandr --setmonitor B-1 1280/339x800/212+1280+0 none
xrandr --listmonitors | tee /work/monitors.txt
mkdir -p ~/.config/rustdesk
printf "id = '%s'\npassword = '%s'\n" "$ID" "$PW" > ~/.config/rustdesk/RustDesk.toml
printf "[options]\ndirect-server = 'Y'\ncustom-rendezvous-server = '127.0.0.1'\nenable-lan-discovery = 'N'\n" > ~/.config/rustdesk/RustDesk2.toml
setsid /usr/share/rustdesk/rustdesk --server >/work/server.log 2>&1 </dev/null &
sleep 3
echo "host B (2 monitors) started: $(pgrep -a -x rustdesk | head -3 | tr '\n' ';')"
