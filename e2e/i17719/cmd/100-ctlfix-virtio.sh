set -x
source $HOME/w/src/e2e/i17719/common.sh
# The extracted controller aborted on a missing libEGL.so.1 in every earlier round.
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq libegl1 libgl1 libgles2 libgl1-mesa-dri libegl-mesa0 x11-utils > $W/apt-egl.log 2>&1; echo apt=$?
for f in $W/ctl/usr/share/rustdesk/rustdesk $W/ctl/usr/share/rustdesk/lib/*.so; do ldd $f | grep "not found"; done
vm 'ls /dev/dri; cat /sys/class/drm/card*/device/uevent | grep DRIVER'
vm_state
bash $E/relink.sh 064; bash $E/case.sh 064-virtio-s2
bash $E/relink.sh 065; bash $E/case.sh 065-virtio-s2
