# $1 = tag, $2 = rounds. No controller. libdrmtap's own debug log (DRMTAP_DEBUG=1, to the journal)
# shows what every enumeration of the service saw for Virtual-2 after an HPD-ordered replug.
source $HOME/w/src/e2e/pr17723/common.sh
tag=$1; rounds=${2:-2}
vm 'mkdir -p /etc/systemd/system/rustdesk.service.d; printf "[Service]\nEnvironment=DRMTAP_DEBUG=1\n" > /etc/systemd/system/rustdesk.service.d/e2e-debug.conf; systemctl daemon-reload; systemctl restart rustdesk'
wait_listen; sleep 8
vncsize 1920 1080; sleep 8; heads
for r in $(seq 1 $rounds); do
  vm "python3 /root/e2e/hp.py 70 10" > $W/out/hp-$tag-$r-u.txt 2>&1 & hp=$!
  sleep 1; vncsize 0 0; wait $hp; sleep 6
  heads > $W/out/$tag-$r-heads-u.txt
  grep -q "Virtual-2 disconnected" $W/out/$tag-$r-heads-u.txt || { echo "RESULT $tag r$r: head 1 did not disconnect"; break; }
  t0=$(vm 'date -u +"%Y-%m-%d %H:%M:%S"')
  vm 'python3 /root/e2e/ld.py mark'
  vm "python3 /root/e2e/hp.py 70 10" > $W/out/hp-$tag-$r-r.txt 2>&1 & hp=$!
  sleep 1; vncsize 1920 1080; wait $hp; sleep 12
  vm "journalctl -u rustdesk -o short-precise --utc --since '$t0 UTC' --no-pager" > $W/out/$tag-$r-journal.txt
  vm 'python3 /root/e2e/ld.py show "display cache refreshed"' > $W/out/$tag-$r-replug.log
  heads > $W/out/$tag-$r-heads-r.txt
  res=$(grep " resumed " $W/out/hp-$tag-$r-r.txt | head -1)
  seen=$(grep -E "\[drmtap\] display \[[0-9]+\] Virtual-2" $W/out/$tag-$r-journal.txt | sed -E 's/^[A-Za-z]+ [0-9]+ ([0-9:.]+) .*Virtual-2: ([0-9x@Hz]+) (crtc=[0-9]+) \((in)?active\).*/\1 \3 \4active/' | awk '{printf "%s %s %s; ", substr($1,1,12), $2, $3}')
  refs=$(grep "display cache refreshed" $W/out/$tag-$r-replug.log | grep -oE "[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}" | paste -sd' ' -)
  echo "RESULT $tag r$r: [$res] cache_refreshed_at=[$refs] enumerations_of_Virtual-2=$(grep -cE '\[drmtap\] display \[[0-9]+\] Virtual-2' $W/out/$tag-$r-journal.txt) [${seen:0:900}] heads_after=[$(tr '\n' ' ' < $W/out/$tag-$r-heads-r.txt)]"
done
vm 'rm -f /etc/systemd/system/rustdesk.service.d/e2e-debug.conf; systemctl daemon-reload; systemctl restart rustdesk'
wait_listen
true
