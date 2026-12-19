#!/bin/bash
# R6: rerun the fix build's A3 and B sets (in R5 neither connection reached the peer).
cd ~/rd-e2e-altgr; P=./p.sh
pclear() { $P exec apeer bash -c 'export DISPLAY=:97; setxkbmap -layout de; t=$(readlink /proc/$(pgrep -f "^python3 /peer/typed.py" | head -1)/fd/1); printf "\033c" > $t'; }
pshot() { $P exec apeer bash -c "export DISPLAY=:97; import -window root /work/shots/peer-$1.png"; echo "$(date -u +%T.%3N) peer shot $1" >> work/steps.log; }
echo "$(date -u +%T.%3N) === R6" >> work/steps.log
sleep 20
pclear; $P exec -e ONLY_A3=1 actl node /work/drive.mjs f 3 2>&1 | grep -E "== build|== done"; cp work/shots/f-connected.png work/shots/f-connected-a3.png; pshot f-A3
sleep 20
pclear; $P exec actl bash -c "export DISPLAY=:98; setxkbmap -layout us -option lv3:lalt_switch"
$P exec -e ONLY_B=1 actl node /work/drive.mjs f 3 2>&1 | grep -E "== done|ctl "; cp work/shots/f-connected.png work/shots/f-connected-b.png
$P exec actl bash -c "export DISPLAY=:98; setxkbmap -layout de -option ''"; pshot f-B
echo RUN6-DONE
