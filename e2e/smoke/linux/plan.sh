#!/bin/bash
# plan.sh <peer> <section>: post-merge keyboard smoke on master 65131e611 (Linux controller, Input source 2).
# peer: linux (container lpeer) | nightly (Windows runner). Sections: x11-map, x11-legacy, wl.
cd ~/rd-e2e-smoke
P=$1; S=$2
echo $P > work/peername
E="./p.sh exec ctl /work/ctl.sh"; W="./p.sh exec ctl /work/wl.sh"
phase() { # mode label
  $E kill >/dev/null; $W kill >/dev/null 2>&1
  $E xkb "" >/dev/null; $E peercfg $1 false false >/dev/null
  $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2
  $E mark "$2 [$P x11 $1]"
}
mods() { # tag
  for m in 37:LCtrl 105:RCtrl 50:LShift 62:RShift 64:LAlt 108:RAlt; do
    $E mleave ${m%%:*} ${m##*:} $1; $E mdesk ${m%%:*} ${m##*:} $1
  done
}
case "$S" in
x11-map) t=$P-map; phase map "$t"
  $E t1 $t; $E t2 $t; mods $t
  if [ $P = linux ]; then for i in 1 2; do $E ls1 $t-$i; $E ls1r $t-$i; $E lb1 $t-$i; $E lb2 $t-$i; done; $E s7 $t; $E s10 $t
  else $E s2 $t; $E s3 $t; for i in 1 2; do $E s1 $t-$i; $E s1r $t-$i; $E b1 $t-$i; $E b2 $t-$i; done; $E s4 $t; $E s5 $t; $E s7 $t; $E s10 $t; $E s11 $t; fi
  $E t1 $t-end; $E kill >/dev/null ;;
x11-legacy) t=$P-leg; phase legacy "$t"
  $E t1 $t; $E t2 $t; mods $t
  if [ $P = linux ]; then $E ls1 $t; $E ls1r $t; $E lb1 $t; $E lb2 $t
  else $E s2 $t; $E s1 $t; $E s1r $t; $E b1 $t; $E b2 $t; $E s5 $t; fi
  $E t1 $t-end; $E kill >/dev/null; $E peercfg map false false >/dev/null ;;
wl) t=$P-wl; $E kill >/dev/null; $E peercfg map false false >/dev/null
  $W connect >/dev/null; sleep 25; $W focus >/dev/null; sleep 2; $W mark "$t [$P wayland map]"
  for i in 1 2; do $W w1 $t-$i; $W wb1 $t-$i; $W wb2 $t-$i; done; $W w2 $t; $W w5 $t; $W w7 $t
  $W kill >/dev/null ;;
init) $E kill >/dev/null; $E peercfg map false false 2>/dev/null; $E connect; sleep 22; $E focus; sleep 2; $E shot $P-init; $E kill ;;
esac
echo "PLAN-DONE $P $S"
