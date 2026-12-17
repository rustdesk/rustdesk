set -x
source $HOME/w/src/e2e/i17427/hypr/lib.sh
cd $W
vmcp $F/files/hyprland.lua root@127.0.0.1:/tmp/
vmcp $F/files/e2e-session-start $F/files/e2e-bind-hit $F/files/e2e-launch root@127.0.0.1:/usr/local/bin/
vmcp $E/control.py root@127.0.0.1:/usr/local/bin/e2e-control.py
vm 'chmod 755 /usr/local/bin/e2e-*
install -d -o alice -g alice /home/alice/.config /home/alice/.config/hypr
install -o alice -g alice -m 644 /tmp/hyprland.lua /home/alice/.config/hypr/
mkdir -p /etc/sddm.conf.d; printf "[Autologin]\nUser=alice\nSession=hyprland\n" > /etc/sddm.conf.d/autologin.conf
systemctl enable sddm; systemctl set-default graphical.target'
vm 'systemctl reboot' || true
sleep 20; wait_ssh; sleep 40
vm 'loginctl list-sessions --no-legend; for s in $(loginctl list-sessions --no-legend | awk "{print \$1}"); do loginctl show-session $s -p Name -p Type -p Class -p State -p Active; done; pgrep -a -u alice -f "Hyprland"; cat /tmp/e2e-session.log; ls -l /run/user/1000/'
hy hyprctl version | head -3
hy hyprctl monitors
hy hyprctl devices
