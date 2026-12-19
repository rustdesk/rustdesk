#!/bin/bash
# Wayland (headless sway) controller driver for the #17465 e2e. Runs inside the ctl container as uid 1000.
export XDG_RUNTIME_DIR=/tmp/xdg-wl HOME=/home/ubuntu
ENVF=/work/wl.env
[ -f $ENVF ] && . $ENVF
PEER=$(cat /work/peer); BUILD=$(cat /work/build 2>/dev/null)
case "$BUILD" in fix) RD=/opt/fix/usr/share/rustdesk/rustdesk ;; pr) RD=/opt/pr/usr/share/rustdesk/rustdesk ;; *) RD=/usr/share/rustdesk/rustdesk ;; esac
read -r ID PW < /work/cred-$PEER.txt
log() { echo "$(date -u +%H:%M:%S.%3N) $*" | tee -a /work/steps.log; }
vk() { for c in "$@"; do echo "$c"; done > /tmp/vk.fifo; }
cur() { echo "m $1 $2" > /tmp/vk.fifo; sleep 0.05; }
case "$1" in
setup)
  mkdir -p $XDG_RUNTIME_DIR && chmod 700 $XDG_RUNTIME_DIR
  eval "$(dbus-launch --sh-syntax)"
  env -u DISPLAY WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
    sway -c /work/sway.conf > /work/sway.log 2>&1 &
  for i in $(seq 1 50); do [ -S $XDG_RUNTIME_DIR/wayland-1 ] && break; sleep 0.2; done
  SOCK=$(ls $XDG_RUNTIME_DIR/sway-ipc.*.sock | head -1)
  printf 'export WAYLAND_DISPLAY=wayland-1\nexport SWAYSOCK=%s\nexport DBUS_SESSION_BUS_ADDRESS=%s\n' "$SOCK" "$DBUS_SESSION_BUS_ADDRESS" > $ENVF
  . $ENVF
  rm -f /tmp/vk.fifo && mkfifo /tmp/vk.fifo
  (sleep infinity > /tmp/vk.fifo &)
  (/work/vk/vkbd < /tmp/vk.fifo > /work/vkbd.log 2>&1 &)
  sleep 1; cat /work/vkbd.log ;;
connect)
  log "connect $PEER via $BUILD ($RD) (wayland)"
  swaymsg -q "exec env -u DISPLAY XDG_SESSION_TYPE=wayland LIBGL_ALWAYS_SOFTWARE=1 $RD --connect $ID --password $PW" ;;
kill) pkill -9 -x rustdesk; sleep 2; log "killed" ;;
focus) swaymsg -q "[app_id=\".*\"] focus" 2>/dev/null; cur 800 500; log "focus" ;;
shot) grim /work/shots/$2.png; log "shot $2" ;;
mark) log "== mark $2" ;;
back) swaymsg -q "workspace number 1"; log "back to workspace 1"; sleep 1; cur 800 10; sleep 0.5; cur 800 500; log "pointer over image" ;;
superone) log "Super down"; vk "d 125"; sleep 0.4; log "1 (Mod4+1 -> workspace 9)"; vk "t 2"; sleep 0.6; log "Super up (no client focused)"; vk "u 125"; sleep 1 ;;
w1) log "== W1 Super+1 [$2]"; "$0" superone; "$0" back; sleep 3; "$0" shot "$2-w1"; vk "t 1"; sleep 1 ;;
w2) log "== W2 single Super [$2]"; vk "t 125"; sleep 2.5; "$0" shot "$2-w2"; vk "t 1"; sleep 1 ;;
w5) log "== W5 type after Super+1 [$2]"; "$0" superone; "$0" back; sleep 2; vk "t 1"; sleep 1; log "type w5"; vk "t 17" "s 60" "t 6" "s 60" "t 57"; sleep 1.5; "$0" shot "$2-w5" ;;
w7) log "== W7 Super held, pointer out and back [$2]"; vk "d 125"; sleep 0.3; log "pointer out"; cur 800 10; sleep 0.4; log "pointer in"; cur 800 500; sleep 0.5; log "Super up (in window)"; vk "u 125"; sleep 2; "$0" shot "$2-w7"; vk "t 1"; sleep 1 ;;
wb1) log "== WB1 both Win keys held, Super+1 [$2]"; log "Super_R down, Super_L down, 1 (Mod4+1 -> workspace 9), both up there"; vk "d 126"; sleep 0.3; vk "d 125"; sleep 0.4; vk "t 2"; sleep 0.6; vk "u 125"; sleep 0.2; vk "u 126"; sleep 1; "$0" back; sleep 3; "$0" shot "$2-wb1-back"; vk "t 1"; sleep 1; log "type ab"; vk "t 30" "s 60" "t 48" "s 60" "t 57"; sleep 2; "$0" shot "$2-wb1-typed"; log "== WB1 cleanup [$2]"; vk "t 1"; sleep 0.5; vk "t 125"; sleep 0.3; vk "t 126"; sleep 1.5; vk "t 1"; sleep 1 ;;
wb2) log "== WB2 Super_R released in view, Super_L lost [$2]"; log "Super_L down, Super_R down, Super_R up, 1 (Mod4+1 -> workspace 9), Super_L up there"; vk "d 125"; sleep 0.3; vk "d 126"; sleep 0.3; vk "u 126"; sleep 0.3; vk "t 2"; sleep 0.6; vk "u 125"; sleep 1; "$0" back; sleep 3; "$0" shot "$2-wb2-back"; vk "t 1"; sleep 1; log "type ab"; vk "t 30" "s 60" "t 48" "s 60" "t 57"; sleep 2; "$0" shot "$2-wb2-typed"; log "== WB2 cleanup [$2]"; vk "t 1"; sleep 0.5; vk "t 125"; sleep 0.3; vk "t 126"; sleep 1.5; vk "t 1"; sleep 1 ;;
*) echo "usage"; exit 1 ;;
esac
