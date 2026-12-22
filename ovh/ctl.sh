#!/bin/bash
# Linux controller (the PR's CI deb, Flutter client on Xvfb as uid 1000), connecting by ID through the
# temporary hbbs/hbbr, forced over the relay. env: RD_ID RD_PW RS RR KEY DISP
D=:${DISP:-87}
Xvfb $D -screen 0 1600x1000x24 -nolisten tcp > /tmp/xvfb.log 2>&1 &
sleep 1
U=/home/ubuntu
mkdir -p $U/.config/rustdesk /w/src
printf "[options]\ncustom-rendezvous-server = '%s'\nrelay-server = '%s'\nkey = '%s'\n" "$RS" "$RR" "$KEY" > $U/.config/rustdesk/RustDesk2.toml
python3 /h/gen.py write /w/src
printf 'file:///w/src/lx-note.txt\r\nfile:///w/src/lx-big.bin\r\nfile:///w/src/lxdir\r\n' > /w/uris
printf 'copy\nfile:///w/src/lx-note.txt\nfile:///w/src/lx-big.bin\nfile:///w/src/lxdir' > /w/gnome
chown -R ubuntu:ubuntu $U /w
sudo -u ubuntu env DISPLAY=$D openbox > /tmp/openbox.log 2>&1 &
exec sudo -u ubuntu env HOME=$U DISPLAY=$D LIBGL_ALWAYS_SOFTWARE=1 \
  dbus-run-session -- /usr/bin/rustdesk --connect "$RD_ID" --password "$RD_PW" --relay
