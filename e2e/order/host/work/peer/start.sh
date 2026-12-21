#!/bin/bash
# Linux peer: Xvfb :87, openbox (hotkey log), maximized xterm running typed.py, XQueryKeymap sampler, --server.
export DISPLAY=:87 HOME=/home/ubuntu
Xvfb :87 -screen 0 1280x800x24 >/tmp/xvfb.log 2>&1 &
sleep 2
setxkbmap -layout ${LAYOUT:-us}
eval $(dbus-launch --sh-syntax)
mkdir -p ~/.config/rustdesk ~/.config/openbox
cp /work/peer/RustDesk.toml /work/peer/RustDesk2.toml ~/.config/rustdesk/
cp /work/peer/rc.xml ~/.config/openbox/rc.xml
setsid openbox >/tmp/openbox.log 2>&1 < /dev/null &
sleep 1
setsid xterm -maximized -fa Monospace -fs 16 -xrm 'XTerm*metaSendsEscape: true' -e python3 /work/peer/typed.py >/dev/null 2>&1 < /dev/null &
setsid python3 /work/peer/keystate.py /work/keystate.log >/tmp/keystate.err 2>&1 < /dev/null &
setsid /usr/share/rustdesk/rustdesk --server >/tmp/server.log 2>&1 < /dev/null &
sleep 3; echo "peer started: $(setxkbmap -query | grep layout)"
