#!/bin/bash
# reinit.sh: stop any plan run, clear stale X/sway state in both containers, re-init, restart the probe run.
cd ~/rd-e2e-blur
for p in $(pgrep -f 'plan-order.sh|run-probe.sh'); do [ "$p" != $$ ] && kill $p 2>/dev/null; done
sleep 1
for c in ctl lpeer; do
  ./p.sh exec $c bash -c 'for n in rustdesk Xvfb sway openbox xterm vkbd foot; do pkill -9 -x $n; done; pkill -9 -f [k]eystate.py; pkill -9 -f [x]i2log.py; rm -rf /tmp/.X*-lock /tmp/.X11-unix/* /tmp/xdg-wl /tmp/vk.fifo; true'
done
./p.sh exec lpeer /work/peer/start.sh 2>&1 | tail -1
./p.sh exec ctl /work/ctl.sh setup 2>&1 | tail -1
./p.sh exec ctl /work/wl.sh setup 2>&1 | tail -1
./p.sh exec lpeer bash -c 'DISPLAY=:87 setxkbmap -query | grep layout'
for f in steps typed xi2 keyprobe; do : > work/$f.log; done
setsid nohup ./run-probe.sh > run-probe.log 2>&1 < /dev/null &
echo REINIT-DONE
