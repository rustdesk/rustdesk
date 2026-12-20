# $1 = base|pr|fix, $2 = rounds, $3 = tag for RESULT lines and files (default $1). A controller session streams display 0 (Virtual-1) throughout. Each
# round unplugs head 1 (Virtual-2) and replugs it about 8 s later, both under hp.py, so the root
# service's first look sees what real HPD hardware shows (connected, CRTC not lit yet) and the PR's
# retry runs. The replug lands within 15 s of the unplug's DRM_STATE update, so the capture rebuild
# does not re-probe on its TTL. "advertised" is what the session's display service last sent the
# controller ("Displays changed (e2e: N displays)", the one harness log change).
source $HOME/w/src/e2e/pr17723b/common.sh
v=$1; rounds=${2:-20}; t=${3:-$1}
vm "test -f /root/e2e/hp.py && echo hp.py present || echo hp.py MISSING"
vm "systemctl stop rustdesk; cp /root/drm-$v.so /usr/share/rustdesk/lib/librustdesk.so; sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16"
vncsize 1920 1080; sleep 8
vm 'systemctl start rustdesk'; wait_listen; sleep 8
vm_state; heads
cnt() { grep -oE 'Displays changed \(e2e: [0-9]+' "$1" | grep -oE '[0-9]+$' | paste -sd, -; }
ts() { grep -E "$2" "$1" | grep -oE '[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}' | paste -sd' ' -; }
start() {
  vm 'python3 /root/e2e/ld.py mark'
  start_ctl 40
  vm 'python3 /root/e2e/ld.py show' | redact > $W/out/$t-start-$1.log
  echo "RESULT $t ctl start ($1): alive=$(pgrep -f '[c]tl/usr/share/rustdesk/rustdesk' >/dev/null && echo yes || echo no) advertised=[$(cnt $W/out/$t-start-$1.log)] first_frames=$(grep -c 'first frame' $W/out/$t-start-$1.log)"
}
start 0
shot_ctl $t-start
stuck=0
for r in $(seq 1 $rounds); do
  if ! pgrep -f '[c]tl/usr/share/rustdesk/rustdesk' >/dev/null; then start $r; fi
  vm 'python3 /root/e2e/ld.py mark'
  vm "python3 /root/e2e/hp.py 70 10" > $W/out/hp-$t-$r-u.txt 2>&1 & hp=$!
  sleep 1; vncsize 0 0; wait $hp; sleep 6
  vm 'python3 /root/e2e/ld.py show' | redact > $W/out/$t-$r-unplug.log
  heads > $W/out/$t-$r-heads-u.txt
  if ! grep -q "Virtual-2 disconnected" $W/out/$t-$r-heads-u.txt; then echo "RESULT $t r$r: head 1 did not disconnect"; break; fi
  vm 'python3 /root/e2e/ld.py mark'
  vm "python3 /root/e2e/hp.py 70 10" > $W/out/hp-$t-$r-r.txt 2>&1 & hp=$!
  sleep 1; vncsize 1920 1080; wait $hp; sleep 20
  vm 'python3 /root/e2e/ld.py show' | redact > $W/out/$t-$r-replug.log
  heads > $W/out/$t-$r-heads-r.txt
  L=$W/out/$t-$r-replug.log
  res=$(grep " resumed " $W/out/hp-$t-$r-r.txt | head -1 | cut -d' ' -f1,3-)
  final=$(cnt $L | awk -F, '{print $NF}')
  late=""
  if [ "$final" != 2 ]; then
    stuck=$((stuck+1)); shot_ctl $t-$r-stuck
    vm 'python3 /root/e2e/ld.py mark'; sleep 45
    vm 'python3 /root/e2e/ld.py show' | redact > $W/out/$t-$r-late.log
    late=" late45s=[$(cnt $W/out/$t-$r-late.log)]"
  fi
  echo "RESULT $t r$r: resumed=[$res] cache_refreshed=[$(ts $L 'display cache refreshed')] rebuild=[$(ts $L 'layout changed; rebuilding')] told=[$(grep -oE '[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}.*hotplug refresh -> [0-9]+' $L | sed -E 's/^([^ ]+).*-> ([0-9]+)/\1=\2/' | paste -sd' ' -)] advertised=[$(cnt $L)] final=${final:-none}$late unplug_advertised=[$(cnt $W/out/$t-$r-unplug.log)] drm_unavailable=$(grep -c 'marking DRM unavailable' $L) heads=[$(tr '\n' ' ' < $W/out/$t-$r-heads-r.txt)]"
done
echo "RESULT $t summary: rounds=$rounds not_two=$stuck"
stop_ctl
true
