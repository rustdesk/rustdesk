source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=kde
vm 'loginctl unlock-sessions'; mon "mouse_move 5 5" >/dev/null; sleep 2
echo "### login without the picker hook"
rc_start diag
echo login >&3
sleep 3; shot kde-diag-3s
sess 'python3 /usr/local/bin/kde-picker.py dump' 2>&1 | tail -30
sleep 5; shot kde-diag-8s
sess 'python3 /usr/local/bin/kde-picker.py dump' 2>&1 | tail -30
sleep 12; shot kde-diag-20s
cat $RCL
rc_end
vm 'f=$(ls -t /home/alice/.local/share/logs/RustDesk/server/*.log | head -1); grep -E "wayland|portal|restore|screencast|pipewire|capturer|ERROR|WARN|Connection closed|logon|login" $f | grep -v -E "DEBUG|STUN|heartbeat|sysinfo|21116|21114|zbus" | tail -25 | cut -c1-260'
