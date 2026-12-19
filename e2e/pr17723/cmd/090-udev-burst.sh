set -x
source $HOME/w/src/e2e/pr17723/common.sh
# Pre-existing (master) question from review: does a uevent burst overflow the service's netlink
# socket (ENOBUFS) and end drm_udev_listener for good? Burst with udevadm trigger, then replug.
vm 'udevadm info --export-db | grep -c "^P:"'
vm 'python3 /root/e2e/ld.py mark'
for i in 1 2 3 4 5; do vm 'udevadm trigger --action=change; udevadm trigger --action=change --subsystem-match=drm'; done
sleep 10
vm 'python3 /root/e2e/ld.py show "udev|uevent"' | redact > $W/out/udev-burst.log
cat $W/out/udev-burst.log
ended=$(grep -c "uevent recv ended" $W/out/udev-burst.log)
vm 'python3 /root/e2e/ld.py mark'
vncsize 0 0; sleep 8; vncsize 1920 1080; sleep 15
vm 'python3 /root/e2e/ld.py show "display cache refreshed|uevent"' | redact > $W/out/udev-after.log
cat $W/out/udev-after.log
echo "RESULT udev burst: listener_ended_lines=$ended; cache refreshes on the replug after it: $(grep -c 'display cache refreshed' $W/out/udev-after.log)"
