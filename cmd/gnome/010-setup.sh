source $HOME/w/src/lib/common.sh
setup_host
host_rd
boot_vm "-vga none"
guest_base "gnome-shell gdm gnome-console colord gst-plugin-pipewire gst-plugins-good gst-plugins-base python-gobject python-dbus pipewire wireplumber xorg-xwayland"
vm 'grep -v vkms /usr/lib/udev/rules.d/61-mutter.rules > /etc/udev/rules.d/61-mutter.rules
printf "[daemon]\nAutomaticLoginEnable=True\nAutomaticLogin=alice\n" > /etc/gdm/custom.conf
systemctl enable gdm; systemctl set-default graphical.target'
vm 'systemctl reboot' || true
sleep 20; wait_ssh; sleep 60
vm 'pacman -Q mutter gnome-shell colord; loginctl list-sessions --no-legend; for c in /sys/class/drm/card?; do echo "$c $(basename $(readlink -f $c/device/driver))"; done; journalctl -b -u gdm --no-pager | tail -5'
sess 'systemctl --user show-environment | grep -E "WAYLAND|DISPLAY|XDG_CURRENT"'
sess 'gsettings set org.gnome.desktop.screensaver lock-enabled false; gsettings set org.gnome.desktop.session idle-delay 0'
sess_bg kgx 'kgx -- watch -n 0.3 date'
sleep 5; vkms=1; vm 'vkms-crc 3'
