#!/bin/bash
# probe.sh <build: master|base> <mode: map|legacy>: Shift+digit probes against the Windows peer, Notepad clicked first.
cd ~/rd-e2e-smoke
E="./p.sh exec ctl /work/ctl.sh"
echo nightly > work/peername; echo $1 > work/build
$E kill >/dev/null; $E xkb "" >/dev/null; $E peercfg $2 false false >/dev/null
$E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 1
$E mark "probe [$1 $2]"
$E click 700 450 >/dev/null; sleep 1
$E key Return; $E type "P $1 $2:"; sleep 0.5
$E mark "P1 xdotool type !1!@# [$1 $2]"; $E type "!1!@#"; sleep 1
$E mark "P2 Shift held 0.4 s around 1 [$1 $2]"; ./p.sh exec ctl python3 /work/kc.py 50:d s:0.4 10:t s:0.4 50:u; sleep 1
$E mark "P3 Shift held 0.4 s around a [$1 $2]"; ./p.sh exec ctl python3 /work/kc.py 50:d s:0.4 38:t s:0.4 50:u; sleep 1
$E mark "P4 xdotool type Hello World 123! [$1 $2]"; $E type "Hello World 123!"; sleep 1.5
$E shot "probe-$1-$2"; $E kill >/dev/null
echo "PROBE-DONE $1 $2"
