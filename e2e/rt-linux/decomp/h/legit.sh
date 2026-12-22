#!/bin/bash
# Ordinary clipboard use between two real peers (a Flutter controller and a root --server host, each
# on its own Xvfb), in both directions: an 8K image and rich text (plain + HTML) copied on one side
# and read back intact on the other, with the receiving process's RSS sampled.
# legit.sh <image> <out>
set -u
D=$HOME/rt-linux/decomp; P=$D/p.sh; IMG=$1; OUT=$2
HC=fixdecomp-host; CC=fixdecomp-ctl
log() { echo "$(date -u +%T) $*" | tee -a "$OUT"; }
cleanup() { $P rm -f -t 0 $CC >/dev/null 2>&1; $P rm -f -t 0 $HC >/dev/null 2>&1; }
targets() { $P exec $1 sh -c "DISPLAY=$2 timeout 5 xclip -selection clipboard -o -t TARGETS 2>/dev/null"; }
# wait_set <container> <display> <target> <expected file>: until the target reads back as the file
wait_text() {
  local c=$1 d=$2 t=$3 f=$4 i
  for i in $(seq 1 120); do
    if $P exec $c sh -c "DISPLAY=$d timeout 5 xclip -selection clipboard -o -t $t 2>/dev/null | cmp -s - $f"; then
      echo "ok after ~${i}x0.5s"; return 0; fi
    sleep 0.5
  done
  echo "MISSING"; return 1
}
wait_png() {
  local c=$1 d=$2 out=$3 i
  for i in $(seq 1 240); do
    if targets $c $d | grep -q 'dyn.com.rustdesk.owner' && targets $c $d | grep -q 'image/png'; then
      $P exec $c sh -c "DISPLAY=$d timeout 60 xclip -selection clipboard -o -t image/png > $out"
      echo "image/png owned by RustDesk after ~${i}x0.5s"; return 0; fi
    sleep 0.5
  done
  echo "MISSING"; return 1
}
sample() {  # container pid secs tag
  $P exec -d $1 sh -c "python3 /h/sample.py $2 $3 > /w/sample-$4.json"
}

# Each copy waits 3 s: RustDesk's X11 clipboard listener (clipboard-master) does not see an owner
# change that comes within ~500 ms of the previous one, on master too.
cleanup
mkdir -p $D/w
$P unshare rm -f $D/w/*.png.out $D/w/sample-*.json 2>/dev/null
PW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
$P run -d --name $HC --network none -e RD_PW=$PW -v $D/h:/h:ro -v $D/w:/w $IMG bash /h/host.sh >/dev/null
for i in $(seq 1 30); do $P exec $HC sh -c 'ss -tlnp | grep -q ":21118 "' && break; sleep 1; done
$P run -d --name $CC --network container:$HC -e RD_PW=$PW -v $D/h:/h:ro -v $D/w:/w $IMG bash /h/ctl.sh >/dev/null
for i in $(seq 1 90); do
  $P exec $HC sh -c 'ss -tn state established | grep -q "127.0.0.1:21118 "' && break; sleep 1; done
sleep 15
[ -f $D/w/img8k.png ] || $P exec $HC python3 /h/mkassets.py /w | tee -a "$OUT"
SPID=$($P exec $HC pgrep -o -f -- '--server')
CPID=$($P exec $CC pgrep -o -x rustdesk)
log "== $IMG legit: session $($P exec $HC sh -c 'ss -tn state established | grep -c 127.0.0.1:21118') conn(s); png $(stat -c %s $D/w/img8k.png) B"

log "-- A: controller copies the 8K image, host reads it"
sample $HC $SPID 45 A-img
sleep 3; $P exec -d $CC sh -c 'DISPLAY=:98 GDK_BACKEND=x11 GSK_RENDERER=cairo python3 /h/clipset.py image/png=/w/img8k.png > /w/clipsetimg.log 2>&1'
log "$(wait_png $HC :99 /w/A-img.png.out)"
log "$($P exec $HC python3 /h/imgcmp.py /w/img8k.png /w/A-img.png.out)"
sleep 46; log "host --server rss: $(cat $D/w/sample-A-img.json)"

log "-- A: controller copies rich text (text/plain + text/html), host reads both"
sleep 3; $P exec -d $CC sh -c 'DISPLAY=:98 GDK_BACKEND=x11 GSK_RENDERER=cairo python3 /h/clipset.py text/html=/w/rich.html "text/plain;charset=utf-8=/w/rich.txt" > /w/clipset98.log 2>&1'
log "text/html: $(wait_text $HC :99 text/html /w/rich.html)"
log "UTF8_STRING: $(wait_text $HC :99 UTF8_STRING /w/rich.txt)"

log "-- B: host copies the 8K image, controller reads it"
sample $CC $CPID 45 B-img
sleep 3; $P exec -d $HC sh -c 'DISPLAY=:99 GDK_BACKEND=x11 GSK_RENDERER=cairo python3 /h/clipset.py image/png=/w/img8k.png > /w/clipsetimg.log 2>&1'
log "$(wait_png $CC :98 /w/B-img.png.out)"
log "$($P exec $CC python3 /h/imgcmp.py /w/img8k.png /w/B-img.png.out)"
sleep 46; log "controller rss: $(cat $D/w/sample-B-img.json)"

log "-- B: host copies rich text, controller reads both"
sleep 3; $P exec -d $HC sh -c 'DISPLAY=:99 GDK_BACKEND=x11 GSK_RENDERER=cairo python3 /h/clipset.py text/html=/w/rich.html "text/plain;charset=utf-8=/w/rich.txt" > /w/clipset99.log 2>&1'
log "text/html: $(wait_text $CC :98 text/html /w/rich.html)"
log "UTF8_STRING: $(wait_text $CC :98 UTF8_STRING /w/rich.txt)"

$P exec $HC sh -c 'grep -a -h -i "clipboard\|budget\|time-out" /root/.local/share/logs/RustDesk/server/*.log | grep -v -i "audit\|listener" | cut -c1-220 | tail -8' | tee -a "$OUT"
$P exec $CC sh -c 'grep -a -h -i "clipboard\|budget\|time-out" /home/ubuntu/.local/share/logs/RustDesk/flutter_ffi/*.log | grep -v -i "audit\|listener" | cut -c1-220 | tail -8' | tee -a "$OUT"
cleanup
