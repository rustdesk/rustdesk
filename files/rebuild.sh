#!/bin/bash
# Runs in the VM as root: rebuild.sh <name> applies /root/fix.diff in the tree build.sh left and
# builds /root/lib-<name>.so.
set -x
exec >> /root/rebuild.log 2>&1
cd /root/src || { echo NO-TREE-FAILED; exit 1; }
git checkout -q -- . && git clean -fdq -e src/bridge_generated.rs -e src/bridge_generated.io.rs || { echo RESET-FAILED; exit 1; }
git apply --check /root/fix.diff && git apply /root/fix.diff || { echo PATCH-FAILED; exit 1; }
git diff --stat
export PKG_CONFIG_PATH=/root/pc:/usr/lib/openssl-3/pkgconfig
export CXXFLAGS="-include cstdint"
export CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
export CARGO_HOME=/root/cargo
date; cargo build --locked --lib --release --features flutter,unix-file-copy-paste,drm,drm-wake,linux-pkg-config || { echo BUILD-FAILED; exit 1; }
cp target/release/liblibrustdesk.so /root/lib-$1.so; date
sha256sum /root/lib-$1.so
echo BUILD-DONE
