#!/bin/bash
# stuck-plan.sh <master|base> <init|x11|wl>: Linux controller (Input source 2, map) -> Linux peer, stuck-modifier report scenarios.
cd ~/rd-e2e-stuck
E="./p.sh exec ctl /work/ctl.sh"; W="./p.sh exec ctl /work/wl.sh"
B=$1; S=$2; echo $B > work/build
case $S in
init) $E kill >/dev/null; $E peercfg map false false 2>/dev/null; $E connect; sleep 22; $E focus; sleep 2; $E kill ;;
x11) $E kill >/dev/null; $W kill >/dev/null 2>&1; $E xkb "" >/dev/null; $E peercfg map false false >/dev/null
  $E other; $E mark "x11 $B (fresh client per scenario)"
  for c in pa pc pb pk; do for i in 1 2; do [ $c = pk ] && [ $i = 2 ] && continue
    $E kill >/dev/null; $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2; $E $c x11-$B-$i; $E pclean; done; done
  $E kill >/dev/null ;;
pb) $E kill >/dev/null; $E other; $E mark "x11 PB rerun $B"
  for i in 1 2; do $E kill >/dev/null; $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2; $E pb x11-$B-r$i; $E pclean; done; $E kill >/dev/null ;;
wl) $E kill >/dev/null; $W kill >/dev/null 2>&1; $E peercfg map false false >/dev/null
  $W connect >/dev/null; sleep 25; $W focus >/dev/null; sleep 1; $W other; $W lfocus; $W mark "wl $B"
  for c in pa pc pb; do for i in 1 2; do $W kill >/dev/null; $W connect >/dev/null; sleep 25; $W lfocus >/dev/null; sleep 1; $W $c wl-$B-$i; $W pclean; done; done; $W kill >/dev/null; ./p.sh exec ctl pkill -x foot ;;
esac
echo "PLAN-DONE $B $S"
