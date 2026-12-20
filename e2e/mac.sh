#!/bin/bash
# Starts `RustDesk --server` (the built app) as the runner user with direct IP access and runs the
# macOS controller cases. Usage: mac.sh <RustDesk.app> <variant>
set -u
APP=$1
VARIANT=$2
HERE=$(cd "$(dirname "$0")" && pwd)
RD_PW="Rd$(uuidgen | tr -d - | tr 'A-Z' 'a-z' | cut -c1-12)"
echo "::add-mask::$RD_PW"
export RD_PW
C="$HOME/Library/Preferences/com.carriez.RustDesk"
mkdir -p "$C"
printf "password = '%s'\n" "$RD_PW" > "$C/RustDesk.toml"
cat > "$C/RustDesk2.toml" <<EOT
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
enable-hwcodec = 'N'
enable-check-update = 'N'
EOT
swiftc -O "$HERE/pbpaste.swift" -o "$RUNNER_TEMP/pbpaste"
export PBPASTE="$RUNNER_TEMP/pbpaste"
"$APP/Contents/MacOS/RustDesk" --server > "$RUNNER_TEMP/server.log" 2>&1 &
for _ in $(seq 60); do
  lsof -nP -iTCP:21118 -sTCP:LISTEN > /dev/null 2>&1 && break
  sleep 2
done
lsof -nP -iTCP:21118 -sTCP:LISTEN || { echo "RustDesk did not open the direct access port"; tail -50 "$RUNNER_TEMP/server.log"; exit 1; }
sleep 5
python3 "$HERE/mac_session.py" | tee "$RUNNER_TEMP/mac.out"
rc=${PIPESTATUS[0]}
{
  echo "| arboard | runner | case | result |"
  echo "|---|---|---|---|"
  grep -E '^M[0-9]-' "$RUNNER_TEMP/mac.out" | while IFS= read -r line; do
    echo "| $VARIANT | macOS $(sw_vers -productVersion) $(uname -m) | ${line%%: *} | $(echo "${line#*: }" | sed 's/ | /<br>/g') |"
  done
} >> "$GITHUB_STEP_SUMMARY"
for f in "$HOME"/Library/Logs/RustDesk/*/*.log "$HOME"/Library/Logs/RustDesk/*.log; do
  [ -f "$f" ] || continue
  echo "== $f"
  grep -i -E 'clipboard|arboard' "$f" | tail -30
done
pkill -9 -x RustDesk
exit "$rc"
