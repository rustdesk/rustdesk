set -x
source $HOME/w/src/e2e/i17719/common.sh
# Which KWin backend picked XR24 here, and does the other one scan out BX24 as on the reporter's VM?
vm 'dpkg -l | grep -E "^ii +(kwin-wayland|libgl1-mesa-dri|mesa-libgallium|libgbm1|libegl-mesa0|sddm|linux-image-[0-9])" | awk "{print \$2, \$3}"'
vm 'journalctl -b --no-pager -o cat | grep -iE "qpainter|egl|gbm|llvmpipe|swrast|compositing|renderer" | grep -iE "kwin|sddm" | tail -20'
vm 'DEBIAN_FRONTEND=noninteractive apt-get install -yq libdrm-tests > /dev/null 2>&1; modetest -D /dev/dri/card0 -p 2>/dev/null | grep -iE "^[0-9]|formats" | head -12'
vm 'mountpoint -q /sys/kernel/debug || mount -t debugfs none /sys/kernel/debug'
for mode in Q O2; do
  vm "printf '[General]\nDisplayServer=wayland\nGreeterEnvironment=QT_WAYLAND_SHELL_INTEGRATION=layer-shell\n\n[Wayland]\nCompositorCommand=env KWIN_COMPOSE=$mode kwin_wayland --drm --no-lockscreen --no-global-shortcuts --locale1\n' > /etc/sddm.conf.d/10-wayland.conf; systemctl restart sddm"
  sleep 40
  vm 'ps -eo pid,user,args | grep -E "[k]win_wayland" | cut -c1-160'
  fmt=$(vm 'grep -m1 -oE "format=[A-Z0-9]+ [a-z-]+" /sys/kernel/debug/dri/0/state')
  echo "RESULT kwin KWIN_COMPOSE=$mode greeter scanout: $fmt"
  shot_vm kwin-$mode
  case "$fmt" in
    *XR24*|*AR24*) ;;
    *) bash $E/relink.sh 064; bash $E/case.sh 064-greeter-$mode
       bash $E/relink.sh 065; bash $E/case.sh 065-greeter-$mode ;;
  esac
done
