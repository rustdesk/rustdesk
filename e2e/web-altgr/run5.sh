#!/bin/bash
# R5: web builds m (master) and f (fix) vs the Linux peer; peer typed window cleared before each set, shot after.
cd ~/rd-e2e-altgr; P=./p.sh
pclear() { $P exec apeer bash -c 'export DISPLAY=:97; setxkbmap -layout de; t=$(readlink /proc/$(pgrep -f "^python3 /peer/typed.py" | head -1)/fd/1); printf "\033c" > $t'; }
pshot() { $P exec apeer bash -c "export DISPLAY=:97; import -window root /work/shots/peer-$1.png"; echo "$(date -u +%T.%3N) peer shot $1" >> work/steps.log; }
: > work/typed.log; echo "=== R5 $(date -u +%T)" >> work/steps.log
for b in m f; do
  pclear; $P exec -e ONLY_A3=1 actl node /work/drive.mjs $b 3 2>&1 | grep -E "== build|== done"; pshot $b-A3
  pclear; $P exec actl bash -c "export DISPLAY=:98; setxkbmap -layout us -option lv3:lalt_switch"
  $P exec -e ONLY_B=1 actl node /work/drive.mjs $b 3 2>&1 | grep -E "== done|ctl "
  $P exec actl bash -c "export DISPLAY=:98; setxkbmap -layout de -option ''"; pshot $b-B
  pclear; $P exec actl node /work/drive.mjs $b 2 2>&1 | grep -E "== done"; pshot $b-A
done
wc -l work/typed.log; echo RUN5-DONE
