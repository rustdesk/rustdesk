#!/bin/bash
# in.sh <cmd>: runs inside the build container with the toolchain under /work.
export HOME=/work CARGO_HOME=/work/cargo RUSTUP_HOME=/work/rustup PATH=/work/cargo/bin:$PATH
export PKG_CONFIG_PATH=/work/pkgconfig CARGO_BUILD_JOBS=3
if [ ! -x /work/cargo/bin/cargo ]; then
  curl -sSf https://sh.rustup.rs | sh -s -- -y -q --default-toolchain 1.75 --profile minimal --no-modify-path
fi
mkdir -p /work/pkgconfig
[ -f /work/pkgconfig/libyuv.pc ] || printf 'prefix=/usr\nlibdir=${prefix}/lib/x86_64-linux-gnu\nincludedir=${prefix}/include\nName: libyuv\nDescription: libyuv\nVersion: 0\nLibs: -L${libdir} -lyuv\nCflags: -I${includedir}\n' > /work/pkgconfig/libyuv.pc
cd /work/src && eval "$@"
