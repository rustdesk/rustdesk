#!/bin/bash
# probe3.sh <build>: Shift-to-key gap sweep, 10 Shift+1 per gap, each gap on its own line, Windows peer, map mode.
cd ~/rd-e2e-smoke
E="./p.sh exec ctl /work/ctl.sh"; K="./p.sh exec -e DISPLAY=:89 ctl python3 /work/kc.py"
echo nightly > work/peername; echo $1 > work/build
$E kill >/dev/null; $E peercfg map false false >/dev/null
$E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 1
$K 37:d s:0.3 110:t s:0.3 37:u s:0.3 36:t 36:t; sleep 0.5
for g in 0 0.005 0.01 0.02 0.03 0.05 0.1; do
  $E mark "G gap $g [$1]"
  args="13:t s:0.05"; for i in $(seq 10); do args="$args 50:d s:$g 10:t s:0.03 50:u s:0.15"; done
  $K $args 36:t; sleep 1
done
$E shot probe3-$1; $E kill >/dev/null
echo PROBE3-DONE $1
