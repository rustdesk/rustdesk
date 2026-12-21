#!/bin/bash
# Controller: the deb's Flutter client on Xvfb :98 as uid 1000, connecting by direct IP to the host
# whose network namespace this container shares (no rendezvous server).
printf 'SID=c2\nUIDN=1000\nUSERN=ubuntu\nTYPE=x11\nDISP=:98\n' > /etc/fakelogin
Xvfb :98 -screen 0 1600x1000x24 -nolisten tcp >/tmp/xvfb98.log 2>&1 &
sleep 1
U=/home/ubuntu
mkdir -p $U/.config/rustdesk
printf "rendezvous_server = '127.0.0.1'\n\n[options]\ncustom-rendezvous-server = '127.0.0.1'\n" > $U/.config/rustdesk/RustDesk2.toml
chown -R ubuntu:ubuntu $U/.config
exec sudo -u ubuntu env HOME=$U DISPLAY=:98 LIBGL_ALWAYS_SOFTWARE=1 \
  dbus-run-session -- /usr/bin/rustdesk --connect 127.0.0.1:21118 --password "$RD_PW"
