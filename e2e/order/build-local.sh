#!/bin/bash
# Runs in an ubuntu:22.04 container: builds base and pr Flutter bundles over the CI deb's librustdesk.so.
set -euo pipefail
cd /b
apt-get update -qq && apt-get install -y -qq --no-install-recommends clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
  libstdc++-12-dev libayatana-appindicator3-dev libwayland-dev wayland-protocols curl ca-certificates xz-utils git unzip >/dev/null
if [ ! -x /b/flutter-sdk/bin/flutter ]; then
  curl -fsSL -o /b/f.tar.xz https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.24.5-stable.tar.xz
  echo "a7c82f551a9eae018e078f6bb186171e5a77920d35a3d75a61d9a593d0a9e4ae  /b/f.tar.xz" | sha256sum -c -
  mkdir -p /b/fx && tar xf /b/f.tar.xz -C /b/fx && mv /b/fx/flutter /b/flutter-sdk && rm -rf /b/fx /b/f.tar.xz
  git config --global --add safe.directory '*'
  git -C /b/flutter-sdk apply /b/src/.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff
fi
git config --global --add safe.directory '*'
export PATH=/b/flutter-sdk/bin:$PATH
flutter config --no-analytics >/dev/null 2>&1
rm -rf /b/root && dpkg-deb -R /b/ci.deb /b/root
cp /b/bridge/generated_bridge.dart /b/bridge/generated_bridge.freezed.dart /b/src/flutter/lib/
mkdir -p /b/src/target/release && cp /b/root/usr/share/rustdesk/lib/librustdesk.so /b/src/target/release/liblibrustdesk.so
cd /b/src/flutter && flutter pub get --enforce-lockfile >/dev/null
for v in base pr; do
  cp /b/input_model.$v.dart lib/models/input_model.dart
  sha256sum lib/models/input_model.dart
  flutter build linux --release 2>&1 | tail -2
  R=/b/root-$v; rm -rf $R && cp -a /b/root $R
  cp -a build/linux/x64/release/bundle/. $R/usr/share/rustdesk/
  sha256sum $R/usr/share/rustdesk/lib/libapp.so
  dpkg-deb -b --root-owner-group $R /b/rustdesk-$v.deb >/dev/null && rm -rf $R
done
ls -l /b/*.deb
