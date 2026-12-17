#!/bin/bash
# Throwaway e2e for issue #17427 (not for merge): X11 smoke test. The remote
# window now calls the shortcuts_inhibit channel on every Linux session; on X11
# that must open the session as before and log no channel error.
#   x11.sh <variant> <deb> <out-dir>
set -euo pipefail
V=$1
DEB=$(realpath "$2")
OUT=$(realpath -m "$3")
E=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -qq
sudo apt-get install -y -qq xvfb xdotool x11-apps imagemagick dbus-x11 \
  libegl1 libgles2 libgl1 libegl-mesa0 libgbm1 libgl1-mesa-dri >/dev/null
dpkg-deb -f "$DEB" Depends > "$OUT/depends.txt"
sudo apt-get satisfy -y -qq "$(cat "$OUT/depends.txt")" >/dev/null
sudo rm -rf /opt/rd && sudo mkdir -p /opt/rd && sudo dpkg-deb -x "$DEB" /opt/rd
RD=/opt/rd/usr/share/rustdesk/rustdesk
{ echo "variant=$V image=${ImageOS:-?} ${ImageVersion:-?}"; sha256sum "$RD" /opt/rd/usr/share/rustdesk/lib/libapp.so; } | tee "$OUT/versions.txt"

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

docker run -d --name peer --network host -v /opt/rd:/opt/rd:ro -v "$E":/e2e:ro \
  -v "$OUT":/e2e-out:ro -v "$SEC":/e2e-secret:ro ubuntu:24.04 bash /e2e/peer.sh >/dev/null
for _ in $(seq 1 300); do ss -ltn | grep -q ':21118 ' && break; sleep 1; done
ss -ltn | grep -q ':21118 ' || { docker logs peer; exit 1; }

# The peer's Xvfb is :99 in the shared network namespace; use :1 here.
Xvfb :1 -screen 0 1600x1000x24 > "$OUT/xvfb.log" 2>&1 &
export DISPLAY=:1
unset WAYLAND_DISPLAY
eval "$(dbus-launch --sh-syntax)"
sleep 2

{
  echo "### X11 smoke, variant \`$V\`"
  echo
  echo "| window | X11 window title | peer connections opened | channel errors in log |"
  echo "|---|---|---|---|"
} > "$OUT/results.md"
for c in remote:--connect file-transfer:--file-transfer terminal:--terminal; do
  name=${c%%:*} flag=${c#*:}
  T=$OUT/log-$name.txt
  before=$(docker exec peer sh -c 'cat /home/ubuntu/.local/share/logs/RustDesk/server/*.log 2>/dev/null' | grep -c "Connection opened" || true)
  ( export GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1; exec setsid "$RD" "$flag" 127.0.0.1:21118 --password "$PW" ) > "$T" 2>&1 &
  P=$!
  sleep 20
  ttl=$(xdotool search --onlyvisible --name ' - RustDesk$' getwindowname 2>/dev/null | paste -sd ';' - || true)
  import -window root "$OUT/shot-$name.png" || true
  after=$(docker exec peer sh -c 'cat /home/ubuntu/.local/share/logs/RustDesk/server/*.log 2>/dev/null' | grep -c "Connection opened" || true)
  exc=$(grep -c 'MissingPluginException\|PlatformException\|shortcuts_inhibit' "$T" || true)
  echo "| $name | $ttl | $((after - before)) | $exc |" >> "$OUT/results.md"
  kill -TERM -- -$P 2>/dev/null || true
  for _ in $(seq 1 10); do kill -0 $P 2>/dev/null || break; sleep 1; done
  kill -KILL -- -$P 2>/dev/null || true
  wait $P 2>/dev/null || true
  sleep 2
done
docker exec peer sh -c 'for f in /home/ubuntu/.local/share/logs/RustDesk/server/*.log; do echo "== $f"; cat "$f"; done' > "$OUT/peer-logs.txt" 2>&1 || true
docker rm -f peer >/dev/null 2>&1 || true
redact
trap - EXIT
cat "$OUT/results.md"
