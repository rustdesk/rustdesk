#!/bin/bash
# plan.sh <variant> <depth> <w> <h> [<w2> <h2>]: x11-stride e2e on a real Xorg server (run on ovh-da1 in ~/rt-x11s).
#  1. video: the controller shows the colour bars in order (video.py on the session window);
#  2. Take screenshot -> Save as, and -> Copy to clipboard: each image is compared pixel by pixel with an xwd dump of
#     the host's frame buffer (xwd2png.py); the host's --server is checked for a panic after each request;
#  3. with <w2> <h2>: switch the host to that mode with xrandr while connected, check video and Save as again,
#     switch back and check video.
# The sizes of the capturer's shared-memory segments (perms 777) are logged from `ipcs -m` on the host.
V=$1; DEPTH=$2; W=$3; H=$4; W2=${5:-}; H2=${6:-}; cd ~/rt-x11s
./x11s/setup.sh $V $DEPTH $W $H $W2 $H2 >/dev/null
E="./p.sh exec x11s-ctl /work/ctl.sh"; HX="./p.sh exec x11s-host"
CTL="577 57"; TAKE="624 409"; SAVE="510 427"; COPY="661 427"
log() { echo "$(date -u +%H:%M:%S.%3N) $*" | tee -a x11s-cur/ctl/steps.log >&2; }
srv() {
  n=$($HX sh -c 'pgrep -f -x "/usr/share/rustdesk/rustdesk --server" | wc -l')
  p=$($HX sh -c 'grep -a -m1 -A1 panicked /work/server.log | tr "\n" " " | tr -d "<>\047" | cut -c1-260')
  log "host $1: --server processes=$n panic=[${p:-none}]"; echo "$n"; }
restart_srv() {
  $HX sh -c 'cat /work/server.log >> /work/server.log.prev; : > /work/server.log; pkill -x rustdesk; sleep 2; DISPLAY=:99 HOME=/home/ubuntu setsid /usr/share/rustdesk/rustdesk --server >>/work/server.log 2>&1 </dev/null & sleep 4'
  log "host: --server restarted"; }
connect() { $E kill >/dev/null; rm -f x11s-cur/ctl/zenity.answer x11s-cur/ctl/zenity.open; $E connect H >/dev/null; sleep 15; $E place H 0 >/dev/null; sleep 1; }
segs() { log "host $1: screen $($HX sh -c 'DISPLAY=:99 xdpyinfo | grep -E "dimensions" | tr -s " "'), capture segments (bytes): $($HX sh -c "ipcs -m | awk '\$4==777 {printf \"%s \", \$5}'")"; }
ref() { $HX sh -c "DISPLAY=:99 xwd -root -silent -out /work/$1.xwd && python3 /work/xwd2png.py /work/$1.xwd /work/$1.png && rm -f /work/$1.xwd" | while read -r l; do log "ref $1: $l"; done; }
take() {
  $E tb H 577 >/dev/null
  for try in 1 2; do
    $E click H $CTL control-actions >/dev/null; sleep 1.2
    c=$($E px H 750 300); [ "$c" = "srgb(255,255,255)" ] && break
    log "menu not open ($c), retry"
  done
  $E click H $TAKE take-screenshot >/dev/null; }
dialog() {
  for i in $(seq 1 20); do
    c=$($E px H 510 427)
    if [[ "$c" =~ srgb\(([0-9]+),([0-9]+),([0-9]+)\) ]] && [ "${BASH_REMATCH[3]}" -ge 200 ] && [ $(( BASH_REMATCH[3] - BASH_REMATCH[1] )) -ge 80 ]; then log "screenshot dialog shown ($c)"; return 0; fi
    sleep 0.5
  done
  log "screenshot dialog NOT shown (pixel $c)"; return 1; }
cmp() { cp x11s-cur/ctl/out/$2.png x11s-cur/host/$2.png 2>/dev/null && log "compare $2 with $1: $($HX python3 /work/imgcmp.py /work/$1.png /work/$2.png)"; }
refcmp() { log "compare host dumps $1 vs $2: $($HX python3 /work/imgcmp.py /work/$1.png /work/$2.png | sed -E 's/, .bar_centres.*//')"; }
video() { $E shot H $1 >/dev/null; log "video $1: $(./p.sh exec x11s-ctl python3 /work/video.py /work/shots/$1.png)"; }
save() {  # save <name>
  ref $1-pre
  take; sleep 4
  srv after-take >/dev/null
  if dialog; then
    $E click H $SAVE save-as >/dev/null
    for i in $(seq 1 50); do [ -f x11s-cur/ctl/zenity.open ] && break; sleep 0.2; done
    $E answer /work/out/$1.png >/dev/null; sleep 3; $E check /work/out/$1.png >/dev/null
    ref $1-post; refcmp $1-pre $1-post; cmp $1-pre $1
  fi; }

log "== x11s variant $V, real Xorg depth $DEPTH ${W}x$H${W2:+, then ${W2}x$H2 and back}"
log "host: $($HX sh -c 'DISPLAY=:99 xdpyinfo | grep -E "dimensions|depth of root" | tr -s " " | tr "\n" ";"; DISPLAY=:99 xrandr --listmonitors | tail -n +2 | tr -s " "')"
connect
video v1-connected
segs after-connect
srv after-connect >/dev/null

log "-- Take screenshot -> Save as"
save save
$E shot H save-after >/dev/null
alive=$(srv end-of-save)
[ "$alive" = 0 ] && { restart_srv; connect; video v2-reconnected; }

log "-- Take screenshot -> Copy to clipboard"
$E x "xclip -selection clipboard -i </dev/null" >/dev/null
ref copy-pre
take; sleep 4
srv after-take >/dev/null
if dialog; then
  $E click H $COPY copy-to-clipboard >/dev/null; sleep 3
  $E clip /work/out/copy.png >/dev/null
  cmp copy-pre copy
  ref copy-post; refcmp copy-pre copy-post
fi
$E shot H copy-after >/dev/null
alive=$(srv end-of-copy)
[ "$alive" != 0 ] && video v3-after-screenshots

if [ -n "$W2" ]; then
  [ "$alive" = 0 ] && { restart_srv; connect; }
  log "-- resolution change while connected: ${W}x$H -> ${W2}x$H2"
  $HX sh -c "DISPLAY=:99 xrandr --output DUMMY0 --mode ${W2}x$H2" 2>&1 | head -2
  sleep 8
  segs after-switch
  video v4-after-switch
  save switch
  alive=$(srv end-of-switch)
  [ "$alive" = 0 ] && { restart_srv; connect; }
  log "-- back to ${W}x$H"
  $HX sh -c "DISPLAY=:99 xrandr --output DUMMY0 --mode ${W}x$H" 2>&1 | head -2
  sleep 8
  segs after-switch-back
  video v5-switched-back
  srv end >/dev/null
fi
log "== end variant $V depth $DEPTH ${W}x$H"
