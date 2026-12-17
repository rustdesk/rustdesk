#!/bin/bash
# Throwaway e2e harness for issue #17427 (not for merge).
# Controller: the variant's Flutter client under headless sway (Wayland only,
# Xwayland off). Peer: a real `rustdesk --server` of the same build in an
# ubuntu:24.04 container on Xvfb, reached by direct IP 127.0.0.1:21118.
# For each sub-window type: count inhibit_shortcuts requests in the client's
# WAYLAND_DEBUG trace and press Super+W (a sway binding) while it has focus.
#   run.sh <variant> <deb> <out-dir>
set -euo pipefail
V=$1
DEB=$(realpath "$2")
OUT=$(realpath -m "$3")
E=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"
export DEBIAN_FRONTEND=noninteractive

sudo apt-get update -qq
sudo apt-get install -y -qq sway wtype grim jq python3-gi gir1.2-gtk-3.0 dbus-x11 \
  libegl1 libgles2 libgl1 libegl-mesa0 libgbm1 libgl1-mesa-dri >/dev/null
dpkg-deb -f "$DEB" Depends > "$OUT/depends.txt"
sudo apt-get satisfy -y -qq "$(cat "$OUT/depends.txt")" >/dev/null
sudo rm -rf /opt/rd && sudo mkdir -p /opt/rd && sudo dpkg-deb -x "$DEB" /opt/rd
RD=/opt/rd/usr/share/rustdesk/rustdesk
{
  echo "variant=$V image=${ImageOS:-?} ${ImageVersion:-?}"
  sha256sum "$RD" /opt/rd/usr/share/rustdesk/lib/libapp.so /opt/rd/usr/share/rustdesk/lib/librustdesk.so
  sway --version
  dpkg-query -W sway wtype libgtk-3-0t64 libwayland-client0 mesa-libgallium 2>/dev/null || true
} | tee "$OUT/versions.txt"

SEC=$RUNNER_TEMP/secret
mkdir -p "$SEC"
head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 16 > "$SEC/pw"
PW=$(cat "$SEC/pw")
echo "::add-mask::$PW"
redact() {
  grep -rlF "$PW" "$OUT" 2>/dev/null | while read -r f; do sed -i "s/$PW/REDACTED/g" "$f"; done
  if grep -rqF "$PW" "$OUT"; then echo "::error::password still in output"; rm -rf "$OUT"; exit 1; fi
}
trap redact EXIT

# Peer
docker run -d --name peer --network host -v /opt/rd:/opt/rd:ro -v "$E":/e2e:ro \
  -v "$OUT":/e2e-out:ro -v "$SEC":/e2e-secret:ro ubuntu:24.04 bash /e2e/peer.sh >/dev/null
for _ in $(seq 1 240); do ss -ltn | grep -q ':21118 ' && break; sleep 1; done
if ! ss -ltn | grep -q ':21118 '; then docker logs peer; exit 1; fi
echo "peer listening on 21118"

# Controller session: headless sway, no Xwayland, so GTK must use Wayland.
export XDG_RUNTIME_DIR=$RUNNER_TEMP/xdg
mkdir -p -m 700 "$XDG_RUNTIME_DIR"
unset DISPLAY
export E2E_OUT=$OUT
eval "$(dbus-launch --sh-syntax)"
cat > "$RUNNER_TEMP/sway.cfg" <<EOF
xwayland disable
output HEADLESS-1 resolution 1600x1000
bindsym Mod4+w exec $E/bind-hit.sh
EOF
WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
  sway -d -c "$RUNNER_TEMP/sway.cfg" > "$OUT/sway.log" 2>&1 &
for _ in $(seq 1 30); do ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock >/dev/null 2>&1 && break; sleep 1; done
WAYLAND_DISPLAY=$(cd "$XDG_RUNTIME_DIR" && ls wayland-* | grep -v lock | head -1)
SWAYSOCK=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock | head -1)
export WAYLAND_DISPLAY SWAYSOCK
swaymsg -t get_outputs | jq -r '.[] | "\(.name) \(.current_mode.width)x\(.current_mode.height)"'
# A keyboard that stays in the seat, as a real one does: without it the seat
# gains a keyboard only while each wtype runs, so windows get keyboard focus
# (and request their inhibitor) only after the first key is already handled.
wtype -k Shift_L -s 86400000 &
sleep 1

