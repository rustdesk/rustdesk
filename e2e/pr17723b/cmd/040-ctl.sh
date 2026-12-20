set -x
source $HOME/w/src/e2e/pr17723b/common.sh
# The controller is the base build's own client, extracted (not installed: postinst would start a
# service on the runner). It is the same for both rounds; only the host in the VM changes.
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq libgtk-3-0t64 libxcb-randr0 libxdo3 libxfixes3 libxcb-shape0 libxcb-xfixes0 libasound2t64 libva2 libva-drm2 libva-x11-2 libgstreamer-plugins-base1.0-0 gstreamer1.0-pipewire > $W/apt-ctl.log 2>&1; echo apt=$?
dpkg-deb -x $W/deb/base/rustdesk-1.5.5-x86_64.deb $W/ctl
mkdir -p $W/ctlhome/.config/rustdesk
printf "rendezvous_server = '127.0.0.1:21116'\nnat_type = 1\nserial = 0\n\n[options]\ndirect-server = 'Y'\ncustom-rendezvous-server = '127.0.0.1'\n" > $W/ctlhome/.config/rustdesk/RustDesk2.toml
nohup Xvfb :1 -screen 0 2560x1440x24 > $W/xvfb.log 2>&1 &
sleep 2
DISPLAY=:1 nohup openbox > $W/openbox.log 2>&1 &
sleep 2
DISPLAY=:1 xdpyinfo | grep dimensions || true
# Without these the extracted controller aborts on a missing libEGL.so.1.
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq libegl1 libgl1 libgles2 libgl1-mesa-dri libegl-mesa0 x11-utils > $W/apt-egl.log 2>&1; echo apt=$?
for f in $W/ctl/usr/share/rustdesk/rustdesk $W/ctl/usr/share/rustdesk/lib/*.so; do ldd $f | grep "not found"; done
