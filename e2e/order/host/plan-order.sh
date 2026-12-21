#!/bin/bash
# plan-order.sh <x11|is1|wl|init> <delay_ms> <rounds> <passes> [map|legacy]: interleaved base/pr fast typing into the Linux peer.
cd ~/rd-e2e-blur
E="./p.sh exec ctl /work/ctl.sh"; W="./p.sh exec ctl /work/wl.sh"
S=$1; D=$2; R=$3; K=$4; M=${5:-map}
./p.sh exec -d lpeer bash -c 'pgrep -f "^python3 /work/xi2log" >/dev/null || exec python3 /work/xi2log.py'
fresh() { $E kill >/dev/null; $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2; }
if [ $S = init ]; then
  echo base > work/build; $W kill >/dev/null 2>&1; $E is 2 >/dev/null; fresh; $E peercfg map false false; $E kill >/dev/null; echo PLAN-DONE init; exit
fi
$E peercfg $M false false >/dev/null
for r in $(seq 1 $R); do for v in base pr; do
  echo $v > work/build
  case $S in
  x11|is1)
    $W kill >/dev/null 2>&1; $E is $([ $S = is1 ] && echo 1 || echo 2) >/dev/null; fresh
    for i in $(seq 1 $K); do $E ft $D "$S-$M-$v-$r-$i" >/dev/null; done; $E kill >/dev/null ;;
  wl|wlh|wlg)
    $E kill >/dev/null; $W kill >/dev/null 2>&1; $W connect >/dev/null; sleep 25; $W focus >/dev/null; sleep 1; $W lfocus >/dev/null; sleep 1
    for i in $(seq 1 $K); do $W $(case $S in wlh|wlg) echo ht;; *) echo ft;; esac) $D "$S$D-$M-$v-$r-$i" >/dev/null; done; $W kill >/dev/null ;;
  esac
done; done
$E is 2 >/dev/null
echo "PLAN-DONE $S $M $D"
