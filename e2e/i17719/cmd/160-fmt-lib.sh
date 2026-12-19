set -x
source $HOME/w/src/e2e/i17719/common.sh
vm 'systemctl stop sddm rustdesk; sleep 3; modprobe vkms; ls /dev/dri; for c in /sys/class/drm/card?; do echo "$c $(cat $c/device/uevent 2>/dev/null | grep DRIVER)"; done; ls /sys/kernel/debug/dri'
vm 'modetest -M bochs-drm -p | grep -A2 -m2 "formats:"; modetest -M vkms -p | grep -A2 -m2 "formats:"'
for f in XR24 BX24; do bash $E/fmtcase.sh bochs-drm /dev/dri/card0 0 $f; done
for f in XR24 AB24 BA24 XB24; do bash $E/fmtcase.sh vkms /dev/dri/card1 1 $f; done
vm 'systemctl start sddm rustdesk'
sleep 40
echo "RESULT kwin greeter with vkms loaded: $(vm 'for d in 0 1; do echo dri$d=$(grep -m1 -oE "format=[A-Z0-9]+" /sys/kernel/debug/dri/$d/state); done' | tr '\n' ' ')"
