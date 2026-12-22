#!/bin/bash
# macOS retest of rustdesk/rustdesk#17760 L1 (LAN discovery responder) and L4 (received clipboard
# decode budget) on one runner, for one build variant.
# usage: run.sh <RustDesk.app.zip> <variant> <out dir> "<scenarios: l1 host ctl>"
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ZIP=$1; VARIANT=$2; OUT=$3; SCEN=${4:-"l1 host ctl"}
mkdir -p "$OUT"
APP=/Applications/RustDesk.app
BIN=$APP/Contents/MacOS/RustDesk
C="$HOME/Library/Preferences/com.carriez.RustDesk"
LOGS="$HOME/Library/Logs/RustDesk"
RD_PW="Rd$(openssl rand -hex 8)"
echo "::add-mask::$RD_PW"
export RD_PW
export PBDUMP="$RUNNER_TEMP/pbdump"
PY=python3
ASSETS="$RUNNER_TEMP/assets"

log() { echo "$(date -u +%T) $*" | tee -a "$OUT/timeline.txt"; }
res() { tee -a "$OUT/results.jsonl"; }

log "variant $VARIANT; macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)) $(uname -m); image ${ImageOS:-?} ${ImageVersion:-?}; RAM $(( $(sysctl -n hw.memsize) >> 30 )) GiB; $(sysctl -n hw.ncpu) CPUs"
log "application firewall: $(/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>&1)"
if /usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>&1 | grep -q -i enabled; then
  sudo /usr/libexec/ApplicationFirewall/socketfilterfw --setglobalstate off > /dev/null
  log "application firewall turned off: $(/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>&1)"
fi

sudo rm -rf "$APP"
sudo ditto -x -k "$ZIP" /Applications
sudo chown -R "$(id -un)" "$APP"
xattr -dr com.apple.quarantine "$APP" 2>/dev/null
log "app: $(defaults read "$APP/Contents/Info" CFBundleShortVersionString 2>/dev/null); $(shasum -a 256 "$APP"/Contents/Frameworks/liblibrustdesk.dylib | cut -c1-16)… liblibrustdesk.dylib"

config() {  # [lan discovery Y|N]
  rm -rf "$C"; mkdir -p "$C"
  printf "password = '%s'\n" "$RD_PW" > "$C/RustDesk.toml"
  cat > "$C/RustDesk2.toml" <<EOT
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1:1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
enable-hwcodec = 'N'
enable-check-update = 'N'
EOT
  [ "${1:-Y}" = N ] && echo "enable-lan-discovery = 'N'" >> "$C/RustDesk2.toml"
  return 0
}
stop_all() {
  pkill -9 -x RustDesk 2>/dev/null
  sleep 2
}
save_logs() {  # tag
  mkdir -p "$OUT/rustdesk-logs/$1"
  cp -R "$LOGS"/. "$OUT/rustdesk-logs/$1/" 2>/dev/null
  grep -a -h -E "Dropping clipboard|updated on|Failed to set clipboard|lan discovery|panic" -r "$LOGS" 2>/dev/null | cut -c1-200 | tail -12 | sed "s/^/   [$1 log] /" | tee -a "$OUT/timeline.txt"
  rm -rf "$LOGS"
}
start_server() {
  rm -rf "$LOGS"
  "$BIN" --server >> "$OUT/server-stdout.log" 2>&1 &
  SPID=$!
  for _ in $(seq 60); do lsof -nP -a -p "$SPID" -iTCP:21118 -sTCP:LISTEN > /dev/null 2>&1 && break; sleep 1; done
  lsof -nP -a -p "$SPID" -iTCP:21118 -sTCP:LISTEN > /dev/null 2>&1 || { log "server NOT listening"; return 1; }
  sleep 3
}

