#!/bin/bash
# Throwaway e2e harness for issue #17427 (not for merge).
# Builds the Flutter part (runner binary + Dart AOT) of one variant and lays it
# over master's CI .deb, which supplies librustdesk.so (no Rust code changes).
#   build.sh <pr|base> <master-ci-deb> <bridge-dir> <out-dir>
set -euo pipefail
VARIANT=$1 DEB=$2 BRIDGE=$3 OUT=$4
BASE=e1de17b6ff710ce32e7f939cc247342fbd925c03
FILES="flutter/lib/main.dart flutter/lib/utils/platform_channel.dart flutter/linux/my_application.cc flutter/linux/wayland_shortcuts_inhibit.cc flutter/linux/wayland_shortcuts_inhibit.h"
FLUTTER_VERSION=3.24.5
FLUTTER_SHA256=a7c82f551a9eae018e078f6bb186171e5a77920d35a3d75a61d9a593d0a9e4ae
mkdir -p "$OUT"

if [ "$VARIANT" = base ]; then
  git checkout "$BASE" -- $FILES
fi
# Only the fix's files may differ from master, and only in the pr variant.
changed=$(git diff --name-only "$BASE" -- . ':!e2e' ':!.github/workflows/e2e-i17427-*' | sort | tr '\n' ' ')
want=""
[ "$VARIANT" != base ] && want=$(echo $FILES | tr ' ' '\n' | sort | tr '\n' ' ')
echo "variant=$VARIANT changed=[$changed]"
[ "$changed" = "$want" ] || { echo "::error::unexpected tree diff for $VARIANT"; exit 1; }
for f in $FILES; do echo "$(git hash-object $f) $f"; done | tee "$OUT/blobs.txt"
git rev-parse HEAD > "$OUT/head.txt"
if [ "$VARIANT" = pr-noinhibit ]; then
  # Same code as pr, built as when wayland-protocols or wayland-scanner is missing.
  sed -i 's/^if(WAYLAND_CLIENT_FOUND AND WAYLAND_PROTOCOLS_DIR AND WAYLAND_SCANNER)$/if(FALSE)/' flutter/linux/CMakeLists.txt
  grep -n '^if(FALSE)$' flutter/linux/CMakeLists.txt
fi

sudo apt-get update -q
# Only what the Flutter runner and its plugins need: librustdesk.so comes prebuilt.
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
flutter build linux --release
popd >/dev/null
BUNDLE=flutter/build/linux/x64/release/bundle

# Builds without the protocol (HAS_KEYBOARD_SHORTCUTS_INHIBIT unset) must still compile.
EPH=flutter/linux/flutter/ephemeral
g++ -fsyntax-only -std=c++14 -Wall -Werror -DAPPLICATION_ID='"com.carriez.flutter_hbb"' \
  $(pkg-config --cflags gtk+-3.0) -I"$EPH" -I"$EPH/.plugin_symlinks/desktop_multi_window/linux/include" \
  flutter/linux/my_application.cc flutter/linux/wayland_shortcuts_inhibit.cc
echo "syntax check without HAS_KEYBOARD_SHORTCUTS_INHIBIT: ok" | tee -a "$OUT/checks.txt"

{
  echo "inhibit-protocol strings in runner: $(strings "$BUNDLE/rustdesk" | grep -c zwp_keyboard_shortcuts_inhibit_manager_v1 || true)"
  echo "shortcuts_inhibit channel strings in runner: $(strings "$BUNDLE/rustdesk" | grep -c 'org.rustdesk.rustdesk/shortcuts_inhibit' || true)"
  sha256sum "$BUNDLE/rustdesk" "$BUNDLE/lib/libapp.so" "$ROOT/usr/share/rustdesk/lib/librustdesk.so"
} | tee -a "$OUT/checks.txt"

cp -a "$BUNDLE/." "$ROOT/usr/share/rustdesk/"
dpkg-deb -b --root-owner-group "$ROOT" "$OUT/rustdesk-$VARIANT.deb"
ls -l "$OUT"
