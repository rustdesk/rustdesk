#!/bin/bash
# Linux (X11 on Xvfb, extracted master CI .deb) or macOS (nightly RustDesk.app) host. $1 = comma list of
# cases, $2 = the host (deb root or RustDesk.app), $3 = tag. `rustdesk --server` runs as the job's user,
# the way the service starts it in the user's session; the cases run one after another against it.
set -u
CASES=$1
HOST=$2
TAG=$3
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

step "setup: cases=$CASES $(uname -srm) image=${ImageOS:-} ${ImageVersion:-} user=$(id -un) uid=$(id -u)"
if [ "$(uname)" = Darwin ]; then sw_vers; fi
ls -l "$BIN"
"$BIN" --server > "$OUT/server-$TAG.log" 2>&1 &
SRV=$!
for _ in $(seq 1 90); do listening && break; sleep 2; done
if ! listening; then
    echo "RustDesk is not listening on 21118"
    tail -50 "$OUT/server-$TAG.log"
    exit 1
fi
sleep 5
ps -o pid,user,args -ax | grep -i '[r]ustdesk'

IFS=, read -ra LIST <<< "$CASES"
for c in "${LIST[@]}"; do
    step "case $c ${E2E_MODE:-map}"
    "$PY" e2e/smoke/case.py --case "$c" --out "$OUT/summary-$TAG-$c.json" > "$OUT/case-$TAG-$c.txt" 2>&1
    echo "case.py exit $?"
    grep -E 'check |typing control|socket closed|SwitchPermission|watcher' "$OUT/case-$TAG-$c.txt"
done

step "processes after the cases"
ps -o pid,user,args -ax | grep -i '[r]ustdesk'

step "RustDesk log lines"
{
    grep -hE 'Change permission|Start cm|Connection opened|Connection closed|Fixed|keyboard|release|panicked' "$OUT/server-$TAG.log" | tail -120
    find "$LOGS" -name '*.log' 2>/dev/null | while read -r f; do
        grep -hE 'Change permission|Start cm|Connection opened|Connection closed|Fixed|keyboard|release|panicked' "$f" | tail -120
    done
    [ -f /tmp/fake-loginctl.log ] && sort /tmp/fake-loginctl.log | uniq -c
} > "$OUT/log-lines-$TAG.txt" 2>&1
kill "$SRV" 2>/dev/null
exit 0
