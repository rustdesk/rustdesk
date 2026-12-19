#!/bin/bash
# Runs on ovh-da1: private podman root, OSS hbbs/hbbr on 3111x, controller image.
set -euo pipefail
R=~/rd-e2e-17728b; cd $R
cat > p.sh <<'P'
#!/bin/bash
exec podman --root ~/rd-e2e-17728b/containers --runroot /tmp/rd-e2e-17728b-run-$(id -u) "$@"
P
chmod +x p.sh
mkdir -p srv work/shots
cd srv
curl -sSfLo s.zip https://github.com/rustdesk/rustdesk-server/releases/download/1.1.16/rustdesk-server-linux-amd64.zip
echo "0565c41affe6c3f409b0bddfaf5a24ccbf3f64f5f8e3fec250b69a0d5f6bdbcf  s.zip" | sha256sum -c
unzip -oq s.zip && ls -R | head -5
cd $R
curl -sSfLo rustdesk.deb https://github.com/rustdesk/rustdesk/releases/download/nightly/rustdesk-1.5.5-x86_64.deb
sha256sum rustdesk.deb
./p.sh build -q -t ctl17728b -f Containerfile . | tail -1
