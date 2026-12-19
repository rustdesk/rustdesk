# $1 = tag (base|pr), $2 = rounds. One controller session over the whole run; each round unplugs
# head 1 (Virtual-2) and plugs it back, then records when the compositor drove it (poll.py),
# what the root service's display cache did, and what the --server consumer was told.
source $HOME/w/src/e2e/pr17723/common.sh
tag=$1; rounds=${2:-3}
vncsize 1920 1080; sleep 8
heads
vm 'systemctl restart rustdesk'; wait_listen; sleep 8
vm 'python3 /root/e2e/ld.py mark'
start_ctl 40
shot_ctl $tag-0-start
vm 'python3 /root/e2e/ld.py show "drm:|isplay"' | redact > $W/out/$tag-0-start.log
alive=$(pgrep -f "[c]tl/usr/share/rustdesk/rustdesk" >/dev/null && echo yes || echo no)
start_n=$(grep -oE "hotplug refresh -> [0-9]+|consumer cache warmed \([0-9]+ displays\)|login display refresh -> [0-9]+ display" $W/out/$tag-0-start.log | tail -1)
echo "RESULT $tag start: ctl_alive=$alive $start_n; drm frames: $(grep -c 'first frame' $W/out/$tag-0-start.log)"
for r in $(seq 1 $rounds); do
  vm 'python3 /root/e2e/ld.py mark'
  vm "nohup python3 /root/e2e/poll.py 12 > /root/e2e/poll-$tag-$r-u.txt 2>&1 &"
  sleep 0.5; vncsize 0 0; sleep 13
  vm "cat /root/e2e/poll-$tag-$r-u.txt" > $W/out/poll-$tag-$r-u.txt
  vm 'python3 /root/e2e/ld.py show "drm:|isplay|portal|Portal"' | redact > $W/out/$tag-$r-unplug.log
  shot_ctl $tag-$r-unplugged
  if ! tail -1 $W/out/poll-$tag-$r-u.txt | grep -q "Virtual-2=disconnected"; then
    echo "RESULT $tag r$r: head 1 did not disconnect: $(tail -1 $W/out/poll-$tag-$r-u.txt)"; break
  fi
  un_n=$(grep -oE "hotplug refresh -> [0-9]+" $W/out/$tag-$r-unplug.log | tail -1)
  vm 'python3 /root/e2e/ld.py mark'
  vm "nohup python3 /root/e2e/poll.py 15 > /root/e2e/poll-$tag-$r-r.txt 2>&1 &"
  vm "nohup python3 /root/e2e/uev.py 15 > /root/e2e/uev-$tag-$r-r.txt 2>&1 &"
  sleep 0.5; vncsize 1920 1080; sleep 17
  vm "cat /root/e2e/poll-$tag-$r-r.txt" > $W/out/poll-$tag-$r-r.txt
  vm "cat /root/e2e/uev-$tag-$r-r.txt" > $W/out/uev-$tag-$r-r.txt
  vm 'python3 /root/e2e/ld.py show "drm:|isplay|portal|Portal"' | redact > $W/out/$tag-$r-replug.log
  vm 'python3 /root/e2e/ld.py show' | redact > $W/out/$tag-$r-replug-all.log
  shot_ctl $tag-$r-replugged
  conn=$(grep -m1 "Virtual-2=connected" $W/out/poll-$tag-$r-r.txt | awk '{print $1}')
  lit=$(grep -m1 "Virtual-2=connected/enabled" $W/out/poll-$tag-$r-r.txt | awk '{print $1}')
  refreshed=$(grep "display cache refreshed" $W/out/$tag-$r-replug.log | grep -oE "[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}" | tr '\n' ' ')
  hp=$(grep -oE "hotplug refresh -> [0-9]+( display\(s\))?" $W/out/$tag-$r-replug.log | tr '\n' ';')
  bad=$(grep -cE "marking DRM unavailable|Wayland portal|_drm connection|closing _drm|DRM unavailable" $W/out/$tag-$r-replug-all.log)
  echo "RESULT $tag r$r: unplug->[$un_n] | replug: connected=$conn lit=$lit cache_refreshed_at=[$refreshed] server_told=[$hp] drm_drop_or_portal_lines=$bad uevents=[$(sed -E 's/ \| read.*//; s/^([0-9:.]+) change +/\1 /' $W/out/uev-$tag-$r-r.txt | grep -oE '^[0-9:.]+|Virtual-2:[a-z]+:enc[0-9]+' | paste -sd' ' -)]"
done
stop_ctl
