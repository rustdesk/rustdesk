# Sourced by every cmd/*.sh. Throwaway credentials only: logs and this branch are public.
W=$HOME/w
SRC=$W/src
E=$SRC/e2e/i17719
OSPW=e2epass1
RDPW=e2eRDpw7
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -i $W/vmkey"
vm() { ssh $SSHO -p 2222 root@127.0.0.1 "$@" < /dev/null; }
vmcp() { scp $SSHO -P 2222 "$@"; }
mon() { echo "$*" | socat - UNIX-CONNECT:$W/mon.sock >/dev/null; }

shot_ctl() { DISPLAY=:1 import -window root "$W/out/$1-ctl.png" && echo "shot_ctl $1"; }
wait_ssh() { for i in $(seq 1 90); do vm true 2>/dev/null && return 0; sleep 5; done; echo "ssh timeout"; return 1; }
redact() { sed -E 's/\b[0-9]{9,10}\b/<id>/g'; }
vm_state() {
  vm 'loginctl list-sessions --no-legend; for s in $(loginctl list-sessions --no-legend | awk "{print \$1}"); do echo "-- $s"; loginctl show-session $s -p Name -p Class -p Type -p State -p Active; done'
}
rd_procs() { vm 'ps -eo pid,user,args | grep -E "[r]ustdesk" | sed -E "s/--password [^ ]+/--password <x>/"'; }
wait_listen() { vm 'for i in $(seq 1 90); do ss -ltn | grep -q 21118 && break; sleep 1; done; systemctl is-active rustdesk; ss -ltn | grep -c 21118'; }
start_ctl() {
  pkill -f "[c]tl/usr/share/rustdesk/rustdesk" ; sleep 2
  HOME=$W/ctlhome DISPLAY=:1 nohup $W/ctl/usr/share/rustdesk/rustdesk --connect 127.0.0.1 --password $RDPW > $W/ctl.log 2>&1 &
  sleep "${1:-35}"
}
stop_ctl() { pkill -f "[c]tl/usr/share/rustdesk/rustdesk"; sleep 3; }
shot_vm() { mon "screendump $W/tmp0.ppm"; sleep 2; convert $W/tmp0.ppm "$W/out/$1-vm.png"; echo "shot_vm $1"; }
# What capture served the session: the lines that say DRM worked, failed on the format, or fell back.
cap_lines() { vm 'python3 /root/e2e/ld.py show "fourcc|scanout|first frame|unsupported|capture error|falling back|Wayland portal|pipewire|PipeWire|drm: availability|waiting for image|drmtap"' | redact; }
