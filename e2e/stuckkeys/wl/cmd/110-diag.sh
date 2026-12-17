set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vm 'ls -la /home/alice/.local/share/logs/RustDesk/ /home/alice/.local/share/logs/RustDesk/server/ /root/.local/share/logs/RustDesk/ 2>&1 | head -30'
vm 'f=$(ls -t /home/alice/.local/share/logs/RustDesk/server/*.log | head -1); echo "## $f"; tail -200 $f' | sed -E 's/\b[0-9]{9,10}\b/<id>/g' > $W/out/diag-server-log.txt
wc -l $W/out/diag-server-log.txt
vm 'f=$(ls -t /root/.local/share/logs/RustDesk/service/*.log 2>/dev/null | head -1); echo "## $f"; tail -80 $f' | sed -E 's/\b[0-9]{9,10}\b/<id>/g' > $W/out/diag-service-log.txt
vm 'journalctl -u rustdesk --no-pager -n 60' | sed -E 's/\b[0-9]{9,10}\b/<id>/g' > $W/out/diag-journal.txt
vm 'ls -la /dev/dri; ls -la /tmp/RustDesk-1000/ 2>&1'
