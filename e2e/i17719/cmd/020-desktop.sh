set -x
source $HOME/w/src/e2e/i17719/common.sh
vm 'export DEBIAN_FRONTEND=noninteractive; apt-get update -q >/dev/null; apt-get install -yq kde-plasma-desktop sddm > /tmp/apt.log 2>&1; echo apt=$?; tail -3 /tmp/apt.log; systemctl set-default graphical.target; dpkg -l plasma-workspace kwin-wayland sddm | tail -3'
vm 'ls /usr/share/wayland-sessions /usr/share/xsessions 2>/dev/null; cat /etc/sddm.conf /etc/sddm.conf.d/* 2>/dev/null'
# No screen blanking or lock during the test.
vm 'mkdir -p /etc/xdg; printf "[Daemon]\nAutolock=false\nLockOnResume=false\nTimeout=0\n" > /etc/xdg/kscreenlockerrc; printf "[AC][DPMSControl]\nidleTime=0\n" > /etc/xdg/powermanagementprofilesrc'
vm 'systemctl reboot' || true
sleep 20; wait_ssh
sleep 60
vm_state
vm 'cat /sys/class/drm/card*/device/uevent 2>/dev/null | grep -i driver; ls /dev/dri; ps -eo user,args | grep -E "[s]ddm|[k]win" | cut -c1-160'
shot_vm 020-greeter
