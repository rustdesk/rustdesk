set -x
source $HOME/w/src/e2e/smoke/wl/common.sh
cd $W
# Master CI deb of 65131e611 (Full Flutter CI 50575100693, artifact 17346537832), installed as is.
gh api repos/rustdesk/rustdesk/actions/artifacts/17346537832/zip > $W/deb.zip
rm -rf $W/deb && mkdir -p $W/deb && unzip -q $W/deb.zip -d $W/deb
sha256sum $W/deb/*.deb
vmcp $W/deb/*.deb root@127.0.0.1:/root/rd.deb
vm 'DEBIAN_FRONTEND=noninteractive apt-get install -yq /root/rd.deb > /tmp/apt-rd.log 2>&1; echo apt=$?; tail -2 /tmp/apt-rd.log; dpkg -l rustdesk | tail -1'
vm 'for i in $(seq 1 60); do ss -ltn | grep -q 21118 && break; sleep 2; done; systemctl is-active rustdesk; ss -ltn | grep 21118'
vm "rustdesk --option custom-rendezvous-server 127.0.0.1; rustdesk --option direct-server Y; rustdesk --option allow-drm-capture Y; rustdesk --option verification-method use-permanent-password; rustdesk --option approve-mode password; rustdesk --password $RDPW >/dev/null"
sleep 2
vm 'systemctl restart rustdesk; sleep 12; systemctl is-active rustdesk; ss -ltn | grep 21118; grep -E "direct-server|drm|rendezvous|verification|approve" /root/.config/rustdesk/RustDesk2.toml'
rd_procs
vm 'mkdir -p /root/e2e'
vmcp $SRC/e2e/smoke/case.py root@127.0.0.1:/root/e2e/
gh api "repos/rustdesk/rustdesk/contents/libs/base/protos/message.proto?ref=65131e61131d90f3609a48c9945ae9ce8adb2b2c" -H 'Accept: application/vnd.github.raw' > $W/message.proto
vmcp $W/message.proto root@127.0.0.1:/root/e2e/
vm 'cd /root/e2e && protoc --python_out=. message.proto && python3 -c "import message_pb2; print(\"pb ok\")"'
