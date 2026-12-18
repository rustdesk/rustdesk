source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
vm 'printf "[Autologin]\nUser=alice\nSession=plasma\n" > /etc/sddm.conf.d/autologin.conf; systemctl reboot' || true
sleep 20; wait_ssh; sleep 60
vm "$KD systemctl --user stop plasma-powerdevil.service; $KD sh -c 'echo WAYLAND_DISPLAY=\$WAYLAND_DISPLAY'"
vm 'loginctl unlock-sessions; loginctl list-sessions --no-legend'
qshot kde-start2
true
