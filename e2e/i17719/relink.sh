# $1 = 064|065: point libdrmtap.so.0 at that build and restart the service.
source $HOME/w/src/e2e/i17719/common.sh
case $1 in 064) src=/root/libdrmtap.so.0.base-link;; 065) src=/root/libdrmtap.so.0.065-link;; esac
vm "cd /usr/lib/rustdesk && [ -e /root/libdrmtap.so.0.065-link ] || ln -s libdrmtap.so.0.6.5 /root/libdrmtap.so.0.065-link; cp -P $src libdrmtap.so.0 && readlink libdrmtap.so.0 && systemctl restart rustdesk"
wait_listen; sleep 8
