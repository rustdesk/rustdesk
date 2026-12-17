source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=kde
echo "### why the CM goes away (last attempt)"
sess 'journalctl --user -b --since "-12min" --no-pager | grep -v AtSpiAdaptor | grep -i -E "rustdesk|cm|window|kwin_wayland.*(rustdesk|crash)" | tail -25 | cut -c1-250'
vm 'f=$(ls -t /home/alice/.local/share/logs/RustDesk/cm/*.log | head -1); echo $f; tail -25 $f | cut -c1-250'
echo "### A/B: the unmodified nightly library, same login"
vm 'mkdir -p /root/nl && cd /root/nl && tar -xf /root/nightly.pkg.tar.zst usr/share/rustdesk/lib/librustdesk.so && sha256sum usr/share/rustdesk/lib/librustdesk.so'
vm 'systemctl stop rustdesk; sleep 2; cp /root/nl/usr/share/rustdesk/lib/librustdesk.so /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 15; pgrep -a -f "[r]ustdesk --server"'
rc_start nightly
echo login >&3
sleep 3; shot kde-nightly-3s
sleep 6; shot kde-nightly-9s
sleep 12
cat $RCL
rc_end
vm 'f=$(ls -t /home/alice/.local/share/logs/RustDesk/server/*.log | head -1); grep -E "wayland|portal|restore|screencast|capturer|ERROR|WARN|connection manager|Connection closed" $f | grep -v -E "DEBUG|STUN|heartbeat|sysinfo|21116|21114|zbus" | tail -15 | cut -c1-260'
echo "### back to the PR library"
vm 'systemctl stop rustdesk; sleep 2; cp /root/lib-pr.so /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 12; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
