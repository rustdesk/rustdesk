#!/bin/bash
# probe4.sh <build> <mode>: letter key held 1.2 s on the Linux controller; peer key state (20 ms) and xterm auto-repeat show how long the peer holds it.
cd ~/rd-e2e-smoke
E="./p.sh exec ctl /work/ctl.sh"; K="./p.sh exec -e DISPLAY=:89 ctl python3 /work/kc.py"
echo linux > work/peername; echo $1 > work/build
./p.sh exec lpeer bash -c 'export DISPLAY=:87; setxkbmap -layout us'
$E kill >/dev/null; $E peercfg $2 false false >/dev/null
$E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 1
$E mark "H1 a held 1.2 s [$1 $2]"; $K 38:d s:1.2 38:u; sleep 1
$E mark "H2 Shift+a held 1.2 s [$1 $2]"; $K 50:d s:0.2 38:d s:1.2 38:u s:0.2 50:u; sleep 1
$E mark "H3 a tapped 5x, 80 ms each [$1 $2]"; $K 38:d s:0.08 38:u s:0.2 38:d s:0.08 38:u s:0.2 38:d s:0.08 38:u s:0.2 38:d s:0.08 38:u s:0.2 38:d s:0.08 38:u; sleep 1
$E kill >/dev/null
echo PROBE4-DONE $1 $2
