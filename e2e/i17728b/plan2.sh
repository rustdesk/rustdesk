#!/bin/bash
# plan2.sh init|all: #17728 follow-up, right Win lost release vs a Windows peer.
# Builds: n = #17728 rebased without the line, p = with it, m = master with #17465.
cd ~/rd-e2e-17728b
E="./p.sh exec ctl /work/ctl.sh"
phase() { # build mode label
  $E kill >/dev/null; echo $1 > work/build
  $E xkb "" >/dev/null; $E peercfg $2 false false >/dev/null
  $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2
  $E mark "$3 [nightly $1 $2]"
}
run() { # build reps
  local b=$1 n=$2
  phase $b map "$b-map"
  for i in $(seq 1 $n); do $E s1r $b-map-$i; done
  $E s1 $b-map
  phase $b legacy "$b-legacy"
  for i in 1 2; do $E s1r $b-leg-$i; done
  $E kill >/dev/null
}
case "$1" in
init) echo m > work/build; $E kill >/dev/null; $E connect; sleep 22; $E focus; sleep 2; $E shot init; $E kill ;;
all) run n 3; run p 4; run m 3; $E peercfg map false false >/dev/null ;;
esac
echo "PLAN-DONE $1"
