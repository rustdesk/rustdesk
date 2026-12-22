#!/bin/bash
# plan.sh <m|f> <width> <height>: S1 retest on a real Xorg server at depth 16 (run on ovh-da1 in ~/rt-linux).
#  1. video: the controller shows the 8 colour bars in order (video.py on the session window);
#  2. Take screenshot -> Save as: the saved PNG is compared pixel by pixel with an xwd dump of the host's frame
#     buffer, expanded by bit replication (xwd2png.py); the host's --server is checked for a panic;
#  3. Take screenshot -> Copy to clipboard: the controller's image/png is compared the same way.
# A --server that died is restarted (and the controller reconnected) before the next step.
V=$1; W=$2; H=$3; cd ~/rt-linux
./shot16/setup.sh $V $W $H >/dev/null
E="./p.sh exec rtl-ctl /work/ctl.sh"; HX="./p.sh exec rtl-host"
CTL="577 57"; TAKE="624 409"; SAVE="510 427"; COPY="661 427"
log() { echo "$(date -u +%H:%M:%S.%3N) $*" | tee -a shot16-cur/ctl/steps.log >&2; }
srv() {
  n=$($HX sh -c 'pgrep -f -x "/usr/share/rustdesk/rustdesk --server" | wc -l')
  p=$($HX sh -c 'grep -a -m1 -A1 panicked /work/server.log | tr "\n" " " | tr -d "<>\047" | cut -c1-260')
  log "host $1: --server processes=$n panic=[${p:-none}]"; echo "$n"; }
restart_srv() {
  $HX sh -c ': > /work/server.log.prev; cat /work/server.log >> /work/server.log.prev; : > /work/server.log; pkill -x rustdesk; sleep 2; DISPLAY=:99 HOME=/home/ubuntu setsid /usr/share/rustdesk/rustdesk --server >>/work/server.log 2>&1 </dev/null & sleep 4'
  log "host: --server restarted"; }
connect() { $E kill >/dev/null; rm -f shot16-cur/ctl/zenity.answer shot16-cur/ctl/zenity.open; $E connect H >/dev/null; sleep 15; $E place H 0 >/dev/null; sleep 1; }
ref() { $HX sh -c "DISPLAY=:99 xwd -root -silent -out /work/$1.xwd && python3 /work/xwd2png.py /work/$1.xwd /work/$1.png" | while read -r l; do log "ref $1: $l"; done; }
take() {
  $E tb H 577 >/dev/null
  for try in 1 2; do
    $E click H $CTL control-actions >/dev/null; sleep 1.2
    c=$($E px H 750 300); [ "$c" = "srgb(255,255,255)" ] && break
    log "menu not open ($c), retry"
  done
  $E click H $TAKE take-screenshot >/dev/null; }
dialog() {  # is the screenshot dialog (blue "Save as..." button) shown
  for i in $(seq 1 20); do
    c=$($E px H 510 427)
    if [[ "$c" =~ srgb\(([0-9]+),([0-9]+),([0-9]+)\) ]] && [ "${BASH_REMATCH[3]}" -ge 200 ] && [ $(( BASH_REMATCH[3] - BASH_REMATCH[1] )) -ge 80 ]; then log "screenshot dialog shown ($c)"; return 0; fi
    sleep 0.5
  done
  log "screenshot dialog NOT shown (pixel $c)"; return 1; }
cmp() { cp shot16-cur/ctl/out/$2.png shot16-cur/host/$2.png 2>/dev/null && log "compare $2 with $1: $($HX python3 /work/imgcmp.py /work/$1.png /work/$2.png)"; }
refcmp() { log "compare host dumps $1 vs $2: $($HX python3 /work/imgcmp.py /work/$1.png /work/$2.png | sed -E 's/, .bar_centres.*//')"; }
video() { $E shot H $1 >/dev/null; log "video $1: $(./p.sh exec rtl-ctl python3 /work/video.py /work/shots/$1.png)"; }

log "== S1 variant $V, real Xorg depth 16 ${W}x$H"
log "host: $($HX sh -c 'DISPLAY=:99 xdpyinfo | grep -E "dimensions|depth of root" | tr -s " " | tr "\n" ";"; DISPLAY=:99 xrandr --listmonitors | tail -n +2 | tr -s " "')"
connect
video v1-connected
srv after-connect >/dev/null

log "-- Take screenshot -> Save as"
ref ref-save-pre
take; sleep 4
srv after-take >/dev/null
if dialog; then
  $E click H $SAVE save-as >/dev/null
  for i in $(seq 1 50); do [ -f shot16-cur/ctl/zenity.open ] && break; sleep 0.2; done
  $E answer /work/out/save.png >/dev/null; sleep 3; $E check /work/out/save.png >/dev/null
  ref ref-save-post; refcmp ref-save-pre ref-save-post; cmp ref-save-pre save
fi
$E shot H save-after >/dev/null
alive=$(srv end-of-save)
[ "$alive" = 0 ] && { restart_srv; connect; video v2-reconnected; }

log "-- Take screenshot -> Copy to clipboard"
$E x "xclip -selection clipboard -i </dev/null" >/dev/null
ref ref-copy-pre
take; sleep 4
srv after-take >/dev/null
if dialog; then
  $E click H $COPY copy-to-clipboard >/dev/null; sleep 3
  $E clip /work/out/copy.png >/dev/null
  cmp ref-copy-pre copy
  ref ref-copy-post; refcmp ref-copy-pre ref-copy-post
fi
$E shot H copy-after >/dev/null
alive=$(srv end-of-copy)
[ "$alive" != 0 ] && video v3-after-screenshots
log "== end variant $V ${W}x$H"
