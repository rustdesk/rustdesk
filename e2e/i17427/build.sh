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
[ "$VARIANT" = pr ] && want=$(echo $FILES | tr ' ' '\n' | sort | tr '\n' ' ')
echo "variant=$VARIANT changed=[$changed]"
[ "$changed" = "$want" ] || { echo "::error::unexpected tree diff for $VARIANT"; exit 1; }
for f in $FILES; do echo "$(git hash-object $f) $f"; done | tee "$OUT/blobs.txt"
git rev-parse HEAD > "$OUT/head.txt"

sudo apt-get update -qq
sudo apt-get install -y -qq clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
  libayatana-appindicator3-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  libxdo-dev libpulse-dev libasound2-dev libva-dev libxcb-randr0-dev libxcb-shape0-dev \
  libxcb-xfixes0-dev libxfixes-dev libwayland-dev wayland-protocols >/dev/null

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
