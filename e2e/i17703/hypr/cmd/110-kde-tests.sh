source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
vm 'install -d -o alice -g alice -m 700 /tmp/e2e'
vmcp $W/rdpw root@127.0.0.1:/tmp/e2e/pw
vm 'chown alice:alice /tmp/e2e/pw; chmod 600 /tmp/e2e/pw'
# Probe: what the window runner and getWindowInfo return.
kd e2e-launch /opt/rd-base/usr/share/rustdesk/rustdesk /tmp/e2e/probe.log; sleep 15
kd busctl --user --json=short call org.kde.KWin /WindowsRunner org.kde.krunner1 Match s RustDesk; echo
id=$(kd busctl --user --json=short call org.kde.KWin /WindowsRunner org.kde.krunner1 Match s RustDesk | jq -r '.data[0][0][0]' | sed 's/^[0-9]*_//')
kd busctl --user --json=short call org.kde.KWin /KWin org.kde.KWin getWindowInfo s "'$id'" | jq -c '.data[0] | with_entries(.value = .value.data)'
echo "kgeo: $(kgeo RustDesk)"
P=$(vm cat /tmp/e2e/rd.pid); vm "kill -TERM -- -$P; sleep 2; kill -KILL -- -$P 2>/dev/null; true"; sleep 2
for V in base pr-full; do kde_test $V main '^RustDesk$'; done
for V in base pr-full; do kde_test $V file-transfer 'File Transfer' --file-transfer 10.0.2.2:21118 --password @PW@; done
