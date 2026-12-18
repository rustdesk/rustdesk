source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
vm "sudo -u alice setsid -f Xvfb :5 -screen 0 1600x1000x24 > /tmp/e2e/xvfb.log 2>&1 < /dev/null"; sleep 2
vm "$X5 setsid -f openbox > /tmp/e2e/openbox.log 2>&1 < /dev/null"; sleep 2
for V in base pr-full; do x11_test $V; done
