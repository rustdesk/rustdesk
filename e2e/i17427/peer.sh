#!/bin/bash
# Runs inside the ubuntu:24.04 peer container (--network host): a real
# `rustdesk --server` on Xvfb that accepts direct IP access on 127.0.0.1:21118.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
for try in 1 2 3 4 5; do
  apt-get update -qq && apt-get satisfy -y -qq "$(cat /e2e-out/depends.txt)" >/dev/null &&
    apt-get install -y -qq xvfb dbus-x11 x11-utils procps libgl1-mesa-dri libegl1 libgles2 libgl1 >/dev/null && break
  echo "apt attempt $try failed"; sleep 20
done
install -m 755 /e2e/fake-loginctl /usr/bin/loginctl
ln -sf /opt/rd/usr/share/rustdesk/rustdesk /usr/bin/rustdesk
H=/home/ubuntu
mkdir -p $H/.config/rustdesk
printf "password = '%s'\n" "$(cat /e2e-secret/pw)" > $H/.config/rustdesk/RustDesk.toml
cat > $H/.config/rustdesk/RustDesk2.toml <<'EOF'
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1:1'
enable-lan-discovery = 'N'
EOF
chown -R ubuntu:ubuntu $H/.config
Xvfb :99 -screen 0 1280x800x24 >/tmp/xvfb.log 2>&1 &
sleep 2
su ubuntu -c 'cd ~ && DISPLAY=:99 XDG_SESSION_TYPE=x11 dbus-launch --exit-with-session /opt/rd/usr/share/rustdesk/rustdesk --server' >/tmp/peer-server.log 2>&1 &
echo "peer started"
wait
