source $HOME/w/src/lib/common.sh
DE=kde
echo "### why the portal login does not finish"
vm 'coredumpctl list --no-pager 2>/dev/null | tail -5'
vm 'f=$(ls -t /home/alice/.local/share/logs/RustDesk/server/*.log | head -1); echo $f; grep -E "^\[2026-12-17 15:(4[89]|5[0-4])" $f | grep -v -E "DEBUG|Option update|wakelock" | grep -i -E "error|warn|portal|pipewire|wayland|capture|display|panic|closed|screencast|stream|privacy" | tail -60 | cut -c1-300'
sess 'journalctl --user -b --since "15:49:00" --until "15:54:00" --no-pager | grep -i -E "portal|pipewire|kwin|screencast|rustdesk" | tail -40 | cut -c1-300'
sess 'qdbus6 org.kde.KWin /KWin supportInformation | grep -E "^KWin version|^Qt Version|Compositing Type|^Platform" | head'
vm 'pacman -Q xdg-desktop-portal xdg-desktop-portal-kde pipewire kwin 2>/dev/null'
