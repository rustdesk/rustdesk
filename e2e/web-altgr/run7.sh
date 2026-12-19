#!/bin/bash
# R7: fix build B set, retried until the peer logs a new connection (the web client sometimes stays on its home page).
cd ~/rd-e2e-altgr; P=./p.sh
pclear() { $P exec apeer bash -c 'export DISPLAY=:97; setxkbmap -layout de; t=$(readlink /proc/$(pgrep -f "^python3 /peer/typed.py" | head -1)/fd/1); printf "\033c" > $t'; }
pshot() { $P exec apeer bash -c "export DISPLAY=:97; import -window root /work/shots/peer-$1.png"; echo "$(date -u +%T.%3N) peer shot $1" >> work/steps.log; }
opened() { $P exec apeer bash -c 'grep -ac "Connection opened" /home/ubuntu/.local/share/logs/RustDesk/server/rustdesk_rCURRENT.log'; }
b=${1:-f}; set=${2:-B}
for try in 1 2 3; do
  n0=$(opened); sleep 15
  echo "$(date -u +%T.%3N) === R7 $b $set try $try" >> work/steps.log
  pclear
  if [ $set = B ]; then $P exec actl bash -c "export DISPLAY=:98; setxkbmap -layout us -option lv3:lalt_switch"; $P exec -e ONLY_B=1 actl node /work/drive.mjs $b 3 2>&1 | grep -E "== done"
  else $P exec -e ONLY_A3=1 actl node /work/drive.mjs $b 3 2>&1 | grep -E "== done"; fi
  $P exec actl bash -c "export DISPLAY=:98; setxkbmap -layout de -option ''"
  n1=$(opened); echo "try $try: connections $n0 -> $n1"
  if [ "$n1" -gt "$n0" ]; then pshot $b-$set; break; fi
  echo "$(date -u +%T.%3N) R7 try $try did not connect" >> work/steps.log
done
echo RUN7-DONE
