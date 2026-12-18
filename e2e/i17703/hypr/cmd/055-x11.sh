source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# X11 (Xvfb + openbox at Xvfb's RandR size); the X11 client environment has no HYPRLAND_INSTANCE_SIGNATURE.
vm "sudo -u alice setsid -f Xvfb :5 -screen 0 1280x1024x24 > /tmp/e2e/xvfb.log 2>&1 < /dev/null"; sleep 2
vm "$X5 setsid -f openbox > /tmp/e2e/openbox.log 2>&1 < /dev/null"; sleep 2
x11_test pr
x11_adj_test pr
vm 'pkill -f "Xvfb :5"; true'
true
