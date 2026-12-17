source $HOME/w/src/lib/common.sh
DE=kde
vm 'grep -v -E "DEBUG|STUN|heartbeat|sysinfo|21116|21114|Option update" /home/alice/.local/share/logs/RustDesk/server/rustdesk_r2026-12-17_15-48-53.log | grep -E "^\[2026-12-17 15:(49:[01]|49:[2-5]|50)" | tail -70 | cut -c1-260'
echo "### service"
vm 'cat /root/.local/share/logs/RustDesk/service/*.log 2>/dev/null | grep -E "^\[2026-12-17 15:(49|50:[01])" | grep -v DEBUG | tail -30 | cut -c1-260'
echo "### cm"
vm 'ls /home/alice/.local/share/logs/RustDesk/; cat /home/alice/.local/share/logs/RustDesk/cm/*.log 2>/dev/null | grep -E "^\[2026-12-17 15:(49|50:[01])" | grep -v DEBUG | tail -20 | cut -c1-260'
