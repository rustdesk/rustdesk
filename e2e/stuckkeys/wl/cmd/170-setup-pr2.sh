set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
cd $W
# Debug lib (flutter,linux-pkg-config,drm,drm-wake) of the fix head 0e032a542 (run 50030788756).
until [ "$(gh run view 50030788756 -R rustdesk/rustdesk --json status --jq .status)" = completed ]; do sleep 30; done
rm -rf $W/drm-pr2; gh run download 50030788756 -R rustdesk/rustdesk -n linux-drm-lib-pr -D $W/drm-pr2; sha256sum $W/drm-pr2/*
vmcp $W/drm-pr2/liblibrustdesk.so root@127.0.0.1:/root/drm-pr2.so
vm 'systemctl stop rustdesk; cp /root/drm-pr2.so /usr/share/rustdesk/lib/librustdesk.so; sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118'
rd_procs
