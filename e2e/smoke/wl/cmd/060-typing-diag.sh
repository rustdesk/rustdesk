set -x
source $HOME/w/src/e2e/smoke/wl/common.sh
# Letter keys in map mode on the Wayland (uinput) host: master CI deb 65131e611, then the official 1.5.5 deb.
vmcp $SRC/e2e/smoke/case.py $SRC/e2e/smoke/wl/evlog.py root@127.0.0.1:/root/e2e/
diag() {
  vm "cd /root/e2e; (timeout 45 python3 evlog.py > ev-$1.log 2>&1 &); sleep 2; E2E_TYPE_HOLD=1 E2E_KEYS=evdev E2E_CM_UID=\$(id -u alice) RD_PW=$RDPW timeout 300 python3 case.py --case default --out /root/e2e/summary-diag-$1.json > case-diag-$1.txt 2>&1; echo case=\$?; grep -E 'typing|sent (LShift|H|I) ' case-diag-$1.txt; echo '-- uinput events'; cat ev-$1.log"
  vmcp root@127.0.0.1:/root/e2e/summary-diag-$1.json root@127.0.0.1:/root/e2e/case-diag-$1.txt root@127.0.0.1:/root/e2e/ev-$1.log $W/out/ || true
}
vm 'dpkg -l rustdesk | tail -1; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
diag master
curl -sfLo $W/rel.deb https://github.com/rustdesk/rustdesk/releases/download/1.5.5/rustdesk-1.5.5-x86_64.deb
echo "351ad84e10042e061170287ef5332c9fd8d2c8a41596441ea1fefbc452f4f26f  $W/rel.deb" | sha256sum -c || exit 1
vmcp $W/rel.deb root@127.0.0.1:/root/rel.deb
vm 'dpkg -i /root/rel.deb > /tmp/dpkg-rel.log 2>&1; echo dpkg=$?; dpkg -l rustdesk | tail -1; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
vm 'systemctl restart rustdesk; for i in $(seq 1 120); do ss -ltn | grep -q 21118 && break; sleep 2; done; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118'
rd_procs
diag rel155
