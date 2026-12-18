#!/bin/bash
# Throwaway e2e harness for issue #17703 (not for merge).
# Builds the Flutter part (runner binary + Dart AOT) of one variant and lays it
# over master's CI .deb, which supplies librustdesk.so (no Rust code changes).
#   build.sh <variant> <master-ci-deb> <bridge-dir> <out-dir>
# Variants:
#   base     master's Dart files
#   pr-dart  the fix's Dart files, window_manager as pinned on master
#   pr-full  pr-dart plus the window_manager change, patched into the pub cache
#   pr       the tree as committed (window_manager from the pubspec ref)
set -euo pipefail
VARIANT=$1 DEB=$2 BRIDGE=$3 OUT=$4
BASE=15624fb6f84f6edd4fc4b2e45f3ef13e168c4383
FLUTTER_VERSION=3.24.5
FLUTTER_SHA256=a7c82f551a9eae018e078f6bb186171e5a77920d35a3d75a61d9a593d0a9e4ae
mkdir -p "$OUT"

# Tests stay in every variant: base runs them against master's code.
changed() { git diff --name-only "$BASE" -- . ':!e2e' ':!.github/workflows/e2e-i17703-*' ':!flutter/test' | sort | tr '\n' ' '; }
TESTS=$(git diff --name-only "$BASE" -- flutter/test | tr '\n' ' ')
FILES=$(changed)
echo "fix files vs master: [$FILES]"
if [ "$VARIANT" = base ]; then
  git checkout "$BASE" -- $FILES
  [ -z "$(changed)" ] || { echo "::error::base still differs from master"; exit 1; }
fi
for f in $FILES $TESTS; do echo "$(git hash-object $f) $f"; done | tee "$OUT/blobs.txt"
git rev-parse HEAD > "$OUT/head.txt"

sudo apt-get update -q
sudo apt-get install -y -q clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
  libstdc++-12-dev libayatana-appindicator3-dev libwayland-dev wayland-protocols

pushd /opt >/dev/null
sudo chown "$(id -u)" /opt
curl -fsSLO "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"
echo "$FLUTTER_SHA256  flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" | sha256sum -c -
tar xf "flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"
git config --global --add safe.directory '*'
git -C /opt/flutter apply "$GITHUB_WORKSPACE/.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff"
popd >/dev/null
export PATH=/opt/flutter/bin:$PATH
flutter config --no-analytics >/dev/null
flutter --version

ROOT=$RUNNER_TEMP/debroot
dpkg-deb -R "$DEB" "$ROOT"
cp -v "$BRIDGE"/flutter/lib/generated_bridge.dart "$BRIDGE"/flutter/lib/generated_bridge.freezed.dart flutter/lib/
mkdir -p target/release
cp "$ROOT/usr/share/rustdesk/lib/librustdesk.so" target/release/liblibrustdesk.so

pushd flutter >/dev/null
flutter pub get --enforce-lockfile
WM=$(python3 -I -c 'import json;p=[x for x in json.load(open(".dart_tool/package_config.json"))["packages"] if x["name"]=="window_manager"][0];print(p["rootUri"].replace("file://",""))')
echo "window_manager: $WM" | tee -a "$OUT/checks.txt"
if [ "$VARIANT" = pr-full ]; then
  python3 -I - "$WM/lib/src/window_manager.dart" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = "    if (await isMaximized()) await unmaximize();\n"
new = "    if (!Platform.isLinux && await isMaximized()) await unmaximize();\n"
assert s.count(old) == 1, "pattern"
open(p, "w").write(s.replace(old, new))
PY
fi
grep -n "await unmaximize();" "$WM/lib/src/window_manager.dart" | tee -a "$OUT/checks.txt"
for t in $TESTS; do
  rc=0; flutter test --no-pub --timeout 60s "${t#flutter/}" > "$OUT/dart-test-$(basename "$t" .dart).txt" 2>&1 || rc=$?
  echo "flutter test ${t#flutter/}: exit $rc" | tee -a "$OUT/checks.txt"
done
if [ "$VARIANT" = pr ]; then
  rc=0; flutter test --no-pub --timeout 60s > "$OUT/dart-test-all.txt" 2>&1 || rc=$?
  echo "flutter test (all): exit $rc" | tee -a "$OUT/checks.txt"
fi
flutter build linux --release
popd >/dev/null
BUNDLE=flutter/build/linux/x64/release/bundle
sha256sum "$BUNDLE/rustdesk" "$BUNDLE/lib/libapp.so" "$ROOT/usr/share/rustdesk/lib/librustdesk.so" | tee -a "$OUT/checks.txt"

cp -a "$BUNDLE/." "$ROOT/usr/share/rustdesk/"
dpkg-deb -b --root-owner-group "$ROOT" "$OUT/rustdesk-$VARIANT.deb"
ls -l "$OUT"
