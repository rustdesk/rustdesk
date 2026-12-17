source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
echo "### the SetCrtcGamma backend (GNOME 42-48), forced on this Mutter by an e2e-only build without the calibration literal"
vmcp $F/rebuild-legacy.sh $F/lp.diff root@127.0.0.1:/root/
vmcp $F/gamma-rewrite.py root@127.0.0.1:/usr/local/bin/; vm 'chmod 755 /usr/local/bin/gamma-rewrite.py'
vm "chmod +x /root/rebuild-legacy.sh; rm -f /root/rebuild-legacy.log; systemd-run --unit=rdrebuildlegacy -p Nice=10 /root/rebuild-legacy.sh"
for i in $(seq 1 300); do vm 'grep -qE "LEGACY-BUILD-DONE|FAILED" /root/rebuild-legacy.log' && break; sleep 10; done
vm 'grep -E "E2eNoCalibrateMonitor|FAILED|LEGACY-BUILD-DONE|Finished|^error|[0-9a-f]{64} " /root/rebuild-legacy.log | tail -8'
vm 'grep -q LEGACY-BUILD-DONE /root/rebuild-legacy.log' || exit 1
vm "systemctl stop rustdesk; sleep 2; cp /root/lib-legacy.so /usr/share/rustdesk/lib/librustdesk.so && sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 12; pgrep -a -f '[r]ustdesk --server'"
basic
killed
echo "### another program writes identity ramps while privacy mode is on"
rc_start rewrite
rc login; rc on; sleep 1; screen legacy-on
sess 'python3 /usr/local/bin/gamma-rewrite.py'
sleep 1.5; screen legacy-rewritten
rc off; sleep 1; screen legacy-off
rc_end
rdlogs "Privacy mode" 10
echo "### back to the PR library"
vm "systemctl stop rustdesk; sleep 2; cp /root/lib-pr.so /usr/share/rustdesk/lib/librustdesk.so && sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 12"
