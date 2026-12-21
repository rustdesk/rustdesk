#!/bin/bash
# plan.sh <case>: e2e of the two screenshot fixes (PR fix/r17407-followups), run on ovh-da1 in ~/fixshot-e2e after
# setup.sh <m|f>. The fake zenity stands in for the person answering the Save As dialog that file_picker opens on
# Linux: it stays open until the driver writes a path (or CANCEL) to /work/zenity.answer.
# Cases: c16 (Take screenshot on the 16-bit host C), c0 (session A alone: Save as, then Copy to clipboard),
#   c2 (A's Save As open while B's screenshot of a display just removed on host B fails; DELAY=<ms> netem on host B).
cd ~/fixshot-e2e
E="./p.sh exec fixshot-ctl /work/ctl.sh"
HB="./p.sh exec fixshot-hostb"; HBR="./p.sh exec --user root fixshot-hostb"
# Window-relative positions (session window 1300x740). A and C have one display, B two (toolbar shifts by the 1|2 buttons).
A_CTL="577 57"; A_TAKE="624 409"; B_CTL="621 57"; B_TAKE="668 409"; B_MON2="579 57"; B_DISP2="583 102"
SAVE="510 427"; COPY="661 427"; CANCEL="800 427"
mark() { $E x "log '== $*'"; }
srv() { # srv <hosta|hostb|hostc> <label>: is that host's --server alive, and did it panic
  n=$(./p.sh exec fixshot-$1 sh -c 'pgrep -f -x "/usr/share/rustdesk/rustdesk --server" | wc -l')
  p=$(./p.sh exec fixshot-$1 sh -c 'grep -m1 -A1 panicked /work/server.log | tr "\n" " " | tr -d "<>\047"')
  $E x "log '$1 $2: --server processes=$n panic=[${p:-none}]'"; }
take() { # take <A|B|C>: Control Actions -> Take screenshot (checks that the menu is open before clicking the item)
  if [ $1 = B ]; then ctl=$B_CTL; item=$B_TAKE; probe="794 300"; x=621; else ctl=$A_CTL; item=$A_TAKE; probe="750 300"; x=577; fi
  $E tb $1 $x
  for try in 1 2; do
    $E click $1 $ctl control-actions; sleep 1.2
    c=$($E px $1 $probe); [ "$c" = "srgb(255,255,255)" ] && break
    $E x "log 'menu $1 not open ($c), retry'"
  done
  $E click $1 $item take-screenshot; }
waitzen() { for i in $(seq 1 50); do [ -f work/ctl/zenity.open ] && { $E x "log 'zenity is open (Save As dialog of the controller)'"; return 0; }; sleep 0.2; done; $E x "log 'zenity did not open'"; return 1; }
restart() { $E kill >/dev/null; rm -f work/ctl/zenity.answer work/ctl/zenity.open; }
case "$1" in
c16) mark "C16: 16-bit host C alone, Take screenshot -> Save as"
  restart; srv hostc before
  $E connect C; sleep 14; $E place C 0; sleep 1; $E tb C 577; $E shot C c16-0
  take C; sleep 5; $E shot C c16-1-after-take; srv hostc after-take
  $E x "log 'C pixel at the Save as button (blue = screenshot dialog): $($E px C 510 427)'"
  $E click C $SAVE save-as
  if waitzen; then $E answer /work/out/c16-C.png; sleep 2; $E check /work/out/c16-C.png; fi
  $E shot C c16-2-after; srv hostc end ;;
c0) mark "C0 ordinary: session A alone, Take screenshot -> Save as, then Take screenshot -> Copy to clipboard"
  restart; $E connect A; sleep 14; $E place A 0; sleep 1; $E tb A 577; $E shot A c0-0
  take A; sleep 3; $E shot A c0-1-dialog
  $E click A $SAVE save-as
  if waitzen; then $E answer /work/out/c0-A.png; sleep 2; $E check /work/out/c0-A.png; fi
  $E shot A c0-2-after
  $E x "xclip -selection clipboard -i </dev/null; log 'clipboard reset'"
  take A; sleep 3; $E shot A c0-3-dialog
  $E click A $COPY copy-to-clipboard; sleep 2
  $E clip /work/out/c0-clip.png; $E shot A c0-4-after; srv hosta end ;;
c2) mark "C2: A Save As open, B screenshot of a display unplugged on host B fails, then A saves"
  restart
  $E connect A; sleep 12; $E connect B; sleep 14
  $E place A 0; $E place B 1300; sleep 1
  $E tb A 577; $E tb B 621; sleep 0.5; $E shot A c2-0A; $E shot B c2-0B
  $E tb B 621; $E click B $B_MON2 monitor-menu; sleep 1; $E click B $B_DISP2 display-2; sleep 3; $E shot B c2-1B-display2
  $E x "log 'B shows display 2: centre pixel $($E px B 650 600)'"
  take A; sleep 3; $E shot A c2-2A-dialog
  $E click A $SAVE save-as; waitzen
  $HBR tc qdisc add dev eth0 root netem delay ${DELAY:-8000}ms; $E x "log 'host B: egress delay ${DELAY:-8000} ms'"
  $HB env DISPLAY=:99 xrandr --delmonitor B-1; $E x "log 'host B: monitor B-1 (display 2) removed'"
  sleep 0.8
  take B; $E x "log 'B request sent while the controller still shows display 2'"
  for i in $(seq -w 1 $(( ${DELAY:-8000} / 1000 + 6 ))); do $E shot B c2-r$i >/dev/null; sleep 0.7; done
  $E shot B c2-3B-reply
  $E x "log 'B error box pixel (white = box shown): $($E px B 650 400)'"
  $E answer /work/out/c2-A.png; sleep 2; $E check /work/out/c2-A.png; $E shot A c2-4A-after
  $HBR tc qdisc del dev eth0 root; $HB env DISPLAY=:99 xrandr --setmonitor B-1 1280/339x800/212+1280+0 none
  $E x "log 'host B: delay removed, monitor B-1 restored'"; srv hostb end ;;
esac
echo "PLAN-DONE $1"
