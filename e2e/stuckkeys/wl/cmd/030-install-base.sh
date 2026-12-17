set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
cd $W
# Master CI deb (Full Flutter CI of e1de17b6f) with librustdesk.so swapped for a debug build of
# master b8a26b915 (run 49996866710, linux-lib-base).
gh run download 49969209636 -R rustdesk/rustdesk -n rustdesk-1.5.5-x86_64.deb -D $W/deb
gh run download 49996866710 -R rustdesk/rustdesk -n linux-lib-base -D $W/lib-base
ls -la $W/deb $W/lib-base; sha256sum $W/deb/*.deb $W/lib-base/*
vmcp $W/deb/*.deb root@127.0.0.1:/root/rd.deb
vmcp $W/lib-base/liblibrustdesk.so root@127.0.0.1:/root/lib-base.so
vm 'DEBIAN_FRONTEND=noninteractive apt-get install -yq /root/rd.deb > /tmp/apt-rd.log 2>&1; echo apt=$?; tail -2 /tmp/apt-rd.log'
vm 'systemctl stop rustdesk; cp /root/lib-base.so /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 10; systemctl is-active rustdesk; ss -ltn | grep 21118'
vm "rustdesk --option custom-rendezvous-server 127.0.0.1; rustdesk --option direct-server Y; rustdesk --option allow-drm-capture Y; rustdesk --option verification-method use-permanent-password; rustdesk --option approve-mode password; rustdesk --password $RDPW"
sleep 2
vm 'systemctl restart rustdesk; sleep 12; systemctl is-active rustdesk; ss -ltn | grep 21118; grep -E "direct-server|drm|rendezvous|verification|approve" /root/.config/rustdesk/RustDesk2.toml'
rd_procs
vm 'mkdir -p /root/e2e'
vmcp $SRC/e2e/stuckkeys/case.py root@127.0.0.1:/root/e2e/
gh api "repos/rustdesk/rustdesk/contents/libs/base/protos/message.proto?ref=b8a26b91551edc2e9a00ebc71a1b239dca9a36e7" -H 'Accept: application/vnd.github.raw' > $W/message.proto
vmcp $W/message.proto root@127.0.0.1:/root/e2e/
vm 'cd /root/e2e && protoc --python_out=. message.proto && python3 -c "import message_pb2; print(\"pb ok\")"'
vm 'for f in /sys/class/input/event*/device/name; do echo "$f: $(cat $f)"; done'
