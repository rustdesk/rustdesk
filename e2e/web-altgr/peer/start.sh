#!/bin/bash
# Linux peer with a German layout: AltGr (keycode 108) is ISO_Level3_Shift, so AltGr+q types "@".
export DISPLAY=:97 HOME=/home/ubuntu
cp /peer/loginctl /usr/bin/loginctl
Xvfb :97 -screen 0 1280x800x24 >/tmp/xvfb.log 2>&1 &
sleep 2
setxkbmap -layout de
eval $(dbus-launch --sh-syntax)
mkdir -p ~/.config/rustdesk
cp /peer/RustDesk.toml /peer/RustDesk2.toml ~/.config/rustdesk/
openbox >/tmp/openbox.log 2>&1 &
sleep 1
xterm -geometry 90x24+40+40 -fa Monospace -fs 16 >/dev/null 2>&1 &
python3 /peer/keystate.py /work/keystate.log >/tmp/keystate.err 2>&1 &
nohup /usr/share/rustdesk/rustdesk --server >/tmp/server.log 2>&1 &
echo "peer started; 108=$(xmodmap -pke | awk '$2==108{print $4}')"
