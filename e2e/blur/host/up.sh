#!/bin/bash
# up.sh: image from the master CI deb, both variants under /opt/<pr|base>, ctl + lpeer containers.
set -e
cd ~/rd-e2e-blur
PW=Rd$(openssl rand -hex 8)
printf "password = '%s'\n" "$PW" > work/peer/RustDesk.toml
cat > work/peer/RustDesk2.toml <<T
[options]
direct-server = 'Y'
direct-access-port = '31218'
custom-rendezvous-server = '127.0.0.1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
enable-lan-discovery = 'N'
T
printf "[options]\ncustom-rendezvous-server = '127.0.0.1'\nenable-lan-discovery = 'N'\n" > work/srv.toml
echo "127.0.0.1:31218 $PW" > work/cred-linux.txt; echo linux > work/peername
chmod 600 work/cred-linux.txt work/peer/RustDesk.toml
./p.sh build -q -t blur -f Containerfile . >/dev/null && echo image ok
for v in pr base; do rm -rf opt/$v; mkdir -p opt/$v; dpkg-deb -x debs/rustdesk-$v.deb opt/$v; done
./p.sh rm -f ctl lpeer >/dev/null 2>&1 || true
./p.sh run -d --name ctl --network host --userns=keep-id --user 1000:1000 -e HOME=/home/ubuntu -v $PWD/work:/work -v $PWD/opt:/opt:ro blur sleep infinity >/dev/null
./p.sh run -d --name lpeer --network host --userns=keep-id --user 1000:1000 -e HOME=/home/ubuntu -v $PWD/work:/work -v $PWD/work/peer/loginctl:/usr/bin/loginctl:ro blur sleep infinity >/dev/null
./p.sh exec lpeer /work/peer/start.sh
./p.sh exec ctl /work/ctl.sh setup
./p.sh exec ctl /work/wl.sh setup
echo UP-DONE
