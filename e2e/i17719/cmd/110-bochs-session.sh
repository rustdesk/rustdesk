set -x
source $HOME/w/src/e2e/i17719/common.sh
# Back to the reporter's adapter (bochs-drm, -vga std), logged in to Plasma Wayland.
vm 'sync; poweroff' || true
for i in $(seq 1 30); do [ -e /proc/$(cat $W/qemu.pid 2>/dev/null) ] || break; sleep 2; done
sed -i 's/-vga none -device virtio-vga,xres=1920,yres=1080/-vga std/' $W/startvm.sh; grep -o -- "-vga [a-z]*" $W/startvm.sh
bash $W/startvm.sh
wait_ssh; sleep 60
vm 'ls /dev/dri; cat /sys/class/drm/card*/device/uevent | grep DRIVER'
vm_state
bash $E/relink.sh 064; bash $E/case.sh 064-bochs-session
bash $E/relink.sh 065; bash $E/case.sh 065-bochs-session
