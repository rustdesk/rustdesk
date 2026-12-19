set -x
source $HOME/w/src/e2e/pr17723/common.sh
# Check the replug mechanism without a session: head 1 on, off, on, with the connector state polled.
heads
vm 'nohup python3 /root/e2e/poll.py 20 > /root/e2e/probe-on.txt 2>&1 &'
sleep 0.5
vncsize 1920 1080
sleep 20
vm 'cat /root/e2e/probe-on.txt'
shot_vm 050-on
vm 'nohup python3 /root/e2e/poll.py 15 > /root/e2e/probe-off.txt 2>&1 &'
sleep 0.5
vncsize 0 0
sleep 15
vm 'cat /root/e2e/probe-off.txt'
vm 'nohup python3 /root/e2e/poll.py 15 > /root/e2e/probe-on2.txt 2>&1 &'
sleep 0.5
vncsize 1920 1080
sleep 15
vm 'cat /root/e2e/probe-on2.txt'
shot_vm 050-on2
vm 'journalctl -k --since "-2min" --no-pager | grep -iE "drm|virtio|hotplug" | tail -20'
vm 'python3 /root/e2e/ld.py mark; sleep 1; python3 /root/e2e/ld.py show "display cache" | tail -5' || true
vm 'for f in $(ls /root/.local/share/logs/RustDesk/*/*.log 2>/dev/null); do echo "## $f"; grep -E "drm: (display cache|udev)" $f | tail -8; done'
echo "RESULT probe: $(vm 'cat /root/e2e/probe-on2.txt' | grep -c Virtual-2=connected) on2 lines with Virtual-2 connected"