tree() { swaymsg -t get_tree; }
newest_con_of_pid() { tree | jq -r --argjson p "$1" '[.. | objects | select(.pid? == $p) | .id] | max // empty'; }
focus() { swaymsg "[con_id=$1] focus" >/dev/null; }
hits() { if [ -f "$OUT/binds.log" ]; then wc -l < "$OUT/binds.log"; else echo 0; fi; }
press_n() { # Super+W n times, returns how many reached the sway binding
  local h0 k
  h0=$(hits)
  for k in $(seq 1 "$1"); do wtype -M logo -k w -m logo; sleep 0.7; done
  sleep 1
  echo $(( $(hits) - h0 ))
}

GDK_BACKEND=wayland python3 "$E/control.py" > "$OUT/control.log" 2>&1 &
CPID=$!
for _ in $(seq 1 30); do CTRL=$(newest_con_of_pid $CPID); [ -n "$CTRL" ] && break; sleep 1; done
[ -n "${CTRL:-}" ] || { echo "control window missing"; exit 1; }
focus "$CTRL"; sleep 1
c0=$(press_n 3)
echo "control window before the cases: Super+W fired $c0/3" | tee "$OUT/control-check.txt"
[ "$c0" -ge 1 ] || { echo "::error::virtual keyboard does not reach sway bindings"; exit 1; }

{
  echo "### variant \`$V\`"
  echo
  echo "| window | title (from trace) | inhibit_shortcuts requests | inhibitor active | Super+W reached sway (of 3) | control window after (of 1) | MissingPluginException or channel errors in log |"
  echo "|---|---|---|---|---|---|---|"
} > "$OUT/results.md"

for c in remote:--connect file-transfer:--file-transfer port-forward:--port-forward view-camera:--view-camera terminal:--terminal; do
  name=${c%%:*} flag=${c#*:}
  T=$OUT/trace-$name.log
  echo "== $name ($flag) $(date -u +%T)"
  ( export WAYLAND_DEBUG=1 GDK_BACKEND=wayland LIBGL_ALWAYS_SOFTWARE=1
    exec setsid "$RD" "$flag" 127.0.0.1:21118 --password "$PW" ) > "$T" 2>&1 &
  P=$!
  cid=""
  for _ in $(seq 1 60); do cid=$(newest_con_of_pid $P); [ -n "$cid" ] && break; sleep 1; done
  sleep 15
  cid=$(newest_con_of_pid $P)
  tree | jq -r --argjson p $P '.. | objects | select(.pid? == $p) | "\(.id)\t\(.name)"' > "$OUT/windows-$name.txt"
  if [ -z "$cid" ]; then
    echo "| $name | (no window) | | | | | |" >> "$OUT/results.md"
  else
    focus "$CTRL"; sleep 1; focus "$cid"; sleep 1.5
    n=$(press_n 3)
    grim "$OUT/shot-$name.png" || true
    focus "$CTRL"; sleep 1
    post=$(press_n 1)
  fi
  kill -TERM -- -$P 2>/dev/null || true
  for _ in $(seq 1 10); do kill -0 $P 2>/dev/null || break; sleep 1; done
  kill -KILL -- -$P 2>/dev/null || true
  wait $P 2>/dev/null || true
  python3 "$E/analyze.py" "$T" > "$OUT/analysis-$name.txt"
  if [ -n "$cid" ]; then
    ttl=$(grep -o "title='[^']*'" "$OUT/analysis-$name.txt" | grep -v "^title=''$" | sed "s/^title='//; s/'$//" | paste -sd ';' - || true)
    inh=$(grep -c 'inhibit_shortcuts(' "$T" || true)
    act=$(grep -c 'zwp_keyboard_shortcuts_inhibitor_v1[#@][0-9]*\.active()' "$T" || true)
    exc=$(grep -c 'MissingPluginException\|org.rustdesk.rustdesk/shortcuts_inhibit' "$T" || true)
    echo "| $name | $ttl | $inh | $act | $n | $post | $exc |" >> "$OUT/results.md"
  fi
  sleep 2
done

docker exec peer sh -c 'cat /tmp/peer-server.log; for f in /home/ubuntu/.local/share/logs/RustDesk/server/*.log; do echo "== $f"; cat "$f"; done' > "$OUT/peer-logs.txt" 2>&1 || true
mkdir -p "$OUT/controller-logs"
cp -r "$HOME/.local/share/logs/RustDesk/." "$OUT/controller-logs/" 2>/dev/null || true
kill $CPID 2>/dev/null || true
docker rm -f peer >/dev/null 2>&1 || true
redact
trap - EXIT
gzip -f "$OUT"/trace-*.log "$OUT/sway.log"
cat "$OUT/results.md"
