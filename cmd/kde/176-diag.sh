source $HOME/w/src/lib/common.sh
DE=kde
vm 'ls -la /home/alice/.local/share/logs/RustDesk/server/'
vm 'cat /home/alice/.local/share/logs/RustDesk/server/*.log | grep -E "^\[2026-12-17 15:(49|5[01])" | grep -v -E "DEBUG|Option update|wakelock|STUN|heartbeat|sysinfo|21116|21114" | grep -i -E "error|warn|portal|pipewire|wayland|capture|display|panic|closed|screencast|stream|privacy|restore_token|remote|login|logon" | sort | tail -80 | cut -c1-260'
