set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vm 'systemctl stop rustdesk; cp /root/drm-base.so /usr/share/rustdesk/lib/librustdesk.so; sha256sum /usr/share/rustdesk/lib/librustdesk.so; ldd /usr/share/rustdesk/lib/librustdesk.so | grep "not found"; systemctl start rustdesk; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118'
vm 'grep -E "direct-server|drm|rendezvous|verification|approve" /root/.config/rustdesk/RustDesk2.toml'
rd_procs
vm 'for f in /sys/class/input/event*/device/name; do echo "$f: $(cat $f)"; done'
