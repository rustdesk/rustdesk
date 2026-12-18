source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
vmcp $F/files/sway-config root@127.0.0.1:/tmp/
vm 'install -d -o alice -g alice /home/alice/.config/sway; install -o alice -g alice -m 644 /tmp/sway-config /home/alice/.config/sway/config
printf "[Autologin]\nUser=alice\nSession=sway\n" > /etc/sddm.conf.d/autologin.conf; ls /usr/share/wayland-sessions/; systemctl reboot' || true
sleep 20; wait_ssh; sleep 40
vm 'loginctl list-sessions --no-legend; ls /run/user/1000/'
ds swaymsg -t get_version
ds swaymsg -t get_outputs | jq -c '.[] | {name, rect}'
qshot sway-start
true
