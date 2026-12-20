set -x
source $HOME/w/src/e2e/smoke/wl/common.sh
# Same as 060 with relative event times and the kernel key state read right after each event:
# the official 1.5.5 deb (installed by 060) first, then the master CI deb of 65131e611 again.
vmcp $SRC/e2e/smoke/wl/evlog.py root@127.0.0.1:/root/e2e/
diag() {
  vm "cd /root/e2e; (timeout 30 python3 evlog.py > ev2-$1.log 2>&1 &); sleep 2; E2E_TYPE_HOLD=1 E2E_KEYS=evdev E2E_CM_UID=\$(id -u alice) RD_PW=$RDPW timeout 40 python3 case.py --case drop --out /root/e2e/summary-diag2-$1.json > case-diag2-$1.txt 2>&1; echo case=\$?; grep -E 'typing|sent (LShift|H|I) ' case-diag2-$1.txt; sleep 2; echo '-- uinput events'; cat ev2-$1.log"
}
vm 'dpkg -l rustdesk | tail -1; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
diag rel155
vm 'dpkg -i /root/rd.deb > /tmp/dpkg-rd.log 2>&1; echo dpkg=$?; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
vm 'systemctl restart rustdesk; for i in $(seq 1 120); do ss -ltn | grep -q 21118 && break; sleep 2; done; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118'
diag master
