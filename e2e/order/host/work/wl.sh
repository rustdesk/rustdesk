#!/bin/bash
# Wayland (headless sway) controller driver for the post-merge keyboard smoke e2e. Runs inside the ctl container as uid 1000.
export XDG_RUNTIME_DIR=/tmp/xdg-wl HOME=/home/ubuntu
ENVF=/work/wl.env
[ -f $ENVF ] && . $ENVF
PEER=$(cat /work/peername); BUILD=$(cat /work/build 2>/dev/null)
RD=/opt/$BUILD/usr/share/rustdesk/rustdesk
read -r ID PW < /work/cred-$PEER.txt
log() { echo "$(date -u +%H:%M:%S.%3N) $*" | tee -a /work/steps.log; }
vk() { for c in "$@"; do echo "${c//_/ }"; done > /tmp/vk.fifo; }
cur() { echo "m $1 $2" > /tmp/vk.fifo; sleep 0.05; }
rdpos() { swaymsg -t get_tree | python3 -c "import json,sys
def walk(n):
    if n.get('pid') and ('Remote Desktop' in (n.get('name') or '') or (n.get('app_id') or '').lower().startswith('rustdesk')) and n['rect']['width'] > 300:
        r = n['rect']; print(n['id'], r['x'] + r['width'] // 2, r['y'] + r['height'] // 2, r['y'] + 5); sys.exit()
    for c in n.get('nodes', []) + n.get('floating_nodes', []): walk(c)
walk(json.load(sys.stdin))"; }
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
  (/usr/local/bin/vkbd < /tmp/vk.fifo > /work/vkbd.log 2>&1 &)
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
other) swaymsg -q "exec foot -T other"; sleep 2; swaymsg -q "[title=\"other\"] focus"; swaymsg -t get_tree | python3 -c "import json,sys
def walk(n):
    if n.get('pid'): print(n.get('name','')[:20].replace(' ','_'), n['rect']['x'], n['rect']['width'], n.get('focused'))
    for c in n.get('nodes',[])+n.get('floating_nodes',[]): walk(c)
walk(json.load(sys.stdin))" ;;
lfocus) read -r id cx cy ty < <(rdpos); swaymsg -q "[con_id=$id] focus"; cur $cx $cy; log "focus rustdesk, pointer $cx,$cy" ;;
pclean) log "== cleanup: tap Ctrl Shift Alt in view, Return"; "$0" lfocus; vk "t 29" "s 200" "t 42" "s 200" "t 56"; sleep 0.5; vk "t 28"; sleep 1 ;;
lback) swaymsg -q "workspace number 1"; log "back to workspace 1"; sleep 1; read -r id cx cy ty < <(rdpos); cur $cx $ty; sleep 0.5; cur $cx $cy; log "pointer over image" ;;
pa) log "== WPA Alt then Ctrl held across a workspace switch [$2]"; vk "d 56"; sleep 0.3; vk "d 29"; sleep 0.3; log "workspace 2 (surface unmapped)"; swaymsg -q "workspace number 2"; sleep 0.6; log "Ctrl, Alt up (other workspace)"; vk "u 29"; sleep 0.1; vk "u 56"; sleep 0.5; "$0" lback; sleep 1.5; log "type m"; vk "t 50"; sleep 1 ;;
pc) log "== WPC Ctrl then Shift held across a workspace switch [$2]"; vk "d 29"; sleep 0.3; vk "d 42"; sleep 0.3; log "workspace 2 (surface unmapped)"; swaymsg -q "workspace number 2"; sleep 0.6; log "Shift, Ctrl up (other workspace)"; vk "u 42"; sleep 0.1; vk "u 29"; sleep 0.5; "$0" lback; sleep 1.5; log "type m"; vk "t 50"; sleep 1 ;;
pb) log "== WPB Ctrl held, keyboard focus moved to the other window, pointer stays on the image [$2]"; vk "d 29"; sleep 0.3; log "focus other window"; swaymsg -q "[title=\"other\"] focus"; sleep 0.6; log "Ctrl up (other window focused)"; vk "u 29"; sleep 0.5; log "focus back (pointer never left)"; read -r id cx cy ty < <(rdpos); swaymsg -q "[con_id=$id] focus"; sleep 1; log "type m"; vk "t 50"; sleep 1 ;;
fb) log "== WFB $3 held, focus moved to the other window, released there, pointer stays on the image [$4]"; vk "d $2"; sleep 0.3; log "focus other window"; swaymsg -q "[title=\"other\"] focus"; sleep 0.6; log "$3 up (other window focused)"; vk "u $2"; sleep 0.5; log "focus back (pointer never left)"; read -r id cx cy ty < <(rdpos); swaymsg -q "[con_id=$id] focus"; sleep 1; log "type m"; vk "t 50"; sleep 1 ;;
fh) log "== WFH $3 held through a focus round trip, m while still held [$4]"; vk "d $2"; sleep 0.3; log "focus other window"; swaymsg -q "[title=\"other\"] focus"; sleep 0.6; log "focus back, $3 still held"; read -r id cx cy ty < <(rdpos); swaymsg -q "[con_id=$id] focus"; sleep 1; log "m while $3 held"; vk "t 50"; sleep 0.5; log "$3 up"; vk "u $2"; sleep 1 ;;
atab) log "== WAT Alt+Tab (focus next) away, back by script, then m [$2]"; vk "d 56"; sleep 0.3; vk "t 15"; sleep 0.4; vk "u 56"; sleep 0.8; log "focus back (pointer never left)"; read -r id cx cy ty < <(rdpos); swaymsg -q "[con_id=$id] focus"; sleep 1; log "type m"; vk "t 50"; sleep 1 ;;
ht) log "== FT gap$2 [$3]"; vk $(python3 - "$2" <<'PY'
import sys
codes = dict(zip('abcdefghijklmnopqrstuvwxyz', [30,48,46,32,18,33,34,35,23,36,37,38,50,49,24,25,16,19,31,20,22,47,17,45,21,44]))
g = f's_{sys.argv[1]}'; out = []
for ch in open('/work/ft.txt').read().strip():
    c = codes[ch.lower()]
    keys = [f'd_{c}', g, f'u_{c}', g]
    out += (['d_42', g] + keys + ['u_42', g]) if ch.isupper() else keys
print(' '.join(out + ['t_28']))
PY
) ; sleep $(python3 -c "print(78 * $2 / 1000 + 1.5)") ;;
ft) log "== FT $2 [$3]"; vk $(python3 - "$2" <<'PY'
import sys
codes = dict(zip('abcdefghijklmnopqrstuvwxyz', [30,48,46,32,18,33,34,35,23,36,37,38,50,49,24,25,16,19,31,20,22,47,17,45,21,44]))
d = int(sys.argv[1]); out = []
for ch in open('/work/ft.txt').read().strip():
    c = codes[ch.lower()]
    out += ['d 42', f't {c}', 'u 42'] if ch.isupper() else [f't {c}']
    if d: out.append(f's {d}')
print(' '.join(x.replace(' ', '_') for x in out + ['t_28']))
PY
) ; sleep 1 ;;
tt) log "== WT type hello [$2]"; vk "t 35" "s 80" "t 18" "s 80" "t 38" "s 80" "t 38" "s 80" "t 24" "s 80" "t 57"; sleep 1.5 ;;
tc) log "== WTC Ctrl+x Alt+x Shift+x [$2]"; vk "d 29" "s 80" "t 45" "s 80" "u 29" "s 150" "d 56" "s 80" "t 45" "s 80" "u 56" "s 150" "d 42" "s 80" "t 45" "s 80" "u 42"; sleep 1.5 ;;
*) echo "usage"; exit 1 ;;
esac
