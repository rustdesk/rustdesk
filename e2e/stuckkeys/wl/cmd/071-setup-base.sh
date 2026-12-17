set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vm 'systemctl stop rustdesk; cp /root/lib-base.so /usr/share/rustdesk/lib/librustdesk.so; sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 12; systemctl is-active rustdesk'
vm "rustdesk --option custom-rendezvous-server 127.0.0.1; rustdesk --option direct-server Y; rustdesk --option allow-drm-capture Y; rustdesk --option verification-method use-permanent-password; rustdesk --option approve-mode password; rustdesk --password $RDPW"
sleep 2
vm 'systemctl restart rustdesk; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118; grep -E "direct-server|drm|rendezvous|verification|approve" /root/.config/rustdesk/RustDesk2.toml'
rd_procs
vmcp $SRC/e2e/stuckkeys/case.py root@127.0.0.1:/root/e2e/
vm 'for f in /sys/class/input/event*/device/name; do echo "$f: $(cat $f)"; done'
