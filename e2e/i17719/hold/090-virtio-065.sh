set -x
source $HOME/w/src/e2e/i17719/common.sh
# Regression: the same VM on virtio-vga, which KWin scans out as XR24, with 0.6.5, in the session.
vm 'mkdir -p /etc/sddm.conf.d; s=$(ls /usr/share/wayland-sessions | grep -m1 -E "^plasma" | sed "s/.desktop$//"); printf "[Autologin]\nUser=alice\nSession=$s\nRelogin=false\n" > /etc/sddm.conf.d/zz-e2e-autologin.conf; sync; poweroff' || true
for i in $(seq 1 30); do [ -e /proc/$(cat $W/qemu.pid 2>/dev/null) ] || break; sleep 2; done
sed -i 's/-vga std/-vga none -device virtio-vga,xres=1920,yres=1080/' $W/startvm.sh; cat $W/startvm.sh
bash $W/startvm.sh
wait_ssh; sleep 60
vm 'cat /sys/class/drm/card*/device/uevent 2>/dev/null | grep -i driver; ls /dev/dri; readlink /usr/lib/rustdesk/libdrmtap.so.0'
wait_listen
vm_state
bash $E/case.sh 065-virtio-session
