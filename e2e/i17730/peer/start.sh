#!/bin/bash
export DISPLAY=:97 HOME=/home/ubuntu
Xvfb :97 -screen 0 1280x800x24 >/tmp/xvfb.log 2>&1 &
sleep 2
eval $(dbus-launch --sh-syntax)
mkdir -p ~/.config/openbox ~/.config/rustdesk
cp /peer/rc.xml ~/.config/openbox/rc.xml
cp /peer/RustDesk.toml /peer/RustDesk2.toml ~/.config/rustdesk/
openbox >/tmp/openbox.log 2>&1 &
sleep 1
xterm -geometry 100x30+50+50 -fa Monospace -fs 14 >/dev/null 2>&1 &
python3 /peer/keystate.py /work/keystate.log >/tmp/keystate.err 2>&1 &
nohup /usr/share/rustdesk/rustdesk --server >/tmp/server.log 2>&1 &
