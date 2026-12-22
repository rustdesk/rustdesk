#!/bin/bash
# The heaviest legitimate 8K copy: the controller copies a random-pixel 8K PNG (the sender reads it as
# RGBA + PNG of about the same size), the host reads it back. legit-noise.sh <image> <out>
set -u
D=$HOME/rt-linux/decomp; P=$D/p.sh; IMG=$1; OUT=$2; HC=fixdecomp-host; CC=fixdecomp-ctl
log() { echo "$(date -u +%T) $*" | tee -a "$OUT"; }
targets() { $P exec $1 sh -c "DISPLAY=$2 timeout 5 xclip -selection clipboard -o -t TARGETS 2>/dev/null"; }
$P rm -f -t 0 $CC >/dev/null 2>&1; $P rm -f -t 0 $HC >/dev/null 2>&1
PW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
$P run -d --name $HC --network none -e RD_PW=$PW -v $D/h:/h:ro -v $D/w:/w $IMG bash /h/host.sh >/dev/null
for i in $(seq 1 30); do $P exec $HC sh -c 'ss -tlnp | grep -q ":21118 "' && break; sleep 1; done
$P run -d --name $CC --network container:$HC -e RD_PW=$PW -v $D/h:/h:ro -v $D/w:/w $IMG bash /h/ctl.sh >/dev/null
for i in $(seq 1 90); do $P exec $HC sh -c 'ss -tn state established | grep -q "127.0.0.1:21118 "' && break; sleep 1; done
sleep 15
[ -f $D/w/noise8k.png ] || $P exec $HC python3 /h/mknoise.py /w/noise8k.png ${FRAC:-1}
SPID=$($P exec $HC pgrep -o -f -- '--server')
log "== $IMG noise 8K: png $(stat -c %s $D/w/noise8k.png) B, rgba $((7680*4320*4)) B"
$P exec -d $HC sh -c "python3 /h/sample.py $SPID 50 > /w/sample-noise.json"
$P exec -d $CC sh -c 'DISPLAY=:98 GDK_BACKEND=x11 GSK_RENDERER=cairo python3 /h/clipset.py image/png=/w/noise8k.png > /w/clipsetnoise.log 2>&1'
ok=
for i in $(seq 1 160); do
  if targets $HC :99 | grep -q 'dyn.com.rustdesk.owner' && targets $HC :99 | grep -q 'image/png'; then ok=1; log "image/png owned by RustDesk after ~${i}x0.5s"; break; fi
  sleep 0.5
done
[ -n "$ok" ] && $P exec $HC sh -c "DISPLAY=:99 timeout 120 xclip -selection clipboard -o -t image/png > /w/noise-host.png.out" && log "$($P exec $HC python3 /h/imgcmp.py /w/noise8k.png /w/noise-host.png.out 2>&1 | tail -2)"
[ -z "$ok" ] && log "MISSING"
sleep 60; log "host --server rss: $(cat $D/w/sample-noise.json)"
$P exec $HC sh -c 'grep -a -h -i "updated on\|Dropping" /root/.local/share/logs/RustDesk/server/*.log | cut -c1-200' | tee -a "$OUT"
$P rm -f -t 0 $CC >/dev/null 2>&1; $P rm -f -t 0 $HC >/dev/null 2>&1
