#!/bin/bash
# LAN discovery responder: installed root --server, no rendezvous server, fake logind user session.
ip route replace default via 10.77.1.2
printf 'SID=c1\nUIDN=1000\nUSERN=ubuntu\nTYPE=x11\nDISP=:99\n' > /etc/fakelogin
mkdir -p /root/.config/rustdesk
printf "id = '700000011'\npassword = '%s'\n" "$(head -c 12 /dev/urandom | base64)" > /root/.config/rustdesk/RustDesk.toml
printf "rendezvous_server = '127.0.0.1'\n\n[options]\ncustom-rendezvous-server = '127.0.0.1'\n" > /root/.config/rustdesk/RustDesk2.toml
Xvfb :99 -screen 0 1024x768x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
sleep 1
export DISPLAY=:99
exec /usr/bin/rustdesk --server
