#!/bin/bash
# ctl.sh <cmd> ...: Flutter controller on Xvfb :99 (container ctl), driven with xdotool.
export DISPLAY=:99 HOME=/home/ubuntu
[ -f /work/dbus.env ] && . /work/dbus.env
RD=/usr/share/rustdesk/rustdesk
PW=$(cat /work/pw)
ipof() { case $1 in A) echo 10.89.17.11;; B) echo 10.89.17.12;; C) echo 10.89.17.13;; esac; }
log() { echo "$(date -u +%H:%M:%S.%3N) $*" | tee -a /work/steps.log; }
winof() { wmctrl -l | grep -E " $(ipof $1)(@[a-z0-9]+)? - (Remote Desktop|View Camera) - " | awk '{print $1}' | tail -1; }
case "$1" in
setup)
  Xvfb :99 -screen 0 2600x1000x24 >/work/xvfb.log 2>&1 &
  sleep 2
  eval "$(dbus-launch --sh-syntax)"; echo "export DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" > /work/dbus.env
  setsid openbox >/work/openbox.log 2>&1 </dev/null &
  mkdir -p ~/.config/rustdesk /work/out /work/shots
  printf "[options]\ncustom-rendezvous-server = '127.0.0.1'\n" > ~/.config/rustdesk/RustDesk2.toml
  printf "[options]\nenable-open-new-connections-in-tabs = 'N'\n" > ~/.config/rustdesk/RustDesk_local.toml
  sleep 1; log "setup done" ;;
connect) # connect <A|B> [camera]
  ip=$(ipof $2); mode=--connect; [ "$3" = camera ] && mode=--view-camera
  setsid $RD $mode $ip --password "$PW" >>/work/client-$2.log 2>&1 </dev/null &
  log "connect $2 ($ip) $mode" ;;
wins) wmctrl -lpG ;;
x) shift; eval "$@" ;;
place) # place <A|B> <x>: put the session window at x,0
  w=$(winof $2); xdotool windowmove "$w" $3 0; log "place $2 win=$w x=$3" ;;
click) # click <A|B> <x> <y> [label]: window-relative click, pointer parked on the root afterwards
  w=$(winof $2); xdotool windowactivate --sync "$w" 2>/dev/null; xdotool mousemove --window "$w" $3 $4; sleep 0.4; xdotool click 1; sleep 0.3; xdotool mousemove 2590 990; log "click $2 ($3,$4) $5" ;;
shot) w=$(winof $2); xwd -id "$w" -out /tmp/s.xwd && convert xwd:/tmp/s.xwd "/work/shots/$3.png" && log "shot $3 ($2)" ;;
shotw) xwd -id "$2" -out /tmp/s.xwd && convert xwd:/tmp/s.xwd "/work/shots/$3.png" && log "shot $3 (win $2)" ;;
answer) echo "$2" > /work/zenity.answer; log "zenity answer $2" ;;
check) f=$2; if [ -f "$f" ]; then s=$(stat -c %s "$f"); if [ "$s" -gt 0 ]; then m=$(convert "$f" -alpha off -resize 1x1\! -format '%[pixel:p{0,0}]' info: 2>&1); d=$(identify -format '%wx%h' "$f" 2>&1); else m=empty; d=-; fi; log "check $f: size=$s dims=$d mean_rgb=$m"; else log "check $f: no file"; fi ;;
px) # px <A|B> <x> <y>: colour of one window pixel
  w=$(winof $2); xwd -id "$w" -out /tmp/p.xwd && convert xwd:/tmp/p.xwd -format "%[pixel:p{$3,$4}]" info: ;;
tb) # tb <A|B> <ctlx>: expand the session toolbar if the blue Control Actions icon is not shown
  c=$("$0" px $2 $(( $3 - 8 )) 50)
  if [[ "$c" =~ srgb\(([0-9]+),([0-9]+),([0-9]+)\) ]] && [ "${BASH_REMATCH[1]}" -ge 30 ] && [ "${BASH_REMATCH[1]}" -le 60 ] && [ "${BASH_REMATCH[2]}" -ge 120 ] && [ "${BASH_REMATCH[2]}" -le 160 ] && [ "${BASH_REMATCH[3]}" -gt 240 ]; then log "toolbar $2 shown ($c)"
  else log "toolbar $2 collapsed ($c), expanding"; "$0" click $2 670 45 chevron; sleep 1.2; c=$("$0" px $2 $(( $3 - 8 )) 50); log "toolbar $2 now $c"; fi ;;
kill) pkill -9 -x rustdesk; rm -f /work/zenity.answer /work/zenity.open; sleep 2; log killed ;;
*) echo usage; exit 1 ;;
esac
