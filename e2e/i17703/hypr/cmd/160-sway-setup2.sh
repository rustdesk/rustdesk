source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Back from GDM to SDDM, autologin into sway.
vm 'systemctl disable gdm; systemctl enable sddm; printf "[Autologin]\nUser=alice\nSession=sway\n" > /etc/sddm.conf.d/autologin.conf; systemctl reboot' || true
sleep 20; wait_ssh; sleep 40
vm 'loginctl list-sessions --no-legend; ls /run/user/1000/'
ds swaymsg -t get_outputs | jq -c '.[] | {name, rect}'
qshot sway-start2
true
