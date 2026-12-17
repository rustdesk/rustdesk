source $HOME/w/src/lib/common.sh
guest_base "plasma-workspace kwin konsole spectacle xdg-desktop-portal-kde pipewire wireplumber qt6-tools breeze"
autologin_reboot plasma
vm 'pacman -Q kwin plasma-workspace'
shot kde-00-boot
