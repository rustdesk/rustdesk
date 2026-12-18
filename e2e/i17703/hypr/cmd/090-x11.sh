source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
# X11 (Xvfb + openbox), base and the final pr build.
vm 'install -d -o alice -g alice -m 700 /tmp/e2e'
vm "sudo -u alice setsid -f Xvfb :5 -screen 0 1600x1000x24 > /tmp/e2e/xvfb.log 2>&1 < /dev/null"; sleep 2
vm "$X5 setsid -f openbox > /tmp/e2e/openbox.log 2>&1 < /dev/null"; sleep 2
for V in base pr; do x11_test $V; done
true
