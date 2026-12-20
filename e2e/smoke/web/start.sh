#!/bin/bash
# Controller display: Xvfb :88 with a German layout, openbox, a local xterm on the right.
export DISPLAY=:88 HOME=/root
Xvfb :88 -screen 0 1280x900x24 >/tmp/xvfb.log 2>&1 &
sleep 2
setxkbmap -layout de
eval $(dbus-launch --sh-syntax); echo "export DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" > /tmp/dbus.env
openbox >/tmp/openbox.log 2>&1 &
sleep 1
xterm -geometry 30x20+990+120 -fa Monospace -fs 12 -title localxterm >/dev/null 2>&1 &
echo "ctl started: $(setxkbmap -query | grep layout)"
