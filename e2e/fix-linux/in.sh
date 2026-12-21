#!/bin/bash
export HOME=/work CARGO_HOME=/work/cargo RUSTUP_HOME=/work/rustup PATH=/work/cargo/bin:$PATH CARGO_BUILD_JOBS=3 PKG_CONFIG_PATH=/work/pkgconfig
cd /work/src
eval "$1"