# ---------------------------------------------------------------- L1
l1_pings() {  # prefix
  local p=$1
  $PY "$HERE/lanping.py" "${p}loopback-unicast" 127.0.0.1 127.0.0.1 | res
  $PY "$HERE/lanping.py" "${p}private-unicast" "$PRIV" "$PRIV" | res
  $PY "$HERE/lanping.py" "${p}private-broadcast" 255.255.255.255 "$PRIV" | res
  $PY "$HERE/lanping.py" "${p}unbound-broadcast" 255.255.255.255 0.0.0.0 | res
  $PY "$HERE/lanping.py" "${p}private-subnet-broadcast" "$BCAST" "$PRIV" | res
  $PY "$HERE/lanping.py" "${p}lo0-alias-public" 192.0.2.10 192.0.2.10 | res
  sudo NETPROBE="$RUNNER_TEMP/netprobe" $PY "$HERE/utunpeer.py" "$p" "$OUT/utun-$p.txt" | res
}
l1() {
  log "== L1: LAN discovery responder (installed path $APP)"
  IF=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')
  PRIV=$(ipconfig getifaddr "$IF")
  BCAST=$(ifconfig "$IF" | awk '/inet /{for(i=1;i<=NF;i++) if($i=="broadcast") print $(i+1)}' | head -1)
  log "default interface $IF: $PRIV broadcast $BCAST"
  sudo ifconfig lo0 alias 192.0.2.10 netmask 255.255.255.0
  config Y; start_server || return
  for _ in $(seq 20); do lsof -nP -a -p "$SPID" -iUDP:21119 > /dev/null 2>&1 && break; sleep 1; done
  log "udp 21119: $(lsof -nP -a -p "$SPID" -iUDP:21119 2>/dev/null | tail -n +2 | awk '{print $1, $8, $9}')"
  "$RUNNER_TEMP/netprobe" "$PRIV" 192.0.2.10 203.0.113.20 198.51.100.20 | sed 's/^/   /' | tee -a "$OUT/timeline.txt"
  l1_pings ""
  save_logs l1-on; stop_all
  log "-- control: enable-lan-discovery = 'N' (server restarted)"
  config N; start_server || return
  sleep 3
  l1_pings "off-"
  save_logs l1-off; stop_all
  sudo ifconfig lo0 -alias 192.0.2.10
}

# ---------------------------------------------------------------- L4 host
host_l4() {
  log "== L4 host: protocol controller -> RustDesk --server"
  config N
  for c in "1 4" "4 1" "1 1"; do
    start_server || continue
    log "-- host budget case: msgs entries = $c (server pid $SPID)"
    $PY "$HERE/clipflood.py" host "$SPID" $c 2>&1 | res
    save_logs "host-flood-${c// /x}"; stop_all
  done
  start_server || return
  log "-- host ordinary copies (server pid $SPID)"
  $PY "$HERE/legit.py" host "$SPID" "$ASSETS" 2>&1 | res
  save_logs host-legit; stop_all
}

# ---------------------------------------------------------------- L4 controller
ctl_run() {  # tag script args...
  local tag=$1; shift
  rm -f "$RUNNER_TEMP/ctl.pid" "$RUNNER_TEMP/ctl.out"
  rm -rf "$LOGS"
  $PY "$@" > "$RUNNER_TEMP/ctl.out" 2>&1 &
  local fh=$!
  for _ in $(seq 30); do lsof -nP -iTCP:21128 -sTCP:LISTEN > /dev/null 2>&1 && break; sleep 1; done
  "$BIN" --connect 127.0.0.1:21128 --password "$RD_PW" >> "$OUT/controller-stdout.log" 2>&1 &
  local ui=$!
  sleep 2
  local p
  p=$(pgrep -f -- "--connect 127.0.0.1:21128" | head -1)
  log "   controller pid: launched $ui, --connect process ${p:-none}"
  echo "${p:-$ui}" > "$RUNNER_TEMP/ctl.pid"
  local waited=0
  while kill -0 "$fh" 2>/dev/null && [ $waited -lt 600 ]; do sleep 2; waited=$((waited + 2)); done
  kill -9 "$fh" 2>/dev/null
  grep -v '^listening$' "$RUNNER_TEMP/ctl.out" | res
  screencapture -x "$OUT/ctl-$tag.png" 2>/dev/null
  save_logs "ctl-$tag"; stop_all
}
ctl_l4() {
  log "== L4 controller: fake host -> RustDesk --connect"
  config N
  for c in "1 4" "4 1" "1 1"; do
    log "-- controller budget case: msgs entries = $c"
    ctl_run "flood-${c// /x}" "$HERE/clipflood.py" ctl "$RUNNER_TEMP/ctl.pid" $c
  done
  log "-- controller ordinary copies"
  ctl_run legit "$HERE/legit.py" ctl "$RUNNER_TEMP/ctl.pid" "$ASSETS"
}

case " $SCEN " in *" host "*|*" ctl "*) log "assets: $($PY "$HERE/mkassets.py" "$ASSETS")";; esac
for s in $SCEN; do
  case $s in
    l1) l1 ;;
    host) host_l4 ;;
    ctl) ctl_l4 ;;
  esac
done
stop_all
# The Flutter app prints its launch arguments, the password included.
grep -rl -- "$RD_PW" "$OUT" 2>/dev/null | while read -r f; do sed -i '' "s/$RD_PW/***/g" "$f"; done
log "done"
