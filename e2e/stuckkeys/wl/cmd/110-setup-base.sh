set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vm 'systemctl stop rustdesk; cp /root/drm-base.so /usr/share/rustdesk/lib/librustdesk.so; sha256sum /usr/share/rustdesk/lib/librustdesk.so; ldd /usr/share/rustdesk/lib/librustdesk.so | grep -c "not found"; systemctl start rustdesk; for i in $(seq 1 120); do ss -ltn | grep -q 21118 && break; sleep 2; done; systemctl is-active rustdesk; ss -ltn | grep 21118'
sleep 5
rd_procs
vm 'for f in /sys/class/input/event*/device/name; do echo "$f: $(cat $f)"; done'
