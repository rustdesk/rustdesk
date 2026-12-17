source $HOME/w/src/lib/common.sh
DE=hyprland
unplug_headless
rebuild_pr && vm_rd_pr Y
vm 'pid=$(pgrep -f "^/usr/share/rustdesk/rustdesk --server" | head -1); tr "\0" "\n" < /proc/$pid/environ | grep -E "^(DISPLAY|XAUTHORITY|WAYLAND_DISPLAY)="'
