#!/bin/bash
# Runs in the VM as root: builds librustdesk.so from $1 with the PR patch (lp.diff).
set -x
exec >> /root/build.log 2>&1
cd /root
rm -rf src; git clone -q --filter=blob:none https://github.com/rustdesk/rustdesk.git src || { echo CLONE-FAILED; exit 1; }
cd src
git checkout -q "$1" || { echo CHECKOUT-FAILED; exit 1; }
git submodule update --init -q libs/hbb_common || { echo SUBMODULE-FAILED; exit 1; }
cp /root/bridge/bridge_generated.rs /root/bridge/bridge_generated.io.rs src/ || exit 1
git apply --check /root/lp.diff && git apply /root/lp.diff || { echo PATCH-FAILED; exit 1; }
git status --short | head -30
mkdir -p /root/pc
printf 'prefix=/usr\nlibdir=${prefix}/lib\nincludedir=${prefix}/include\nName: libyuv\nDescription: libyuv\nVersion: 0\nLibs: -L${libdir} -lyuv\nCflags: -I${includedir}\n' > /root/pc/libyuv.pc
export PKG_CONFIG_PATH=/root/pc:/usr/lib/openssl-3/pkgconfig
export CXXFLAGS="-include cstdint"
export CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
export CARGO_HOME=/root/cargo
date; cargo build --locked --lib --release --features flutter,unix-file-copy-paste,drm,drm-wake,linux-pkg-config || { echo BUILD-PR-FAILED; exit 1; }
cp target/release/liblibrustdesk.so /root/lib-pr.so; date
sha256sum /root/lib-pr.so
echo BUILD-DONE
