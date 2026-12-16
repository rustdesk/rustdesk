#!/bin/bash
# #17647 macOS e2e: does "Lock after session end" type into a lock screen that is already up?
# usage: run.sh <dir with RustDesk.app.zip> <scenario A|B|C|D|F>
#   A  unlocked desktop, session closed: the screen must lock
#   B  screen locked by macOS first, then a session closed at the lock screen
#   C  toolbar Lock Screen during the session, then the session closed at the lock screen
#   D  like B, but the session types a plain `a` first: shows injected keys reach the field
#   F  lock, then fast user switching to the login window: what IOConsoleUsers keeps (no RustDesk)
# One scenario per fresh runner: the runner user's password cannot be set (secure token), so
# nothing is typed and the screen is never unlocked. Evidence: lock state and the password field.
set -u
D=$(cd "$(dirname "$0")" && pwd)
APP=$1
SC=$2
OUT=$HOME/e2e-out
mkdir -p "$OUT"
MH=$HOME/mh
PREF=$HOME/Library/Preferences/com.carriez.RustDesk
export RD_PW=$(openssl rand -hex 8)

log() { echo "[$(date -u +%T)] $*"; }
# console= is what is_console_logon_screen() reads: the IOConsoleUsers entry on the console.
users() { ioreg -n Root -d1 | grep '"IOConsoleUsers"' | sed -E 's/"(kCGSSessionUserNameKey|kCGSessionLongUserNameKey|CGSSessionUniqueSessionUUID)"="[^"]*"/"\1"="-"/g'; }
console() { users | tr '}' '\n' | grep '"kCGSSessionOnConsoleKey"=Yes' | grep -o '"CGSSessionScreenIsLocked"=Yes' || echo none; }
state() { log "$1: locked=$("$MH" locked) ioreg=$(ioreg -n Root -d1 | grep -o '"CGSSessionScreenIsLocked"=[A-Za-z]*' | tr '\n' ' ' || echo none) console=$(console) console_owner=$(stat -f %Su /dev/console)"; }
shot() { screencapture -x "$OUT/$SC-$1.png" 2>&1 || log "screencapture $1 failed"; }
start_rd() {
  "$HOME/rd/RustDesk.app/Contents/MacOS/RustDesk" --server >> "$OUT/server-stdout.log" 2>&1 &
  for i in $(seq 60); do nc -z 127.0.0.1 21118 2>/dev/null && break; sleep 1; done
  nc -z 127.0.0.1 21118 2>/dev/null && log "server listening" || log "server NOT listening"
  sleep 3
}
session() { (cd "$D" && "$HOME/pv/bin/python" probe.py "$@") | tee -a "$OUT/probe.jsonl"; }

sw_vers
swiftc -O "$D/mh.swift" -o "$MH" || exit 1
python3 -m venv "$HOME/pv" && "$HOME/pv/bin/pip" -q install protobuf==6.32.1 || exit 1
mkdir -p "$HOME/rd" && ditto -x -k "$APP/RustDesk.app.zip" "$HOME/rd"
xattr -dr com.apple.quarantine "$HOME/rd/RustDesk.app" 2>/dev/null
shasum -a 256 "$HOME/rd/RustDesk.app/Contents/Frameworks/liblibrustdesk.dylib"
mkdir -p "$PREF"
printf "password = '%s'\n" "$RD_PW" > "$PREF/RustDesk.toml"
printf "[options]\ndirect-server = 'Y'\ncustom-rendezvous-server = '127.0.0.1:1'\nenable-hwcodec = 'N'\n" > "$PREF/RustDesk2.toml"
state "start"; shot 0-start

case "$SC" in
A)
  start_rd; state "A before"
  session 8; sleep 6; state "A after close"; shot 1-after-close
  ;;
B)
  "$MH" lock; sleep 6; state "B locked by macOS"; shot 1-locked-before
  start_rd
  session 8; sleep 6; state "B after close"; shot 2-after-close
  ;;
D)
  "$MH" lock; sleep 6; state "D locked by macOS"; shot 1-locked-before
  start_rd
  TYPE_A_AT=3 session 10; sleep 6; state "D after close"; shot 2-after-close
  ;;
F)
  "$MH" lock; sleep 6; state "F locked"; users
  "$MH" fus; sleep 10; state "F switched to the login window"; users; shot 1-login-window
  ;;
C)
  start_rd; state "C before"
  session 12 4; sleep 6; state "C after close"; shot 1-after-close
  ;;
esac
sleep 5; shot 9-end
pkill -9 -x RustDesk
cp -R "$HOME/Library/Logs/RustDesk" "$OUT/logs" 2>/dev/null
log "done"
