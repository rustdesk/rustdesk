#!/bin/bash
# Rebuild only the pr variant (final commit): input_model.dart and model.dart.
set -euo pipefail
apt-get update -qq && apt-get install -y -qq --no-install-recommends clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
  libstdc++-12-dev libayatana-appindicator3-dev libwayland-dev wayland-protocols curl ca-certificates xz-utils git unzip >/dev/null
git config --global --add safe.directory '*'
export PATH=/b/flutter-sdk/bin:$PATH PUB_CACHE=/b/pub-cache
cd /b/src/flutter
cp /b/input_model.pr.dart lib/models/input_model.dart
cp /b/model.pr.dart lib/models/model.dart
sha256sum lib/models/input_model.dart lib/models/model.dart
flutter pub get --enforce-lockfile >/dev/null
flutter build linux --release 2>&1 | tail -25
R=/b/root-pr; rm -rf $R && cp -a /b/root $R
cp -a build/linux/x64/release/bundle/. $R/usr/share/rustdesk/
sha256sum $R/usr/share/rustdesk/lib/libapp.so
dpkg-deb -b --root-owner-group $R /b/rustdesk-pr3.deb >/dev/null && rm -rf $R
ls -l /b/rustdesk-pr3.deb
