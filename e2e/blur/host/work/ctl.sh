#!/bin/bash
# X11 controller driver for the post-merge keyboard smoke e2e (from refs/e2e/i17728-harness).
export DISPLAY=:89 HOME=/home/ubuntu
PEER=$(cat /work/peername); BUILD=$(cat /work/build 2>/dev/null)
RD=/opt/$BUILD/usr/share/rustdesk/rustdesk
read -r ID PW < /work/cred-$PEER.txt
F=~/.config/rustdesk/peers/$ID.toml; [ -f "$F" ] || F=~/.config/rustdesk/peers/base64_$(printf %s "$ID" | base64).toml
log() { echo "$(date -u +%H:%M:%S.%3N) $*" | tee -a /work/steps.log; }
win() { xdotool search --name "$ID" 2>/dev/null | tail -1; }
kc() { python3 /work/kc.py "$@"; }
case "$1" in
setup)
  Xvfb :89 -screen 0 1600x1000x24 >/work/xvfb.log 2>&1 &
  sleep 2
  eval "$(dbus-launch --sh-syntax)"; echo "export DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" > /work/dbus.env
  mkdir -p ~/.config/openbox && cp /work/rc.xml ~/.config/openbox/rc.xml
  openbox >/work/openbox.log 2>&1 &
  mkdir -p ~/.config/rustdesk
  printf "[options]\ninput-source = 'Input source 2'\n" > ~/.config/rustdesk/RustDesk_local.toml
  cp /work/srv.toml ~/.config/rustdesk/RustDesk2.toml
  sleep 1; log setup done ;;
connect)
  . /work/dbus.env
  $RD --connect "$ID" --password "$PW" >/work/client.log 2>&1 &
  log "connect $PEER via $BUILD ($RD)" ;;
peercfg) # keyboard_mode swap viewonly
  sed -i -e "/^keyboard_mode *=/d" -e "/^allow_swap_key *=/d" -e "/^view_only *=/d" "$F"
  sed -i "1i keyboard_mode = '$2'\nallow_swap_key = $3\nview_only = $4" "$F"
  grep -E "^(keyboard_mode|allow_swap_key|view_only)" "$F" | tr '\n' ' '; echo ;;
xkb)
  setxkbmap -layout us -option "" ${2:+-option $2}
  log "xkb options=${2:-none}: $(xmodmap -pke | grep -E '^keycode +(37|64|66|133) ' | awk '{print $2"="$4}' | tr '\n' ' ')" ;;
kill) pkill -9 -x rustdesk; sleep 2; log killed ;;
focus) w=$(win); wmctrl -s 0; xdotool windowactivate --sync "$w"; xdotool mousemove --window "$w" 700 450; log focus ;;
shot) w=$(win); xwd -id "$w" -out /work/s.xwd && convert xwd:/work/s.xwd "/work/shots/$2.png"; log "shot $2" ;;
click) w=$(win); xdotool mousemove --window "$w" $2 $3; sleep 0.3; xdotool click 1; sleep 0.5; xdotool mousemove --window "$w" 700 450; log "click $2 $3" ;;
wclick) w=$(win); W=$(xdotool getwindowgeometry "$w" | awk "/Geometry/{split(\$2,a,\"x\"); print a[1]}"); x=$(( W / 2 + $2 )); xdotool mousemove --window "$w" $x $3; sleep 0.4; xdotool click 1; log "click center$2 $3" ;;
wmove) w=$(win); W=$(xdotool getwindowgeometry "$w" | awk "/Geometry/{split(\$2,a,\"x\"); print a[1]}"); xdotool mousemove --window "$w" $(( W / 2 + $2 )) $3 ;;
src) grep -h input-source ~/.config/rustdesk/RustDesk_local.toml ;;
tbopen) "$0" wclick 0 57; sleep 1 ;;
is1) log "== IS1 Super held while switching to Input source 1 [$2]"; "$0" wclick 20 45; sleep 1; "$0" wmove 0 57; sleep 0.6
  log "Super down (pointer on toolbar)"; xdotool keydown super; sleep 0.4; "$0" wclick 0 57; sleep 1; "$0" wclick 68 129; sleep 1.2
  log "Super up"; xdotool keyup super; sleep 1.5; log "source now: $("$0" src)"; "$0" shot "$2-is1-up"
  "$0" key Escape; sleep 1.5
  for i in 1 2 3 4; do if [ $((i % 2)) = 1 ]; then log "crossing $i: in"; "$0" wmove 0 400; else log "crossing $i: out"; xdotool mousemove 5 5; fi; sleep 1.5; done
  "$0" shot "$2-is1-x4"
  log "== IS1 restore Input source 2 [$2]"; "$0" wclick 20 45; sleep 1; "$0" wclick 0 57; sleep 1; "$0" wclick 68 200; sleep 1.2; log "source now: $("$0" src)"
  xdotool mousemove 5 5; sleep 1; log "restore crossing: in"; "$0" wmove 0 400; sleep 2.5; "$0" shot "$2-is1-r1"
  log "restore crossing: out"; xdotool mousemove 5 5; sleep 1.2; log "restore crossing: in"; "$0" wmove 0 400; sleep 2; "$0" shot "$2-is1-r2"; log "== IS1 end [$2]" ;;
