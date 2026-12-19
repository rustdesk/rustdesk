set -x
source $HOME/w/src/e2e/i17719/common.sh
# The same with 0.6.4, for comparison.
vm 'cd /usr/lib/rustdesk && cp -P /root/libdrmtap.so.0.base-link libdrmtap.so.0 && ls -l && systemctl restart rustdesk'
wait_listen; sleep 5
bash $E/case.sh 064-virtio-session
