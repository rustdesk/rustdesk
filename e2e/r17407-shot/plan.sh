#!/bin/bash
# plan.sh <case>: PR #17407 follow-up S1 (controller-wide screenshot buffer), run on ovh-da1 against master nightly.
# Setup (all under ~/rd-r17407-shot): ./p.sh build -t shot -f img/Containerfile img  (img/ = Containerfile, loginctl,
#   zenity, rustdesk.deb); network shotnet 10.89.17.0/24; containers hosta .11 (host.sh "HOST A" red), hostb .12
#   (host2.sh: two RandR monitors, blue / green, --cap-add NET_ADMIN for netem), ctl .20 (ctl.sh setup); all
#   --userns=keep-id --user 1000:1000 with work/<name> on /work and the same random password in work/<name>/pw.
# The fake zenity stands in for the person answering the Save As dialog that file_picker opens on Linux: the dialog
# stays open until the driver writes a path (or CANCEL) to /work/zenity.answer.
# Cases: c0 control (A alone), c1 claim (b), c2 claim (a) (DELAY=<ms> netem on host B widens the unplug race),
#   c3 cancel in B while A's Save As is open.
cd ~/rd-r17407-shot
E="./p.sh exec ctl /work/ctl.sh"
HB="./p.sh exec hostb"; HBR="./p.sh exec --user root hostb"
# Window-relative positions (session window 1300x740). A has one display, B two (toolbar shifts by the 1|2 buttons).
A_CTL="577 57"; A_TAKE="624 409"; B_CTL="621 57"; B_TAKE="668 409"; B_MON2="579 57"; B_DISP2="583 102"
SAVE="510 427"; CANCEL="800 427"
mark() { $E x "log '== $*'"; }
take() { # take <A|B>: Control Actions -> Take screenshot (checks that the menu is open before clicking the item)
  if [ $1 = A ]; then ctl=$A_CTL; item=$A_TAKE; probe="750 300"; else ctl=$B_CTL; item=$B_TAKE; probe="794 300"; fi
  if [ $1 = A ]; then $E tb A 577; else $E tb B 621; fi
  for try in 1 2; do
    $E click $1 $ctl control-actions; sleep 1.2
    c=$($E px $1 $probe); [ "$c" = "srgb(255,255,255)" ] && break
    $E x "log 'menu $1 not open ($c), retry'"
  done
  $E click $1 $item take-screenshot; }
waitzen() { for i in $(seq 1 50); do [ -f work/ctl/zenity.open ] && { $E x "log 'zenity is open (Save As dialog of the controller)'"; return 0; }; sleep 0.2; done; $E x "log 'zenity did not open'"; return 1; }
fresh() { # restart the controller with session A and session B
  $E kill >/dev/null; rm -f work/ctl/zenity.answer work/ctl/zenity.open
  $E connect A; sleep 12; $E connect B; sleep 14
  $E place A 0; $E place B 1300; sleep 1
  $E tb A 577; $E tb B 621; sleep 0.5; $E shot A $1-0A; $E shot B $1-0B; }
case "$1" in
c0) mark "C0 control: session A alone, Take screenshot -> Save as"
  fresh c0
  take A; sleep 3; $E shot A c0-1A-dialog
  $E click A $SAVE save-as; waitzen
  $E answer /work/out/c0-A.png; sleep 2; $E check /work/out/c0-A.png; $E shot A c0-2A-after ;;
c1) mark "C1 claim (b): A Save As open, B screenshot succeeds, then A saves"
  fresh c1
  take A; sleep 3; $E shot A c1-1A-dialog
  $E click A $SAVE save-as; waitzen
  take B; sleep 3; $E shot B c1-2B-dialog
  $E answer /work/out/c1-A.png; sleep 2; $E check /work/out/c1-A.png; $E shot A c1-3A-after
  $E click B $SAVE save-as; waitzen
  $E answer /work/out/c1-B.png; sleep 2; $E check /work/out/c1-B.png; $E shot B c1-4B-after ;;
c2) mark "C2 claim (a): A Save As open, B screenshot of a display unplugged on host B fails, then A saves"
  fresh c2
  $E tb B 621; $E click B $B_MON2 monitor-menu; sleep 1; $E click B $B_DISP2 display-2; sleep 3; $E shot B c2-1B-display2
  $E x "log 'B shows display 2: centre pixel $($E px B 650 600)'"
  take A; sleep 3; $E shot A c2-2A-dialog
  $E click A $SAVE save-as; waitzen
  $HBR tc qdisc add dev eth0 root netem delay ${DELAY:-5000}ms; $E x "log 'host B: egress delay ${DELAY:-5000} ms'"
  $HB env DISPLAY=:99 xrandr --delmonitor B-1; $E x "log 'host B: monitor B-1 (display 2) removed'"
  sleep 0.8
  take B; $E x "log 'B request sent while the controller still shows display 2'"
  for i in $(seq -w 1 $(( ${DELAY:-5000} / 1000 + 6 ))); do $E shot B c2-r$i >/dev/null; [ -s work/ctl/out/c2-probe ] || true; sleep 0.7; done
  $E shot B c2-3B-reply
  $E answer /work/out/c2-A.png; sleep 2; $E check /work/out/c2-A.png; $E shot A c2-4A-after
  $HBR tc qdisc del dev eth0 root; $HB env DISPLAY=:99 xrandr --setmonitor B-1 1280/339x800/212+1280+0 none
  $E x "log 'host B: delay removed, monitor B-1 restored'" ;;
c3) mark "C3 cancel: A Save As open, B screenshot succeeds and B cancels, then A saves"
  fresh c3
  take A; sleep 3; $E shot A c3-1A-dialog
  $E click A $SAVE save-as; waitzen
  take B; sleep 3; $E shot B c3-2B-dialog
  $E click B $CANCEL cancel; sleep 1
  $E answer /work/out/c3-A.png; sleep 2; $E check /work/out/c3-A.png; $E shot A c3-3A-after ;;
esac
echo "PLAN-DONE $1"
