source $HOME/w/src/lib/common.sh
DE=kde
sess "kwriteconfig6 --file powerdevilrc --group AC --group Display --key TurnOffDisplayWhenIdle false; kwriteconfig6 --file powerdevilrc --group AC --group Display --key DimDisplayWhenIdle false; kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false; qdbus6 org.kde.Solid.PowerManagement /org/kde/Solid/PowerManagement refreshStatus"
rebuild_pr && vm_rd_pr 
vm 'pid=$(pgrep -f "^/usr/share/rustdesk/rustdesk --server" | head -1); tr "\0" "\n" < /proc/$pid/environ | grep -E "^(DISPLAY|XAUTHORITY|WAYLAND_DISPLAY)="'
