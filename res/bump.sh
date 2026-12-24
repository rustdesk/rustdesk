#! /usr/bin/env bash
set -eu

if [[ ! $(grep '^version:' flutter/pubspec.yaml) =~ ^version:[[:space:]]+"$1"\+([0-9]+)$ ]]; then
    echo "Expected version: $1+<build number> in flutter/pubspec.yaml" >&2
    exit 1
fi
build_number=$((10#${BASH_REMATCH[1]} + 1))
sed -i "s/^version: .*/version: $2+$build_number/" flutter/pubspec.yaml
sed -i "s/\b$1\b/$2/g" res/*spec res/PKGBUILD Cargo.toml .github/workflows/*yml flatpak/*json appimage/*yml libs/portable/Cargo.toml
cargo run # to bump version in cargo lock
