#!/bin/bash
# f1.sh <label>: Ctrl held while another window takes focus (pointer stays on the image), focus back, then a.
export DISPLAY=:89 HOME=/home/ubuntu
PEER=$(cat /work/peername); read -r ID PW < /work/cred-$PEER.txt
log() { echo "$(date -u +%H:%M:%S.%3N) $*" | tee -a /work/steps.log; }
w=$(xdotool search --name "$ID" 2>/dev/null | tail -1)
xt=$(xdotool search --class f1term 2>/dev/null | tail -1)
if [ -z "$xt" ]; then setsid xterm -class f1term -geometry 30x5+1300+900 >/dev/null 2>&1 < /dev/null & sleep 1.5; xt=$(xdotool search --class f1term 2>/dev/null | tail -1); fi
xdotool windowactivate --sync "$w"; xdotool mousemove --window "$w" 700 450; sleep 0.6
log "== F1 Ctrl held while another window takes focus, back, a [$1] xterm=${xt:+yes}"
xdotool keydown ctrl; sleep 0.4
xdotool windowactivate --sync "$xt"; sleep 0.8
xdotool windowactivate --sync "$w"; sleep 0.8
xdotool key a; sleep 0.3
xdotool keyup ctrl; sleep 0.5
xdotool key Return; sleep 1
