set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
cd $W
# Debug build of fix/wayland-release-raw-keys c5b17523d (run 50015249353, linux-lib-pr).
gh run download 50015249353 -R rustdesk/rustdesk -n linux-lib-pr -D $W/lib-pr
sha256sum $W/lib-pr/*
vmcp $W/lib-pr/liblibrustdesk.so root@127.0.0.1:/root/lib-pr.so
vm 'systemctl stop rustdesk; cp /root/lib-pr.so /usr/share/rustdesk/lib/librustdesk.so; sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118'
rd_procs
vmcp $SRC/e2e/stuckkeys/case.py root@127.0.0.1:/root/e2e/
