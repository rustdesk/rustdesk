source $HOME/w/src/lib/common.sh
setup_host
host_rd
boot_vm "-vga none"
guest_base "sway foot grim xdg-desktop-portal-wlr procps-ng"
vm 'echo WLR_RENDERER=pixman >> /etc/environment; install -d -o alice -g alice /home/alice/.config /home/alice/.config/sway'
vmcp $F/sway.config root@127.0.0.1:/home/alice/.config/sway/config; vm 'chown alice: /home/alice/.config/sway/config'
autologin_reboot sway
vm 'pacman -Q sway wlroots0.19 wlroots0.20 2>/dev/null; vkms-crc 3'
