#!/bin/bash
# probe2.sh: first text typed right after a fresh connection, master vs 1.5.5 alternating, map mode, Windows peer.
cd ~/rd-e2e-smoke
E="./p.sh exec ctl /work/ctl.sh"; K="./p.sh exec -e DISPLAY=:89 ctl python3 /work/kc.py"
echo nightly > work/peername
for r in 1 2 3; do for b in master base; do
  echo $b > work/build
  $E kill >/dev/null; $E peercfg map false false >/dev/null
  $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 1
  $E click 700 450 >/dev/null; sleep 0.5
  $E mark "Q first text after connect [$b r$r]"; $E type "Hello World 123! $b$r"; $E key Return
  $E mark "Q2 Shift held 0.4 s around 1 and a [$b r$r]"; $K 50:d s:0.4 10:t s:0.2 38:t s:0.4 50:u 36:t; sleep 1.5
done; done
$E shot probe2-end; $E kill >/dev/null
echo PROBE2-DONE
