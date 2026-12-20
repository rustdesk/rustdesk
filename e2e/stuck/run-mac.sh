#!/bin/bash
# macOS host: nightly RustDesk.app as `--server` from the job shell, the Swift sink in front, then mac_case.py.
set -u
APP=$1
OUT=$HOME/e2e-out
mkdir -p "$OUT" /tmp/e2e-stuck
export RD_PW="Rd$(openssl rand -hex 8)"
echo "::add-mask::$RD_PW"
CFG="$HOME/Library/Preferences/com.carriez.RustDesk"
mkdir -p "$CFG"
printf "password = '%s'\n" "$RD_PW" > "$CFG/RustDesk.toml"
cat > "$CFG/RustDesk2.toml" <<'EOT'
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
enable-hwcodec = 'N'
EOT
sw_vers; echo "image=${ImageOS:-} ${ImageVersion:-}"
mkdir -p /tmp/e2e-stuck/Sink.app/Contents/MacOS
swiftc -O -o /tmp/e2e-stuck/Sink.app/Contents/MacOS/Sink e2e/stuck/Sink.swift
cat > /tmp/e2e-stuck/Sink.app/Contents/Info.plist <<'EOT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Sink</string><key>CFBundleIdentifier</key><string>e2e.stuck.sink</string>
<key>CFBundleName</key><string>Sink</string><key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
EOT
"$APP/Contents/MacOS/RustDesk" --server > "$OUT/server.log" 2>&1 &
for _ in $(seq 1 90); do netstat -an -p tcp | grep -q '\.21118 .*LISTEN' && break; sleep 2; done
netstat -an -p tcp | grep '\.21118 .*LISTEN' || { tail -40 "$OUT/server.log"; exit 1; }
sleep 5
open /tmp/e2e-stuck/Sink.app
sleep 4
osascript -e 'tell application "System Events" to get name of first process whose frontmost is true' || true
python -I e2e/stuck/mac_case.py > "$OUT/case.txt" 2>&1; echo "mac_case exit $?"
osascript -e 'tell application "System Events" to get name of first process whose frontmost is true' || true
screencapture -x "$OUT/end.png" || true
cp /tmp/e2e-stuck/sink.log "$OUT/sink.log" 2>/dev/null
cat "$OUT/case.txt" | grep -E "==|state|display|logged|Error|error" | head -150
echo "----- sink"; head -200 "$OUT/sink.log"
pkill -9 -x RustDesk; exit 0
