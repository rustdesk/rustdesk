#!/bin/bash
# SVG + text in one message to a fresh host; checks the host serves the same SVG: svg.sh <image> <out>
set -u
D=$HOME/rt-linux/decomp; P=$D/p.sh; IMG=$1; OUT=$2; C=fixdecomp-l4host
PW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
$P ps -aq --filter "name=^$C\$" | xargs -r $P rm -f -t 0 >/dev/null
$P run -d --name $C --network none -e RD_PW=$PW -v $D/h:/h:ro $IMG bash /h/host.sh >/dev/null
for i in $(seq 1 30); do $P exec $C sh -c 'ss -tlnp | grep -q ":21118 "' && break; sleep 1; done
SPID=$($P exec $C pgrep -o -f -- '--server')
echo "== $IMG svg + text, ${SIZE:-104857600} B each" | tee -a $OUT
$P exec -e RD_PW=$PW -e SIZE=${SIZE:-104857600} $C python3 -u /h/svgmsg.py $SPID /tmp/sent.svg 2>&1 | tee -a $OUT
echo "host TARGETS: $($P exec $C sh -c 'DISPLAY=:99 timeout 5 xclip -selection clipboard -o -t TARGETS 2>/dev/null | tr "\n" " "')" | tee -a $OUT
$P exec $C sh -c 'DISPLAY=:99 timeout 60 xclip -selection clipboard -o -t image/svg+xml > /tmp/got.svg 2>/dev/null; echo "svg sent $(sha256sum < /tmp/sent.svg | cut -c1-16) got $(sha256sum < /tmp/got.svg | cut -c1-16) $(stat -c %s /tmp/got.svg) B"' | tee -a $OUT
$P exec $C sh -c 'grep -h -i "clipboard" /root/.local/share/logs/RustDesk/server/*.log | grep -v -i "audit\|listener\|service" | cut -c1-220 | tail -3' | tee -a $OUT
$P rm -f -t 0 $C >/dev/null
