source $HOME/w/src/lib/common.sh
setup_host
host_rd
boot_vm "-device virtio-vga,xres=1920,yres=1080"
guest_base "plasma-workspace kwin konsole spectacle xdg-desktop-portal-kde pipewire wireplumber qt6-tools breeze at-spi2-core plasma-desktop python-xlib libnotify python-gobject python-dbus gst-plugin-pipewire gst-plugins-good gst-plugins-base"
vm 'install -d -o alice -g alice /home/alice/.config /home/alice/.config/environment.d; echo QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1 > /home/alice/.config/environment.d/a11y.conf; chown alice: /home/alice/.config/environment.d/a11y.conf'
autologin_reboot plasma
vm 'pacman -Q kwin plasma-workspace'
shot kde-00-boot
