#!/bin/bash
# plan.sh <peer> <section>: run one block of scenarios from the host.
cd ~/rd-e2e-super2
P=$1; S=$2
echo $P > work/peer
E="./p.sh exec ctl /work/ctl.sh"; W="./p.sh exec ctl /work/wl.sh"
phase() { # build mode swap viewonly xkbopt label
  $E kill >/dev/null
  echo $1 > work/build
  $E xkb "$5" >/dev/null
  $E peercfg $2 $3 $4 >/dev/null
  $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2
  $E mark "$6 [$P $1 $2 swap=$3 viewonly=$4 xkb=${5:-none}]"
}
wphase() { # build label
  $E kill >/dev/null; echo $1 > work/build
  $E xkb "" >/dev/null; $E peercfg map false false >/dev/null
  $W connect >/dev/null; sleep 25; $W focus >/dev/null; sleep 2
  $W mark "$2 [$P $1 wayland map]"
}
x11() { # build reps
  local b=$1 n=$2 t
  t=$P-${b:0:1}
  phase $b map false false "" "$t-map"
  for i in $(seq 1 $n); do $E s1 $t-map-$i; done
  $E s1r $t-map; $E s2 $t-map; $E s5 $t-map; $E s6 $t-map; $E s7 $t-map; $E s10 $t-map; $E s11 $t-map
  [ "$b" = pr ] && { $E s3 $t-map; $E s4 $t-map; $E s8 $t-map; $E s9 $t-map; }
  phase $b map false false altwin:swap_lalt_lwin "$t-ralt"; $E r alt 64 $t-map
  phase $b map false false ctrl:swap_lwin_lctl "$t-rctrl"; $E r ctrl 37 $t-map
  phase $b map false false caps:super "$t-rcaps"; $E r caps 66 $t-map
  phase $b legacy false false "" "$t-legacy"
  for i in $(seq 1 $(( n > 3 ? 5 : 2 ))); do $E s1 $t-leg-$i; done
  $E s2 $t-leg; $E s5 $t-leg; $E s7 $t-leg; $E s11 $t-leg
  phase $b legacy false false altwin:swap_lalt_lwin "$t-legacy-ralt"; $E r alt 64 $t-leg
  phase $b map true false "" "$t-swap"; $E s1 $t-swap; $E s5 $t-swap
  phase $b map false true "" "$t-viewonly"; $E s1 $t-vo; $E s2 $t-vo
  $E kill >/dev/null; $E xkb "" >/dev/null; $E peercfg map false false >/dev/null
}
x11old() { # build reps (1.2.3 peer)
  local b=$1 n=$2 t
  t=$P-${b:0:1}
  phase $b map false false "" "$t-map"
  for i in $(seq 1 $n); do $E s1 $t-map-$i; done
  $E s2 $t-map; $E s5 $t-map; $E s7 $t-map; $E s10 $t-map; $E s11 $t-map
  phase $b map false false altwin:swap_lalt_lwin "$t-ralt"; $E r alt 64 $t-map
  phase $b legacy false false "" "$t-legacy"
  for i in $(seq 1 $(( n > 3 ? 3 : 1 ))); do $E s1 $t-leg-$i; done
  $E s5 $t-leg
  $E kill >/dev/null; $E xkb "" >/dev/null; $E peercfg map false false >/dev/null
}
wl() { # build reps
  local b=$1 n=$2 t
  t=$P-${b:0:1}-wl
  wphase $b "$t"
  for i in $(seq 1 $n); do $W w1 $t-$i; done
  $W w2 $t; $W w5 $t; $W w7 $t
  $E kill >/dev/null
}
case "$S" in
lin-*) b=${S#lin-}; t=$P-$b
  pk() { echo "$(date -u +%H:%M:%S.%3N) peer $1: $(./p.sh exec lpeer env DISPLAY=:97 python3 /peer/keys.py)" | tee -a work/steps.log; }
  for m in map legacy; do phase $b $m false false "" "$t-lin-$m"; for i in 1 2; do for s in lb1 lb2; do $E $s $t-$m$i; pk "$s after typing"; $E lclean >/dev/null; pk "after cleanup"; done; done; done
  $E kill >/dev/null; $E peercfg map false false >/dev/null ;;
both-*) b=${S#both-}; t=$P-$b
  phase $b map false false "" "$t-both-map"; for i in 1 2 3; do $E b1 $t-m$i; $E b2 $t-m$i; done; $E s1 $t-m; $E s1r $t-m; $E s5 $t-m; $E s7 $t-m; $E s10 $t-m
  phase $b legacy false false "" "$t-both-legacy"; for i in 1 2; do $E b1 $t-l$i; $E b2 $t-l$i; done; $E s5 $t-l
  $E kill >/dev/null; $W kill >/dev/null; wphase $b "$t-both-wl"; for i in 1 2; do $W wb1 $t-w$i; $W wb2 $t-w$i; done; $W w5 $t-w
  $W kill >/dev/null; $E peercfg map false false >/dev/null ;;
smoke-*) b=${S#smoke-}; t=$P-$b; phase $b map false false "" "$t-smoke-map"; for i in 1 2 3; do $E s1 $t-sm-$i; done; $E s5 $t-sm; $E s7 $t-sm; $E s10 $t-sm; phase $b legacy false false "" "$t-smoke-legacy"; for i in 1 2; do $E s1 $t-sl-$i; done; phase $b map false true "" "$t-smoke-viewonly"; $E s1 $t-svo; $E kill >/dev/null; $E peercfg map false false >/dev/null ;;
is1-*) b=${S#is1-}; for i in 1 2; do $E kill >/dev/null; echo $b > work/build; $E xkb "" >/dev/null; $E peercfg map false false >/dev/null; $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2; $E mark "is1 [$P $b map] rep $i" >/dev/null; $E is1 $P-$b-$i; done; $E kill >/dev/null ;;
init) echo master > work/build; $E kill >/dev/null; $E connect; sleep 22; $E focus; sleep 2; $E shot $P-init; $E kill; ls work/shots | tail -2 ;;
x11-master) x11 master 3 ;;
x11-pr) x11 pr 10 ;;
wl-master) wl master 2 ;;
wl-pr) wl pr 5 ;;
old-master) x11old master 2; wl master 1 ;;
old-pr) x11old pr 5; wl pr 3 ;;
esac
echo "PLAN-DONE $P $S"
