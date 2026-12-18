#!/bin/bash
# macOS: one lock-after-session-end trial on a fresh runner (a locked runner cannot be unlocked).
# usage: run.sh <dir with RustDesk.app.zip> <close|stall>
set -u
D=$(cd "$(dirname "$0")" && pwd)
APP=$1
MODE=$2
MH=$HOME/mh
PREF=$HOME/Library/Preferences/com.carriez.RustDesk
export RD_PW=$(openssl rand -hex 8)
log() { echo "[$(date -u +%T)] $*"; }
state() { log "$1: locked=$("$MH" locked) ioreg=$(ioreg -n Root -d1 | grep -o '"CGSSessionScreenIsLocked"=[A-Za-z]*' | tr '\n' ' ')"; }

sw_vers
swiftc -O "$D/mh.swift" -o "$MH" || exit 1
python3 -m venv "$HOME/pv" && "$HOME/pv/bin/pip" -q install protobuf==6.32.1 || exit 1
mkdir -p "$HOME/rd" && ditto -x -k "$APP/RustDesk.app.zip" "$HOME/rd"
xattr -dr com.apple.quarantine "$HOME/rd/RustDesk.app" 2>/dev/null
shasum -a 256 "$HOME/rd/RustDesk.app/Contents/Frameworks/liblibrustdesk.dylib"
mkdir -p "$PREF"
printf "password = '%s'\n" "$RD_PW" > "$PREF/RustDesk.toml"
printf "[options]\ndirect-server = 'Y'\ncustom-rendezvous-server = '127.0.0.1:1'\nenable-hwcodec = 'N'\n" > "$PREF/RustDesk2.toml"
state "start"
"$HOME/rd/RustDesk.app/Contents/MacOS/RustDesk" --server > /dev/null 2>&1 &
for i in $(seq 60); do nc -z 127.0.0.1 21118 2>/dev/null && break; sleep 1; done
nc -z 127.0.0.1 21118 2>/dev/null && log "server listening" || log "server NOT listening"
sleep 3
state "before"
(cd "$D" && "$HOME/pv/bin/python" probe.py "$MODE")
sleep 8
state "after"
L=$(grep -h "Connection closed" "$HOME"/Library/Logs/RustDesk/server/*.log 2>/dev/null | tail -1 | sed 's/^.*Connection closed/Connection closed/')
echo "RESULT macos mode=$MODE locked=$("$MH" locked) | $L"
pkill -9 -x RustDesk
