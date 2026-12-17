#!/bin/bash
# Host turns keyboard permission off while a controller holds Left Ctrl, on a Linux (X11 on Xvfb)
# or macOS host. $1 = case; $2 = the host: on Linux the extracted .deb root with the library under
# test in place, on macOS the RustDesk.app. `rustdesk --server` runs as the job's user, the way the
# service starts it in the user's session. $PY = python with protobuf.
set -u
CASE=$1
HOST=$2
PY=${PY:-python3}
OUT=$HOME/e2e-out
mkdir -p "$OUT"
step() { echo; echo "===== $*  $(date -u '+%Y-%m-%dT%H:%M:%SZ')"; }

export RD_PW="Rd$(openssl rand -hex 8)"
echo "::add-mask::$RD_PW"
if [ "$(uname)" = Darwin ]; then
    CFG="$HOME/Library/Preferences/com.carriez.RustDesk"
    BIN="$HOST/Contents/MacOS/RustDesk"
    LOGS="$HOME/Library/Logs/RustDesk"
    listening() { netstat -an -p tcp | grep -q '\.21118 .*LISTEN'; }
else
    CFG="$HOME/.config/rustdesk"
    BIN="$HOST/usr/share/rustdesk/rustdesk"
    LOGS="$HOME/.local/share/logs/RustDesk"
    listening() { ss -ltn | grep -q ':21118 '; }
fi
mkdir -p "$CFG"
printf "password = '%s'\n" "$RD_PW" > "$CFG/RustDesk.toml"
cat > "$CFG/RustDesk2.toml" <<'EOF'
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
enable-hwcodec = 'N'
EOF

step "setup: case=$CASE $(uname -srm) image=${ImageOS:-} ${ImageVersion:-} user=$(id -un) uid=$(id -u)"
if [ "$(uname)" = Darwin ]; then sw_vers; fi
ls -l "$BIN"
"$BIN" --server > "$OUT/server.log" 2>&1 &
SRV=$!
for _ in $(seq 1 90); do listening && break; sleep 2; done
if ! listening; then
    echo "RustDesk is not listening on 21118"
    tail -50 "$OUT/server.log"
    exit 1
fi
sleep 5
ps -o pid,user,args -ax | grep -i '[r]ustdesk'
ls -la "/tmp/RustDesk-$(id -u)" 2>&1

step "case $CASE"
"$PY" e2e/hostrevoke/case.py --case "$CASE" --out "$OUT/summary.json" 2>&1 | tee "$OUT/case.txt"
code=${PIPESTATUS[0]}

step "processes after the case"
ps -o pid,user,args -ax | grep -i '[r]ustdesk'

step "RustDesk log lines"
{
    grep -hE 'Change permission|Start cm|Connection opened|Connection closed|Fixed|keyboard|panicked' "$OUT/server.log" | tail -60
    find "$LOGS" -name '*.log' 2>/dev/null | while read -r f; do
        grep -hE 'Change permission|Start cm|Connection opened|Connection closed|Fixed|keyboard|panicked' "$f" | tail -60
    done
    [ -f /tmp/fake-loginctl.log ] && sort /tmp/fake-loginctl.log | uniq -c
} 2>&1 | tee "$OUT/log-lines.txt"
kill "$SRV" 2>/dev/null
exit "$code"
