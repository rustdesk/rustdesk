#!/bin/bash
# f1-plan.sh: base (master Dart) vs pr (#17754 CI deb), X11 controller, map mode, F1 x 2 per session, 3 rounds.
cd ~/rd-e2e-blur
for v in base pr; do rm -rf opt/$v; mkdir -p opt/$v; done
dpkg-deb -x build/rustdesk-base.deb opt/base; dpkg-deb -x build/ci.deb opt/pr
./p.sh start ctl >/dev/null
./p.sh exec ctl bash -c 'for n in rustdesk Xvfb openbox xterm; do pkill -9 -x $n; done; rm -rf /tmp/.X89-lock /tmp/.X11-unix/X89; true'
E="./p.sh exec ctl /work/ctl.sh"
$E setup
echo base > work/build; $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2; $E peercfg map false false; $E kill >/dev/null
for r in 1 2 3; do for v in base pr; do
  echo $v > work/build; $E kill >/dev/null; $E connect >/dev/null; sleep 22; $E focus >/dev/null; sleep 2
  for i in 1 2; do ./p.sh exec ctl bash /work/f1.sh "$v-$r-$i" >/dev/null; done
  $E kill >/dev/null
done; done
./p.sh stop -t 5 ctl >/dev/null
echo F1-DONE
