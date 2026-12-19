# $1 = tag, $2 = 1 to keep a controller session open, $3 = rounds. Each unplug and replug of head 1
# (Virtual-2) runs under hp.py, so the service's first look sees what real HPD hardware shows.
source $HOME/w/src/e2e/pr17723/common.sh
tag=$1; ctl=$2; rounds=${3:-3}
vncsize 1920 1080; sleep 8
vm 'systemctl restart rustdesk'; wait_listen; sleep 8
vm_state; heads
if [ "$ctl" = 1 ]; then
  vm 'python3 /root/e2e/ld.py mark'
  start_ctl 40
  shot_ctl $tag-0-start
  vm 'python3 /root/e2e/ld.py show "drm:|isplay"' | redact > $W/out/$tag-0-start.log
  alive=$(pgrep -f "[c]tl/usr/share/rustdesk/rustdesk" >/dev/null && echo yes || echo no)
  echo "RESULT $tag start: ctl_alive=$alive $(grep -oE 'login display refresh -> [0-9]+ display|consumer cache warmed \([0-9]+ displays\)|hotplug refresh -> [0-9]+' $W/out/$tag-0-start.log | tail -1); first_frames=$(grep -c 'first frame' $W/out/$tag-0-start.log)"
fi
for r in $(seq 1 $rounds); do
  vm 'python3 /root/e2e/ld.py mark'
  vm "python3 /root/e2e/hp.py 70 10" > $W/out/hp-$tag-$r-u.txt 2>&1 & hp=$!
  sleep 1; vncsize 0 0; wait $hp; sleep 6
  vm 'python3 /root/e2e/ld.py show "display cache refreshed|hotplug refresh|marking DRM"' | redact > $W/out/$tag-$r-unplug.log
  heads > $W/out/$tag-$r-heads-u.txt
  if ! grep -q "Virtual-2 disconnected" $W/out/$tag-$r-heads-u.txt; then
    echo "RESULT $tag r$r: head 1 did not disconnect"; break
  fi
  u_ref=$(grep -c "display cache refreshed" $W/out/$tag-$r-unplug.log)
  u_told=$(grep -oE "hotplug refresh -> [0-9]+" $W/out/$tag-$r-unplug.log | paste -sd';' -)
  vm 'python3 /root/e2e/ld.py mark'
  vm "python3 /root/e2e/hp.py 70 10" > $W/out/hp-$tag-$r-r.txt 2>&1 & hp=$!
  sleep 1; vncsize 1920 1080; wait $hp; sleep 20
  vm 'python3 /root/e2e/ld.py show "display cache refreshed|hotplug refresh|marking DRM"' | redact > $W/out/$tag-$r-replug.log
  vm 'python3 /root/e2e/ld.py show' | redact > $W/out/$tag-$r-replug-all.log
  [ "$ctl" = 1 ] && shot_ctl $tag-$r-replugged
  heads > $W/out/$tag-$r-heads-r.txt
  ev=$(grep -E " (no-)?uevent " $W/out/hp-$tag-$r-r.txt | head -1)
  res=$(grep " resumed " $W/out/hp-$tag-$r-r.txt | head -1)
  refs=$(grep "display cache refreshed" $W/out/$tag-$r-replug.log | grep -oE "[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}" | paste -sd' ' -)
  told=$(grep -oE "hotplug refresh -> [0-9]+" $W/out/$tag-$r-replug.log | paste -sd';' -)
  echo "RESULT $tag r$r: unplug refreshes=$u_ref told=[$u_told] | replug [$ev] [$res] cache_refreshed_at=[$refs] server_told=[$told] drm_unavailable=$(grep -c 'marking DRM unavailable' $W/out/$tag-$r-replug-all.log) heads_after=[$(tr '\n' ' ' < $W/out/$tag-$r-heads-r.txt)]"
done
[ "$ctl" = 1 ] && stop_ctl
true
