#!/bin/bash
# build.sh <sha>: on ovh-da1, debug-build librustdesk.so (flutter,unix-file-copy-paste,linux-pkg-config) of <sha>
# in ~/fixshot-e2e/build/work/src, from a tarball made on the Mac (src.tar: git archive + hbb_common + bridge_generated.rs).
set -e
cd ~/fixshot-e2e
B=build/work; mkdir -p $B/src
./p.sh image exists fixshot-build || ./p.sh build -t fixshot-build -f build/Containerfile build > build/img.log 2>&1
tar -xf build/src.tar -C $B/src
nice -n 19 ./p.sh run --rm -v $PWD/$B:/work -v $PWD/build/in.sh:/in.sh:ro fixshot-build bash /in.sh \
  "cargo build --locked --lib --features flutter,unix-file-copy-paste,linux-pkg-config" > build/cargo.log 2>&1
ls -la $B/src/target/debug/liblibrustdesk.so; sha256sum $B/src/target/debug/liblibrustdesk.so
