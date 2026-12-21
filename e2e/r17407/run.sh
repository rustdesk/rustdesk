#!/bin/bash
# r17407 M1/M2 on a macOS runner: master's nightly RustDesk.app runs `--server` as the runner user
# with direct IP access; pm.py drives privacy mode as a protocol controller.
# usage: run.sh <dir with the dmg> <out dir>
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
DMG_DIR=$1
OUT=$2
mkdir -p "$OUT"
PREF="$HOME/Library/Preferences/com.carriez.RustDesk"
RD_PW="Rd$(openssl rand -hex 8)"
echo "::add-mask::$RD_PW"
export RD_PW

echo "runner: $ImageOS $ImageVersion, macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)) $(uname -m), user $(id -un)"
system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Chipset|Type|Resolution|Display Type|Main Display|Connection' | sed 's/^ */  /'

clang -fobjc-arc -framework AppKit -framework CoreGraphics -framework Foundation "$HERE/pmh.m" -o "$OUT/pmh" || exit 1

DMG=$(ls "$DMG_DIR"/*.dmg | head -1)
shasum -a 256 "$DMG"
MNT=$(mktemp -d)
hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" > /dev/null || exit 1
ditto "$MNT/RustDesk.app" "$HOME/rd/RustDesk.app"
hdiutil detach "$MNT" > /dev/null
xattr -dr com.apple.quarantine "$HOME/rd/RustDesk.app" 2>/dev/null
shasum -a 256 "$HOME/rd/RustDesk.app/Contents/MacOS/RustDesk" "$HOME/rd/RustDesk.app/Contents/Frameworks/liblibrustdesk.dylib"

mkdir -p "$PREF"
printf "password = '%s'\n" "$RD_PW" > "$PREF/RustDesk.toml"
cat > "$PREF/RustDesk2.toml" <<EOT
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1:1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
enable-hwcodec = 'N'
enable-check-update = 'N'
enable-lan-discovery = 'N'
EOT

SERVER_ENV=()
if [ -n "${SHIM:-}" ]; then
  # Test double for CGDisplayGammaTableCapacity (nogamma.c). DYLD_INSERT_LIBRARIES needs the app
  # without the hardened runtime: re-sign the copy ad hoc without it (the code is unchanged).
  clang -dynamiclib -framework CoreGraphics "$HERE/nogamma.c" -o "$OUT/nogamma.dylib" || exit 1
  codesign --force --deep -s - "$HOME/rd/RustDesk.app" 2>&1 | tail -2
  codesign -dv "$HOME/rd/RustDesk.app" 2>&1 | grep -E 'flags='
  shasum -a 256 "$HOME/rd/RustDesk.app/Contents/Frameworks/liblibrustdesk.dylib"
  SERVER_ENV=(env R17407_NO_GAMMA="$SHIM" DYLD_INSERT_LIBRARIES="$OUT/nogamma.dylib")
fi

log stream --style compact --predicate 'process == "RustDesk"' > "$OUT/oslog.txt" 2>&1 &
LOGSTREAM=$!
${SERVER_ENV[@]+"${SERVER_ENV[@]}"} "$HOME/rd/RustDesk.app/Contents/MacOS/RustDesk" --server > "$OUT/server.stderr" 2>&1 &
for _ in $(seq 60); do nc -z 127.0.0.1 21118 2>/dev/null && break; sleep 1; done
nc -z 127.0.0.1 21118 2>/dev/null || { echo "server NOT listening"; exit 1; }
sleep 5
grep -m1 "nogamma test double" "$OUT/server.stderr"

python "$HERE/pm.py" "$OUT/pmh" "$OUT" "${SCENARIO:-base}" 2>&1 | tee "$OUT/pm.out"
sleep 2

echo "== RustDesk (Rust) log lines about privacy mode"
grep -h -i -E 'privacy|display.*(add|remov|chang)' "$HOME"/Library/Logs/RustDesk/server/*.log 2>/dev/null | sed -E 's/[0-9]{9,}/<num>/g' | tail -60
echo "== native (NSLog) lines from os_log and stderr"
grep -h -i -E 'privacy|blackout|gamma|Display [0-9]+ (added|removed|mode)|EventTap' "$OUT/oslog.txt" "$OUT/server.stderr" | cut -c1-260 | tail -80

pkill -9 -x RustDesk
kill "$LOGSTREAM" 2>/dev/null
cp -R "$HOME"/Library/Logs/RustDesk "$OUT/rustdesk-logs" 2>/dev/null
rm -f "$OUT/pmh"
