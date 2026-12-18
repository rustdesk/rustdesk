source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Back to GDM + GNOME (the extension and gsettings from cmd/110 persist in alice's home).
vm 'systemctl disable sddm; systemctl enable gdm; systemctl reboot' || true
sleep 20; wait_ssh; sleep 60
vm 'loginctl list-sessions --no-legend; systemctl is-active gdm'
vm "$DS e2e-gwin -e 'Main.overview.hide(); [global.context.unsafe_mode, Main.overview.visible, global.display.get_size()]'"
qshot gnome-start3
true
