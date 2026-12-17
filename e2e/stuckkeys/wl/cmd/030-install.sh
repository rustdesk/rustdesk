set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
cd $W
# Master CI deb (Full Flutter CI 50071777313 of d5cec7d4a). Its library is replaced by debug builds below.
gh run download 50071777313 -R rustdesk/rustdesk -n rustdesk-1.5.5-x86_64.deb -D $W/deb
sha256sum $W/deb/*.deb
vmcp $W/deb/*.deb root@127.0.0.1:/root/rd.deb
vm 'DEBIAN_FRONTEND=noninteractive apt-get install -yq /root/rd.deb > /tmp/apt-rd.log 2>&1; echo apt=$?; tail -2 /tmp/apt-rd.log'
vm 'for i in $(seq 1 60); do ss -ltn | grep -q 21118 && break; sleep 2; done; systemctl is-active rustdesk; ss -ltn | grep 21118'
vm "rustdesk --option custom-rendezvous-server 127.0.0.1; rustdesk --option direct-server Y; rustdesk --option allow-drm-capture Y; rustdesk --option verification-method use-permanent-password; rustdesk --option approve-mode password; rustdesk --password $RDPW"
sleep 2
vm 'systemctl restart rustdesk; sleep 12; systemctl is-active rustdesk; ss -ltn | grep 21118; grep -E "direct-server|drm|rendezvous|verification|approve" /root/.config/rustdesk/RustDesk2.toml'
rd_procs
vm 'mkdir -p /root/e2e'
vmcp $SRC/e2e/stuckkeys/case.py root@127.0.0.1:/root/e2e/
gh api "repos/rustdesk/rustdesk/contents/libs/base/protos/message.proto?ref=dff642df15a7cbb21da025bd2c08879df464c8a9" -H 'Accept: application/vnd.github.raw' > $W/message.proto
vmcp $W/message.proto root@127.0.0.1:/root/e2e/
vm 'cd /root/e2e && protoc --python_out=. message.proto && python3 -c "import message_pb2; print(\"pb ok\")"'
