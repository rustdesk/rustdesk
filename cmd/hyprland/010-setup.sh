source $HOME/w/src/lib/common.sh
setup_host
host_rd
boot_vm "-vga none"
guest_base "hyprland foot grim xdg-desktop-portal-hyprland mesa gammastep"
vm 'install -d -o alice -g alice /home/alice/.config /home/alice/.config/hypr'
vmcp $F/hyprland.lua root@127.0.0.1:/home/alice/.config/hypr/hyprland.lua; vm 'chown alice: /home/alice/.config/hypr/hyprland.lua'
autologin_reboot hyprland
vm 'pacman -Q hyprland aquamarine; vkms-crc 3'
