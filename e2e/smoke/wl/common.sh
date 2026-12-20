# Sourced by every cmd/*.sh. Random per-run passwords; only encrypted output leaves the runner.
W=$HOME/w
SRC=$W/src
[ -s $W/pw ] || (umask 077; openssl rand -hex 8 > $W/pw)
OSPW=Os$(cat $W/pw)
RDPW=Rd$(cat $W/pw)
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -i $W/vmkey"
vm() { ssh $SSHO -p 2222 root@127.0.0.1 "$@"; }
vmcp() { scp $SSHO -P 2222 "$@"; }
mon() { echo "$*" | socat - UNIX-CONNECT:$W/mon.sock >/dev/null; }
shot() { mon "screendump $W/tmp.ppm"; sleep 2; convert $W/tmp.ppm "$W/out/$1.png" && echo "shot $1"; }
wait_ssh() { for i in $(seq 1 90); do vm true 2>/dev/null && return 0; sleep 5; done; echo "ssh timeout"; return 1; }
vm_state() {
  vm 'loginctl list-sessions --no-legend; for s in $(loginctl list-sessions --no-legend | awk "{print \$1}"); do echo "-- $s"; loginctl show-session $s -p Name -p Class -p Type -p State -p Active; done'
}
rd_procs() { vm 'ps -eo pid,user,args | grep -E "[r]ustdesk" | sed -E "s/--password [^ ]+/--password <x>/"'; }
# $1 = case, $2 = tag, $3 = extra env for case.py (optional). Runs case.py in the VM as root
# (evdev key state, fake CM handed to alice).
run_case() {
  vm "systemctl is-active rustdesk; ss -ltn | grep -c 21118"
  vm "cd /root/e2e && ${3:-} E2E_KEYS=evdev E2E_CM_UID=\$(id -u alice) RD_PW=$RDPW timeout 900 python3 case.py --case $1 --out /root/e2e/summary-$2-$1.json" > $W/out/case-$2-$1.txt 2>&1
  echo "case exit=$?"
  vmcp root@127.0.0.1:/root/e2e/summary-$2-$1.json $W/out/ || true
  echo "RESULT $2-$1:"
  grep -E ' (check |typing control|socket closed|sent Close|LCtrl still)|SwitchPermission|sent LCtrl' $W/out/case-$2-$1.txt | sed "s/^/RESULT $2-$1 /"
  tail -25 $W/out/case-$2-$1.txt
}
log_lines() { # $1 = tag
  vm 'for f in $(ls -t /home/alice/.local/share/logs/RustDesk/server/*.log /root/.local/share/logs/RustDesk/server/*.log 2>/dev/null | head -4); do echo "## $f"; grep -E "Change permission|uinput|wayland|Wayland|Connection opened|Connection closed|keyboard|Fixed|drm|DRM" $f | tail -60; done' | sed -E 's/\b[0-9]{9,10}\b/<id>/g' > $W/out/loglines-$1.txt 2>&1
  wc -l $W/out/loglines-$1.txt
}
