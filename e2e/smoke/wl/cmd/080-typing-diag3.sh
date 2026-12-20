set -x
source $HOME/w/src/e2e/smoke/wl/common.sh
# Letter keys again, observed with libinput debug-events (all devices, relative times) plus the list of
# RustDesk uinput devices: master CI deb (installed by 070), then the official 1.5.5 deb.
diag() {
  vm 'for f in /sys/class/input/event*/device/name; do echo "$f: $(cat $f)"; done | grep -i rustdesk'
  vm "cd /root/e2e; (timeout 25 stdbuf -oL libinput debug-events --show-keycodes > ev3-$1.log 2>&1 &); sleep 3; E2E_TYPE_HOLD=1 E2E_KEYS=evdev E2E_CM_UID=\$(id -u alice) RD_PW=$RDPW timeout 20 python3 case.py --case drop --out /root/e2e/summary-diag3-$1.json > case-diag3-$1.txt 2>&1; echo case=\$?; grep -E 'typing|sent (LShift|H|I) ' case-diag3-$1.txt; sleep 4; echo '-- libinput'; grep -E 'KEYBOARD_KEY|DEVICE_ADDED.*(RustDesk|uinput)' ev3-$1.log | head -40"
}
vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so'
diag master
vm 'dpkg -i /root/rel.deb > /tmp/dpkg-rel2.log 2>&1; echo dpkg=$?; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
vm 'systemctl restart rustdesk; for i in $(seq 1 120); do ss -ltn | grep -q 21118 && break; sleep 2; done; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118'
diag rel155