b1) log "== B1 both Win keys held, Super+1 [$2]"; log "Super_R down, Super_L down, 1 (W-1 -> desktop 2), both up there"; kc 134:d s:0.3 133:d s:0.4 10:t s:0.6 133:u s:0.2 134:u; sleep 1; "$0" back; sleep 3; "$0" shot "$2-b1-back"; "$0" key Escape; sleep 1; "$0" type "ab "; sleep 2; "$0" shot "$2-b1-typed"; log "== B1 cleanup [$2]"; "$0" key Escape; sleep 0.5; kc 133:t s:0.3 134:t; sleep 1.5; "$0" key Escape; sleep 1 ;;
b2) log "== B2 Super_R released in view, Super_L lost [$2]"; log "Super_L down, Super_R down, Super_R up, 1 (W-1 -> desktop 2), Super_L up there"; kc 133:d s:0.3 134:d s:0.3 134:u s:0.3 10:t s:0.6 133:u; sleep 1; "$0" back; sleep 3; "$0" shot "$2-b2-back"; "$0" key Escape; sleep 1; "$0" type "ab "; sleep 2; "$0" shot "$2-b2-typed"; log "== B2 cleanup [$2]"; "$0" key Escape; sleep 0.5; kc 133:t s:0.3 134:t; sleep 1.5; "$0" key Escape; sleep 1 ;;
lb1) log "== LB1 both Win keys held, Super+1 [$2]"; log "Super_R down, Super_L down, 1 (W-1 -> desktop 2), both up there"; kc 134:d s:0.3 133:d s:0.4 10:t s:0.6 133:u s:0.2 134:u; sleep 1; "$0" back; sleep 2; "$0" type "ab"; sleep 1.5; "$0" shot "$2-lb1" ;;
lb2) log "== LB2 Super_R released in view, Super_L lost [$2]"; log "Super_L down, Super_R down, Super_R up, 1 (W-1 -> desktop 2), Super_L up there"; kc 133:d s:0.3 134:d s:0.3 134:u s:0.3 10:t s:0.6 133:u; sleep 1; "$0" back; sleep 2; "$0" type "ab"; sleep 1.5; "$0" shot "$2-lb2" ;;
lclean) log "== cleanup: tap both Super keys in view, Return"; kc 133:t s:0.3 134:t; sleep 0.5; "$0" key Return; sleep 1 ;;
mark) log "== mark $2" ;;
superone) log "Super down"; xdotool keydown super; sleep 0.4; log "1 (W-1 -> desktop 2)"; xdotool key 1; sleep 0.6; log "Super up (to another window)"; xdotool keyup super; sleep 1 ;;
back) log "back to desktop 1"; wmctrl -s 0; sleep 0.5; w=$(win); xdotool mousemove --window "$w" 650 420; sleep 0.2; xdotool mousemove --window "$w" 700 450; log "pointer over image" ;;
key) shift; log "key $*"; xdotool key --delay 120 "$@" ;;
type) shift; log "type $*"; xdotool type --delay 120 "$*" ;;
leavein) log "pointer out and back"; xdotool mousemove 5 5; sleep 0.5; w=$(win); xdotool mousemove --window "$w" 700 450; sleep 0.3 ;;
s1) log "== S1 Super+1 [$2]"; "$0" superone; "$0" back; sleep 3; "$0" shot "$2-s1"; "$0" key Escape; sleep 1 ;;
s1r) log "== S1R right Super+1 [$2]"; log "Super_R down"; kc 134:d s:0.4 10:t s:0.6 134:u; sleep 1; "$0" back; sleep 3; "$0" shot "$2-s1r"; "$0" key Escape; sleep 1 ;;
s2) log "== S2 single Win [$2]"; "$0" key super; sleep 2.5; "$0" shot "$2-s2"; "$0" key Escape; sleep 1 ;;
s3) log "== S3 Win+R [$2]"; "$0" key super+r; sleep 2.5; "$0" shot "$2-s3"; "$0" key Escape; sleep 1 ;;
s4) log "== S4 Ctrl/Alt held across leave/enter [$2]"; xdotool keydown ctrl; "$0" leavein; xdotool keyup ctrl; "$0" type "c "; xdotool keydown alt; "$0" leavein; xdotool keyup alt; "$0" type "a "; sleep 1; "$0" shot "$2-s4" ;;
s5) log "== S5 type after Super+1 [$2]"; "$0" superone; "$0" back; sleep 2; "$0" key Escape; sleep 1; "$0" type "s5 "; sleep 1.5; "$0" shot "$2-s5" ;;
s6) log "== S6 Ctrl held, Ctrl+Super+1 [$2]"; xdotool keydown ctrl; "$0" superone; xdotool keyup ctrl; "$0" back; sleep 3; "$0" shot "$2-s6"; log "== S6 cleanup [$2]"; "$0" key super; sleep 1.5; "$0" key Escape; sleep 1 ;;
s7) log "== S7 Super held, pointer out and back [$2]"; xdotool keydown super; sleep 0.3; "$0" leavein; sleep 0.5; log "Super up (in window)"; xdotool keyup super; sleep 2; "$0" shot "$2-s7"; "$0" key Escape; sleep 1 ;;
s8) log "== S8 Win+E [$2]"; "$0" key super+e; sleep 4; "$0" shot "$2-s8"; "$0" key alt+F4; sleep 1.5 ;;
s9) log "== S9 Win+D twice [$2]"; "$0" key super+d; sleep 2.5; "$0" shot "$2-s9"; "$0" key super+d; sleep 2 ;;
s10) log "== S10 Super down in view, up outside, then type [$2]"; xdotool keydown super; sleep 0.3; log "pointer out"; xdotool mousemove 5 5; sleep 0.5; log "Super up (outside)"; xdotool keyup super; sleep 0.5; w=$(win); log "pointer in"; xdotool mousemove --window "$w" 700 450; sleep 1.5; "$0" type "s10 "; sleep 1.5; "$0" shot "$2-s10"; "$0" key Escape; sleep 1 ;;
s11) log "== S11 Shift+Super+Left [$2]"; log "Super down"; xdotool keydown super; sleep 0.2; log "Shift down"; xdotool keydown shift; sleep 0.3; log "Left (S-W-Left -> desktop 2)"; xdotool key Left; sleep 0.6; log "Shift, Super up (to another window)"; xdotool keyup shift; xdotool keyup super; sleep 1; "$0" back; sleep 3; "$0" shot "$2-s11"; "$0" key Escape; sleep 1 ;;
r) log "== R $2: physical keycode $3 (+1) [$4]"; kc $3:d s:0.4 10:t s:0.6 $3:u; sleep 1; "$0" back; sleep 3; "$0" shot "$4-r-$2"; "$0" key Escape; sleep 1.5; "$0" type "r "; sleep 1.5 ;;
ft) log "== FT $2 [$3]"; xdotool type --delay $2 "$(cat /work/ft.txt)"; xdotool key Return; sleep 1 ;;
t1) log "== T1 type text [$2]"; "$0" type "Hello World 123!"; sleep 1; "$0" key Return; sleep 1 ;;
t2) log "== T2 Ctrl/Alt/Shift combos [$2]"; "$0" key ctrl+x alt+x shift+x; sleep 0.5; "$0" key Return; sleep 1 ;;
esc) [ "$PEER" != linux ] && "$0" key Escape; true ;;
mleave) log "== ML $3 held across pointer leave, released outside [$4]"; kc $2:d; sleep 0.3; log "pointer out"; xdotool mousemove 5 5; sleep 0.5; log "$3 up (outside)"; kc $2:u; sleep 0.3; w=$(win); log "pointer in"; xdotool mousemove --window "$w" 700 450; sleep 1; "$0" esc; sleep 0.5; "$0" type "m"; sleep 1 ;;
mdesk) log "== MD $3 held across a desktop switch [$4]"; kc $2:d; sleep 0.3; log "desktop 2 (focus lost)"; wmctrl -s 1; sleep 0.6; log "$3 up (other desktop)"; kc $2:u; sleep 0.5; "$0" back; sleep 1.5; "$0" esc; sleep 0.5; "$0" type "m"; sleep 1 ;;
ls1) log "== LS1 Super+1 then type [$2]"; "$0" superone; "$0" back; sleep 2; "$0" type "ab"; sleep 1.5 ;;
ls1r) log "== LS1R right Super+1 then type [$2]"; log "Super_R down"; kc 134:d s:0.4 10:t s:0.6 134:u; sleep 1; "$0" back; sleep 2; "$0" type "ab"; sleep 1.5 ;;
other) xdotool search --name '^other$' >/dev/null || { setsid xterm -geometry 30x4+1250+880 -title other -e sleep 86400 </dev/null >/dev/null 2>&1 & sleep 1.5; }; log "other window $(xdotool search --name '^other$' | tail -1)" ;;
pclean) log "== cleanup: tap Ctrl Shift Alt in view, Return"; w=$(win); xdotool windowactivate --sync "$w"; xdotool mousemove --window "$w" 700 450; kc 37:t s:0.2 50:t s:0.2 64:t; sleep 0.5; "$0" key Return; sleep 1 ;;
pa) log "== PA Alt then Ctrl held across a desktop switch [$2]"; kc 64:d s:0.3 37:d; sleep 0.3; log "desktop 2 (pointer leaves)"; wmctrl -s 1; sleep 0.6; log "Ctrl, Alt up (other desktop)"; kc 37:u s:0.1 64:u; sleep 0.5; "$0" back; sleep 1.5; "$0" type "m"; sleep 1 ;;
pc) log "== PC Ctrl then Shift held across a desktop switch [$2]"; kc 37:d s:0.3 50:d; sleep 0.3; log "desktop 2 (pointer leaves)"; wmctrl -s 1; sleep 0.6; log "Shift, Ctrl up (other desktop)"; kc 50:u s:0.1 37:u; sleep 0.5; "$0" back; sleep 1.5; "$0" type "m"; sleep 1 ;;
pb) log "== PB Ctrl held, keyboard focus moved to another window, pointer stays on the image [$2]"; o=$(xdotool search --name '^other$' | tail -1); kc 37:d; sleep 0.3; log "focus other window"; xdotool windowactivate --sync "$o"; sleep 0.6; log "active: $(xdotool getactivewindow getwindowname | cut -c1-12 | sed -E 's/[0-9]{6,}/<id>/')"; log "Ctrl up (other window focused)"; kc 37:u; sleep 0.5; log "focus back (pointer never left)"; xdotool windowactivate --sync "$(win)"; sleep 1; log "active: $(xdotool getactivewindow getwindowname | cut -c1-12 | sed -E 's/[0-9]{6,}/<id>/')"; "$0" type "m"; sleep 1 ;;
pk) log "== PK grp:alts_toggle: tap Alt in view, then click the peer [$2]"; setxkbmap -layout us,de -option grp:alts_toggle; sleep 0.5; kc 64:t; sleep 0.8; log "peer xi2 on"; touch /work/xi2.on; sleep 1.5; w=$(win); log "click"; xdotool click 1; sleep 1.2; log "type m"; "$0" type "m"; sleep 1; rm -f /work/xi2.on; sleep 1.5; setxkbmap -layout us -option ""; log "xkb restored" ;;
is) printf "[options]\ninput-source = 'Input source %s'\n" "$2" > ~/.config/rustdesk/RustDesk_local.toml; log "local input source $2" ;;
fb) log "== FB $3 held, keyboard focus moved to another window, released there, pointer stays on the image [$4]"; o=$(xdotool search --name '^other$' | tail -1); kc $2:d; sleep 0.3; log "focus other window"; xdotool windowactivate --sync "$o"; sleep 0.6; log "$3 up (other window focused)"; kc $2:u; sleep 0.5; log "focus back (pointer never left)"; xdotool windowactivate --sync "$(win)"; sleep 1; "$0" type "m"; sleep 1 ;;
fh) log "== FH $3 held through a focus round trip, m while still held [$4]"; o=$(xdotool search --name '^other$' | tail -1); kc $2:d; sleep 0.3; log "focus other window"; xdotool windowactivate --sync "$o"; sleep 0.6; log "focus back, $3 still held"; xdotool windowactivate --sync "$(win)"; sleep 1; log "m while $3 held"; kc 58:t; sleep 0.5; log "$3 up"; kc $2:u; sleep 1 ;;
atab) log "== AT Alt+Tab to the other window, back by script, then m [$2]"; kc 64:d s:0.3 23:t s:0.4 64:u; sleep 0.8; log "active: $(xdotool getactivewindow getwindowname | cut -c1-12)"; log "focus back (pointer never left)"; xdotool windowactivate --sync "$(win)"; sleep 1; "$0" type "m"; sleep 1 ;;
satab) log "== SAT Shift+Alt+Tab to the other window, Alt released first, back by script, then m [$2]"; kc 50:d s:0.2 64:d s:0.3 23:t s:0.4 64:u s:0.1 50:u; sleep 0.8; log "active: $(xdotool getactivewindow getwindowname | cut -c1-12)"; log "focus back (pointer never left)"; xdotool windowactivate --sync "$(win)"; sleep 1; "$0" type "m"; sleep 1 ;;
satab2) log "== SAT2 Shift+Alt+Tab to the other window, Shift released first, back by script, then m [$2]"; kc 50:d s:0.2 64:d s:0.3 23:t s:0.4 50:u s:0.1 64:u; sleep 0.8; log "active: $(xdotool getactivewindow getwindowname | cut -c1-12)"; log "focus back (pointer never left)"; xdotool windowactivate --sync "$(win)"; sleep 1; "$0" type "m"; sleep 1 ;;
pbc) log "== PBC Ctrl held, focus moved away, released there; back, then a plain click [$2]"; o=$(xdotool search --name '^other$' | tail -1); kc 37:d; sleep 0.3; log "focus other window"; xdotool windowactivate --sync "$o"; sleep 0.6; log "Ctrl up (other window focused)"; kc 37:u; sleep 0.5; log "focus back (pointer never left)"; xdotool windowactivate --sync "$(win)"; sleep 1; log "plain click"; xdotool click 1; sleep 1 ;;
lc) log "== LC Ctrl held, focus moved away, released there; back, first key Ctrl, Ctrl+click, then plain click [$2]"; o=$(xdotool search --name '^other$' | tail -1); kc 37:d; sleep 0.3; log "focus other window"; xdotool windowactivate --sync "$o"; sleep 0.6; log "Ctrl up (other window focused)"; kc 37:u; sleep 0.5; log "focus back (pointer never left)"; xdotool windowactivate --sync "$(win)"; sleep 1; log "Ctrl down"; kc 37:d; sleep 0.4; log "Ctrl+click"; xdotool click 1; sleep 0.4; log "Ctrl up"; kc 37:u; sleep 0.8; log "plain click"; xdotool click 1; sleep 1 ;;
wclean) log "== cleanup: tap Ctrl Shift Alt in view, Esc Esc"; w=$(win); xdotool windowactivate --sync "$w"; xdotool mousemove --window "$w" 700 450; kc 37:t s:0.2 50:t s:0.2 64:t; sleep 0.5; "$0" key Escape Escape; sleep 1 ;;
*) echo "usage"; exit 1 ;;
esac
