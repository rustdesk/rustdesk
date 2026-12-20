source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
vmcp $F/files/gnome-setup.sh $F/files/e2e-gwin $F/files/e2e-gmode root@127.0.0.1:/usr/local/bin/
vm 'chmod 755 /usr/local/bin/e2e-gwin /usr/local/bin/e2e-gmode /usr/local/bin/gnome-setup.sh
/usr/local/bin/gnome-setup.sh > /tmp/gnome-setup.log 2>&1; cat /tmp/gnome-setup.log; systemctl reboot' || true
sleep 20; wait_ssh; sleep 60
vm 'loginctl list-sessions --no-legend; systemctl is-active gdm; ls /run/user/1000/'
vm "$DS e2e-gwin -e 'Main.overview.hide(); [global.context.unsafe_mode, Main.overview.visible, global.display.get_size()]'"
vm "$DS gsettings get org.gnome.mutter auto-maximize"
qshot gnome-start
true
