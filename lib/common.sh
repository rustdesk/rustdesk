# Sourced by every cmd/*.sh. Throwaway credentials only: logs and this branch are public.
W=$HOME/w
OSPW=e2epw5k
RDPW=e2eRDw3m
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -i $W/vmkey"
vm() { ssh $SSHO -p 2222 root@127.0.0.1 "$@"; }
vmcp() { scp $SSHO -P 2222 "$@"; }
mon() { echo "$*" | socat - UNIX-CONNECT:$W/mon.sock >/dev/null; }
shot() { mon "screendump $W/tmp.ppm"; sleep 2; convert $W/tmp.ppm "$W/out/$1.png" && echo "shot $1"; }
typestr() { local s=$1 i; for ((i=0; i<${#s}; i++)); do mon "sendkey ${s:i:1}"; sleep 0.15; done; }
wait_ssh() { for i in $(seq 1 90); do vm true 2>/dev/null && return 0; sleep 5; done; echo "ssh timeout"; return 1; }
vm_state() {
  vm 'loginctl list-sessions --no-legend; for s in $(loginctl list-sessions --no-legend | awk "{print \$1}"); do echo "-- $s"; loginctl show-session $s -p Name -p Seat -p Class -p Type -p State -p LockedHint; done'
}
collect_logs() { # $1 = tag
  vm "tar czf /tmp/logs.tgz /root/.local/share/logs/RustDesk /home/alice/.local/share/logs/RustDesk /var/lib/gdm*/.local/share/logs/RustDesk /run/gdm3/home/gdm-greeter/.local/share/logs/RustDesk /var/log/rustdesk* 2>/dev/null; journalctl -u rustdesk --no-pager -o short-precise > /tmp/rustdesk-journal.log 2>&1; true"
  mkdir -p "$W/out/logs-$1"
  vmcp root@127.0.0.1:/tmp/logs.tgz "$W/out/logs-$1/server-logs.tgz" || true
  vmcp root@127.0.0.1:/tmp/rustdesk-journal.log "$W/out/logs-$1/" || true
  vmcp root@127.0.0.1:/root/kbd.log "$W/out/logs-$1/" 2>/dev/null || true
  cp -r $HOME/.local/share/logs/RustDesk "$W/out/logs-$1/client" 2>/dev/null || true
}
kbd_rec_start() { vm 'systemctl stop kbdrec 2>/dev/null; rm -f /root/kbd.log; systemd-run --unit=kbdrec -p StandardOutput=append:/root/kbd.log -p StandardError=append:/root/kbd.log stdbuf -oL libinput debug-events --show-keycodes >/dev/null'; }
client_start() { # $1 = client dir, $2 = log tag
  ( cd "$1/usr/share/rustdesk" && DISPLAY=:1 LIBGL_ALWAYS_SOFTWARE=1 setsid ./rustdesk --connect 127.0.0.1 --password "$RDPW" > "$W/out/client-$2.log" 2>&1 < /dev/null & )
}
client_stop() { pkill -x rustdesk || true; sleep 3; }
hostshot() { DISPLAY=:1 import -window root "$W/out/$1.png" && echo "hostshot $1"; }
seed_client_config() {
  mkdir -p $HOME/.config/rustdesk/peers
  printf "[options]\ncustom-rendezvous-server = '127.0.0.1'\n" > $HOME/.config/rustdesk/RustDesk2.toml
  printf "lock_after_session_end = true\n\n[options]\nauto-login = 'Y'\nos-password = '%s'\n" "$OSPW" > $HOME/.config/rustdesk/peers/127.0.0.1.toml
}
vm_rd_setup() {
  vm "rustdesk --option custom-rendezvous-server 127.0.0.1; rustdesk --option direct-server Y; rustdesk --option allow-drm-capture Y; rustdesk --password $RDPW"
  sleep 2
  vm 'systemctl restart rustdesk; sleep 8; systemctl is-active rustdesk; ss -ltnp | grep 21118; grep -E "direct-server|drm|rendezvous" /root/.config/rustdesk/RustDesk2.toml'
}
reboot_to_gdm() { vm 'systemctl reboot' || true; sleep 25; wait_ssh; sleep 50; vm_state; }
# Edit the file the client itself wrote: a hand-written one was replaced with defaults on first start.
seed_peer_options() {
  python3 - "$HOME/.config/rustdesk/peers/127.0.0.1.toml" "$OSPW" <<'PY'
import re, sys
p, pw = sys.argv[1], sys.argv[2]
s = open(p).read()
s = re.sub(r"(?m)^lock_after_session_end = .*$", "lock_after_session_end = true", s)
s = re.sub(r"(?m)^auto-login = .*\n", "", s)
s = re.sub(r"(?m)^os-password = .*\n", "", s)
s = s.replace("[options]\n", "[options]\nauto-login = 'Y'\nos-password = '%s'\n" % pw, 1)
open(p, "w").write(s)
PY
  grep -n "lock_after_session_end\|auto-login\|os-password" "$HOME/.config/rustdesk/peers/127.0.0.1.toml"
}

HOSTIP=$(cat $W/hostip 2>/dev/null)
server_log_autologin() { vm 'grep -rah "Auto login" /root/.local/share/logs/RustDesk /home/alice/.local/share/logs/RustDesk /var/lib/gdm*/.local/share/logs/RustDesk /run/gdm3/home/gdm-greeter/.local/share/logs/RustDesk 2>/dev/null | tail -5'; }
rd_keys() { vm 'grep -c "KEYBOARD_KEY" /root/kbd.log; grep "KEYBOARD_KEY\|===" /root/kbd.log | tail -45'; }
mark() { vm "echo '=== $*' >> /root/kbd.log"; }
# $1 = web build (pr or main), $2 = tag, $3 = seconds to keep the session open
web_session() {
  (cd $W/drv && timeout 300 node drive.mjs "http://127.0.0.1:$([ "$1" = pr ] && echo 8101 || echo 8102)/e2e.html" \
    "$(cat $W/peerid)" "$RDPW" "$OSPW" "$HOSTIP" "$(cat $W/srv/id_ed25519.pub)" "$3" "$W/out/web-$2.png") > "$W/out/web-$2.log" 2>&1
  echo "web session $2 ($1) exit=$?"; grep -E "event|loginDialog|dialog|pageerror|peer options|closed" "$W/out/web-$2.log" | cut -c1-220 | head -25
}
lockedhint() { vm 'loginctl show-session $(loginctl list-sessions --no-legend | awk "\$4==\"seat0\"{print \$1}" | head -1) -p LockedHint'; }
# GNOME locks an idle screen after a few minutes; keep the steps' starting state ours.
no_idle_lock() { vm 'runuser -u alice -- env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u alice)/bus gsettings set org.gnome.desktop.session idle-delay 0; runuser -u alice -- env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u alice)/bus gsettings get org.gnome.desktop.session idle-delay'; }
unlock_if_locked() { if lockedhint | grep -q yes; then mark "locked before the step: unlock by hand"; mon "sendkey esc"; sleep 3; typestr $OSPW; mon "sendkey ret"; sleep 8; fi; lockedhint; }
