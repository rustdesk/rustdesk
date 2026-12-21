#!/bin/bash
# plan-blur.sh <pr|base> <x11|wl|is1|init>: Linux controller -> Linux peer, focus-loss release scenarios.
cd ~/rd-e2e-blur
E="./p.sh exec ctl /work/ctl.sh"; W="./p.sh exec ctl /work/wl.sh"
B=$1; S=$2; echo $B > work/build
fresh() { $E kill >/dev/null; $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2; }
case $S in
init) $E kill >/dev/null; $E is 2; fresh; $E shot init-$B; $E kill ;;
x11) $W kill >/dev/null 2>&1; $E is 2 >/dev/null; $E xkb "" >/dev/null; $E peercfg map false false >/dev/null; $E other >/dev/null
  fresh; $E mark "x11 $B"
  for i in 1 2; do $E pb x11-$B-$i; $E pclean; $E fb 50 Shift x11-$B-$i; $E pclean; $E fb 64 Alt x11-$B-$i; $E pclean; $E atab x11-$B-$i; $E pclean; done
  $E fh 37 Ctrl x11-$B; $E pclean; $E t1 x11-$B; $E t2 x11-$B; $E pa x11-$B; $E pclean; $E pc x11-$B; $E pclean; $E t1 x11-$B-end; $E kill >/dev/null ;;
is1) $W kill >/dev/null 2>&1; $E is 1 >/dev/null; $E peercfg map false false >/dev/null; $E other >/dev/null
  fresh; $E mark "x11 IS1 $B"
  for i in 1 2; do $E pb is1-$B-$i; $E pclean; done; $E t1 is1-$B; $E t2 is1-$B; $E kill >/dev/null; $E is 2 >/dev/null ;;
wl) $E kill >/dev/null; $W kill >/dev/null 2>&1; $E peercfg map false false >/dev/null
  $W connect >/dev/null; sleep 25; $W focus >/dev/null; sleep 1; $W other >/dev/null; $W lfocus >/dev/null; $W mark "wl $B"
  for i in 1 2; do $W pb wl-$B-$i; $W pclean; $W fb 42 Shift wl-$B-$i; $W pclean; $W fb 56 Alt wl-$B-$i; $W pclean; $W atab wl-$B-$i; $W pclean; done
  $W fh 29 Ctrl wl-$B; $W pclean; $W tt wl-$B; $W tc wl-$B; $W pa wl-$B; $W pclean; $W pc wl-$B; $W pclean; $W tt wl-$B-end
  $W kill >/dev/null; ./p.sh exec ctl pkill -x foot ;;
clk) $W kill >/dev/null 2>&1; $E is 2 >/dev/null; $E other >/dev/null; ./p.sh exec -d lpeer bash -c 'pgrep -f xi2log >/dev/null || python3 /work/xi2log.py'
  for m in map legacy translate; do $E peercfg $m false false >/dev/null; fresh; $E mark "clk $B $m"
    for i in 1 2; do $E pbc clk-$B-$m-$i; $E pclean; $E lc clk-$B-$m-$i; $E pclean; done; done
  $E kill >/dev/null; $E peercfg map false false >/dev/null ;;
win) echo v145 > work/peername; $W kill >/dev/null 2>&1; $E is 2 >/dev/null; $E other >/dev/null
  fresh; $E peercfg map false false; fresh; $E mark "win $B"
  for i in 1 2; do $E pb win-$B-$i; $E wclean; $E pbc win-$B-$i; $E wclean; $E fb 50 Shift win-$B-$i; $E wclean; $E fb 64 Alt win-$B-$i; $E wclean; $E atab win-$B-$i; $E wclean; done
  $E t1 win-$B; $E kill >/dev/null; echo linux > work/peername ;;
winx) echo v145 > work/peername; $W kill >/dev/null 2>&1; $E is 2 >/dev/null; $E other >/dev/null
  for cfg in "map true" "legacy false" "translate false"; do set -- $cfg
    fresh; $E peercfg $1 $2 false; fresh; $E mark "winx $B $1 swap=$2"
    for i in 1 2; do $E atab winx-$B-$1-$2-$i; $E wclean; done
    $E fb 64 Alt winx-$B-$1-$2; $E wclean; $E t1 winx-$B-$1-$2; $E wclean
  done
  $E kill >/dev/null; echo linux > work/peername ;;
winloop) echo v145 > work/peername; $W kill >/dev/null 2>&1; $E is 2 >/dev/null; $E other >/dev/null
  fresh; $E peercfg map false false; fresh; $E mark "winloop $B"
  for i in $(seq 1 10); do $E atab winloop-$B-$i; $E wclean; done
  $E kill >/dev/null; echo linux > work/peername ;;
wsat) echo v145 > work/peername; $W kill >/dev/null 2>&1; $E is 2 >/dev/null; $E other >/dev/null
  fresh; $E peercfg map false false; fresh; $E mark "wsat $B"
  for i in 1 2 3 4; do $E satab wsat-$B-$i; $E wclean; $E satab2 wsat-$B-$i; $E wclean; $E atab wsat-$B-$i; $E wclean; done
  $E kill >/dev/null; echo linux > work/peername ;;
typ) echo linux > work/peername; $W kill >/dev/null 2>&1; $E is 2 >/dev/null; $E xkb "" >/dev/null; $E peercfg map false false >/dev/null; $E other >/dev/null
  fresh; $E mark "typ $B"
  for i in $(seq 1 6); do $E t1 typ-$B-$i; done
  $E kill >/dev/null ;;
esac
echo "PLAN-DONE $B $S"
