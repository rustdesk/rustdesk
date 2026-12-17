set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vm 'systemctl stop rustdesk; cp /root/drm-base.so /usr/share/rustdesk/lib/librustdesk.so; sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118'
rd_procs
