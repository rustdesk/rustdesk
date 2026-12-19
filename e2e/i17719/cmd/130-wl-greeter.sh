set -x
source $HOME/w/src/e2e/i17719/common.sh
# The reporter's greeter is SDDM on KWin Wayland; this image defaults to an X11 greeter, where
# RustDesk does not use DRM at all. Same bochs VM.
vm 'mkdir -p /etc/sddm.conf.d; rm -f /etc/sddm.conf.d/zz-e2e-autologin.conf; printf "[General]\nDisplayServer=wayland\nGreeterEnvironment=QT_WAYLAND_SHELL_INTEGRATION=layer-shell\n\n[Wayland]\nCompositorCommand=kwin_wayland --drm --no-lockscreen --no-global-shortcuts --locale1\n" > /etc/sddm.conf.d/10-wayland.conf; systemctl restart sddm'
sleep 45
vm_state
vm 'ps -eo pid,user,args | grep -E "[k]win|[s]ddm-greeter" | cut -c1-160'
vm 'mountpoint -q /sys/kernel/debug || mount -t debugfs none /sys/kernel/debug; grep -E "plane\[|fb=|format=|crtc=" /sys/kernel/debug/dri/*/state | head -20'
echo "RESULT wl-greeter scanout: $(vm 'grep -m1 -oE "format=[A-Z0-9]+ [a-z-]+" /sys/kernel/debug/dri/*/state' | tr '\n' ' ')"
bash $E/relink.sh 064; bash $E/case.sh 064-wl-greeter
bash $E/relink.sh 065; bash $E/case.sh 065-wl-greeter
vm 'grep -m1 -oE "format=[A-Z0-9]+ [a-z-]+" /sys/kernel/debug/dri/*/state'
