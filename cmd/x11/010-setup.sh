source $HOME/w/src/lib/common.sh
setup_host
host_rd
boot_vm "-vga none"
guest_base "xorg-server openbox xterm xorg-xrandr xorg-xset xorg-xwd procps-ng"
vm 'install -d -o alice -g alice /home/alice/.config /home/alice/.config/openbox
printf "dbus-update-activation-environment --systemd DISPLAY XAUTHORITY &\nxterm -e watch -n 0.3 date &\n" > /home/alice/.config/openbox/autostart; chown alice: /home/alice/.config/openbox/autostart'
autologin_reboot openbox
vm 'pacman -Q xorg-server; vkms-crc 3; grep -E "modeset|Output|vkms|LoadModule" /var/log/Xorg.0.log /home/alice/.local/share/xorg/Xorg.0.log 2>/dev/null | head -20'
