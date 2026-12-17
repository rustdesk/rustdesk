# Sourced by every cmd/*.sh. Throwaway credentials only: logs and the -out branch are public.
W=$HOME/w
E=$W/src/e2e/i17427
F=$E/hypr
OSPW=e2epass1
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -i $W/vmkey"
vm() { ssh $SSHO -p 2222 root@127.0.0.1 "$@"; }
vmcp() { scp $SSHO -P 2222 "$@"; }
mon() { echo "$*" | socat - UNIX-CONNECT:$W/mon.sock >/dev/null; }
wait_ssh() { for i in $(seq 1 120); do vm true 2>/dev/null && return 0; sleep 5; done; echo "ssh timeout"; return 1; }
# Run a command as alice inside her Hyprland session.
HY='H=$(ls /run/user/1000/hypr/ 2>/dev/null | head -1); sudo -u alice env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE=$H DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus'
hy() { vm "$HY $*"; }
redact() { # $@ = files under $W/out
  [ -s $W/rdpw ] || return 0
  local pw; pw=$(cat $W/rdpw)
  for f in "$@"; do [ -f "$f" ] && sed -i "s/$pw/REDACTED/g" "$f"; done
  if grep -rqF "$pw" $W/out; then echo "password in out, wiping"; rm -rf $W/out/*; fi
}
