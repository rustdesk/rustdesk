#!/bin/bash
# Runs in the VM as root: rebuilds librustdesk.so with the patch, forcing the SetCrtcGamma backend (Mutter 42-48) on this Mutter.
set -x
exec >> /root/rebuild-legacy.log 2>&1
cd /root/src || { echo NO-TREE-FAILED; exit 1; }
git checkout -q -- . && git clean -fdq || { echo RESET-FAILED; exit 1; }
cp /root/bridge/bridge_generated.rs /root/bridge/bridge_generated.io.rs src/ || exit 1
git apply --check /root/lp.diff && git apply /root/lp.diff || { echo PATCH-FAILED; exit 1; }
sed -i "s/\"CalibrateMonitor\"/\"E2eNoCalibrateMonitor\"/" src/privacy_mode/linux/mutter.rs; grep -n E2eNoCalibrateMonitor src/privacy_mode/linux/mutter.rs || { echo LEGACY-PATCH-FAILED; exit 1; }
export PKG_CONFIG_PATH=/root/pc:/usr/lib/openssl-3/pkgconfig
export CXXFLAGS="-include cstdint"
export CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
export CARGO_HOME=/root/cargo
date; cargo build --locked --lib --release --features flutter,unix-file-copy-paste,drm,drm-wake,linux-pkg-config || { echo BUILD-PR-FAILED; exit 1; }
cp target/release/liblibrustdesk.so /root/lib-legacy.so; date
sha256sum /root/lib-legacy.so
echo LEGACY-BUILD-DONE
