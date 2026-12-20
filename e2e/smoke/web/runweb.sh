#!/bin/bash
# runweb.sh: web client smoke sets vs the Linux peer (both sides German layout), retried until the peer logs a new connection.
cd ~/rd-e2e-smoke; P=./p.sh
opened() { $P exec lpeer bash -c 'grep -ac "Connection opened" /home/ubuntu/.local/share/logs/RustDesk/server/rustdesk_rCURRENT.log'; }
$P exec lpeer bash -c 'export DISPLAY=:87; setxkbmap -layout de; setxkbmap -query | grep layout'
for set in TA3 B A; do
  for try in 1 2 3; do
    n0=$(opened); sleep 5
    echo "$(date -u +%T.%3N) === web $set try $try" >> work/steps.log
    case $set in
      TA3) $P exec wctl bash -c "export DISPLAY=:88; setxkbmap -layout de -option ''"; $P exec -e TYPING=1 -e ONLY_A3=1 wctl node /work/web/drive.mjs m 3 2>&1 | grep -E "== build|== done|rror" ;;
      B) $P exec wctl bash -c "export DISPLAY=:88; setxkbmap -layout us -option lv3:lalt_switch"; $P exec -e ONLY_B=1 wctl node /work/web/drive.mjs m 3 2>&1 | grep -E "== done|ctl |rror" ;;
      A) $P exec wctl bash -c "export DISPLAY=:88; setxkbmap -layout de -option ''"; $P exec wctl node /work/web/drive.mjs m 2 2>&1 | grep -E "== done|rror" ;;
    esac
    n1=$(opened); echo "web $set try $try: connections $n0 -> $n1"
    [ "$n1" -gt "$n0" ] && break
    echo "$(date -u +%T.%3N) web $set try $try did not connect" >> work/steps.log
  done
done
$P exec wctl bash -c "export DISPLAY=:88; setxkbmap -layout de -option ''"
echo RUNWEB-DONE
