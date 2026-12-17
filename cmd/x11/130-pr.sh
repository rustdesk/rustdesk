source $HOME/w/src/lib/common.sh
DE=x11
# SDDM keeps the cookie in /tmp/xauth_*, which the service finds through no process of this
# openbox session; its fallback is ~/.Xauthority.
sess 'cp "$XAUTHORITY" ~/.Xauthority; ls -l ~/.Xauthority'; vm "tail -3 /tmp/tray.log"
rebuild_pr && vm_rd_pr 
vm 'pid=$(pgrep -f "^/usr/share/rustdesk/rustdesk --server" | head -1); tr "\0" "\n" < /proc/$pid/environ | grep -E "^(DISPLAY|XAUTHORITY|WAYLAND_DISPLAY)="'
