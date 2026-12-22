#!/bin/bash
# Ordinary large copy (bigimg.py) to a fresh host; checks the host clipboard gets the PNG: big.sh <image> <out>
set -u
D=$HOME/rt-linux/decomp; P=$D/p.sh; IMG=$1; OUT=$2; C=fixdecomp-l4host
PW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
$P ps -aq --filter "name=^$C\$" | xargs -r $P rm -f -t 0 >/dev/null
$P run -d --name $C --network none -e RD_PW=$PW -v $D/h:/h:ro $IMG bash /h/host.sh >/dev/null
for i in $(seq 1 30); do $P exec $C sh -c 'ss -tlnp | grep -q ":21118 "' && break; sleep 1; done
SPID=$($P exec $C pgrep -o -f -- '--server')
echo "== $IMG big image ${IMG_W:-9000}x${IMG_H:-8000} noise=${NOISE:-0} (RGBA + PNG)" | tee -a $OUT
$P exec -e RD_PW=$PW -e IMG_W=${IMG_W:-9000} -e IMG_H=${IMG_H:-8000} -e NOISE=${NOISE:-0} $C python3 -u /h/bigimg.py $SPID /tmp/sent.png 2>&1 | tee -a $OUT
echo "host TARGETS: $($P exec $C sh -c 'DISPLAY=:99 timeout 5 xclip -selection clipboard -o -t TARGETS 2>/dev/null | tr "\n" " "')" | tee -a $OUT
$P exec $C sh -c 'DISPLAY=:99 timeout 120 xclip -selection clipboard -o -t image/png > /tmp/got.png 2>/dev/null; python3 /h/imgcmp.py /tmp/sent.png /tmp/got.png 2>&1 | tail -1' | tee -a $OUT
$P exec $C sh -c 'grep -h -i "clipboard" /root/.local/share/logs/RustDesk/server/*.log | grep -v -i "audit\|listener" | cut -c1-220 | tail -4' | tee -a $OUT
$P rm -f -t 0 $C >/dev/null
