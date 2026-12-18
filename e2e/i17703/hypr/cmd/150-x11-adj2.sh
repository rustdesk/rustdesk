source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Rerun of 085. Xvfb reports a 1280x1024 RandR output whatever -screen says, so use that size.
vm 'pacman -S --noconfirm --needed xorg-xrandr xorg-xdpyinfo > /dev/null 2>&1; install -d -o alice -g alice -m 700 /tmp/e2e'
vm "sudo -u alice setsid -f Xvfb :5 -screen 0 1280x1024x24 > /tmp/e2e/xvfb.log 2>&1 < /dev/null"; sleep 2
vm "$X5 setsid -f openbox > /tmp/e2e/openbox.log 2>&1 < /dev/null"; sleep 2
vm "$X5 xdpyinfo | grep dimensions; $X5 xrandr --query | head -5"
for V in base pr; do x11_adj_test $V; done
vm 'pkill -f "Xvfb :5"; true'
true
