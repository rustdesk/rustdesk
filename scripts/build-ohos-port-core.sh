#!/usr/bin/env bash
# In-tree Flutter OHOS Rust core build (and optional ArkTS non-Flutter check).
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
export PATH="$HOME/.cargo/bin:$HOME/flutter-ohos/bin:$PATH"

source_only=0
check_only=0
check_arkts=0
for argument in "$@"; do
  case "$argument" in
    --source-only) source_only=1 ;;
    --check) check_only=1 ;;
    --check-arkts) check_arkts=1 ;;
    *) echo "Unsupported OHOS core build option: $argument" >&2; exit 2 ;;
  esac
done
if [[ "$source_only" == 1 ]]; then
  python3 scripts/ohos-port-core.py prepare
  exit 0
fi

# Never create local caches below an unmounted NAS or silently use a different cache.
caches=("${CARGO_HOME:-$HOME/.cargo}/registry" "${CARGO_HOME:-$HOME/.cargo}/git")
if [[ "$check_arkts" == 0 ]]; then
  caches+=("${PUB_CACHE:-$HOME/.pub-cache}")
fi
for cache in "${caches[@]}"; do
  if [[ -L "$cache" && ! -d "$cache" ]]; then
    echo "Build cache is unavailable: $cache -> $(readlink "$cache"). Mount the configured cache first." >&2
    exit 2
  fi
  cache_target="$cache"
  if [[ -L "$cache" ]]; then cache_target="$(readlink "$cache")"; fi
  if [[ "$cache" == /Volumes/nas/* || "$cache_target" == /Volumes/nas/* ]]; then
    guard="$HOME/.config/rustdesk-build-cache/guard.sh"
    if [[ ! -x "$guard" ]]; then echo "NAS cache guard is unavailable: $guard" >&2; exit 2; fi
    "$guard" --ready
  fi
done
if [[ "$check_arkts" == 0 && -d "${PUB_CACHE:-$HOME/.pub-cache}" ]]; then
  export PUB_CACHE="$(cd "${PUB_CACHE:-$HOME/.pub-cache}" && pwd -P)"
fi

core_root="$(python3 scripts/ohos-port-core.py prepare)"
source scripts/ohos-env.sh
export OHOS_DEPS_DIR="${OHOS_DEPS_DIR:-$OHOS_VCPKG_PREFIX}"
export SODIUM_LIB_DIR_aarch64_unknown_linux_ohos="$OHOS_DEPS_DIR/lib"
export CARGO_TARGET_DIR="$repo_root/target/ohos-port-build/cargo"

command -v cargo >/dev/null || { echo "Missing required command: cargo" >&2; exit 2; }
if [[ "$check_arkts" == 0 ]]; then
  for command_name in flutter dart; do
    command -v "$command_name" >/dev/null || { echo "Missing required command: $command_name" >&2; exit 2; }
  done
  codegen="${FLUTTER_RUST_BRIDGE_CODEGEN:-$HOME/.cargo/bin/flutter_rust_bridge_codegen}"
  if [[ ! -x "$codegen" || "$("$codegen" --version)" != 'flutter_rust_bridge_codegen 1.80.1' ]]; then
    echo 'flutter_rust_bridge_codegen 1.80.1 is required' >&2
    exit 2
  fi
fi

# These existing builders also provide the arm64-linux layout used by magnum-opus.
for dependency in libvpx libyuv libopus libsodium; do
  bash "scripts/build-$dependency-ohos.sh"
done
# build.rs uses hbb_common on the host as well as in the OHOS library.
bash scripts/build-libsodium-ohos.sh --host
host_triple="$(rustc -vV | sed -n 's/^host: //p')"
export "SODIUM_LIB_DIR_${host_triple//-/_}=$repo_root/target/ohos-port-build/host-libsodium/lib"
for dependency in vpx yuv opus sodium; do
  test -s "$OHOS_DEPS_DIR/lib/lib$dependency.a" || {
    echo "OHOS_DEPS_DIR has no lib$dependency.a: $OHOS_DEPS_DIR" >&2; exit 2;
  }
done

backup="$(mktemp -d "${TMPDIR:-/tmp}/rustdesk-ohos-port.XXXXXX")"
pubspec_backed_up=0
created_inline_rs=0

apply_hbb_common_ohos_guard() {
  local cargo_toml="$core_root/libs/hbb_common/Cargo.toml"
  local lib_rs="$core_root/libs/hbb_common/src/lib.rs"
  if [[ ! -f "$cargo_toml" || ! -f "$lib_rs" ]]; then
    return 0
  fi
  python3 - "$cargo_toml" "$lib_rs" "$backup/hbb_common" <<'PY'
import re
import shutil
from pathlib import Path
import sys

cargo_toml = Path(sys.argv[1])
lib_rs = Path(sys.argv[2])
backup_dir = Path(sys.argv[3])

cargo_text = cargo_toml.read_text(encoding="utf-8")
lib_text = lib_rs.read_text(encoding="utf-8")

linux_header = '[target.\'cfg(target_os = "linux")\'.dependencies]'
ohos_header = '[target.\'cfg(all(target_os = "linux", not(target_env = "ohos")))\'.dependencies]'

lines = cargo_text.splitlines(keepends=True)
section = None
x11_index = None
for index, line in enumerate(lines):
    stripped = line.strip()
    if stripped.startswith("["):
        section = stripped
    elif section == linux_header and re.match(r"^x11\s*=", stripped):
        x11_index = index
        break

new_cargo = cargo_text
if x11_index is not None:
    newline = "\r\n" if lines[x11_index].endswith("\r\n") else "\n"
    updated_lines = list(lines[:x11_index])
    rest = lines[x11_index + 1:]
    reopen = False
    for tail_line in rest:
        tail_stripped = tail_line.strip()
        if not tail_stripped or tail_stripped.startswith("#"):
            continue
        if tail_stripped.startswith("["):
            break
        reopen = True
        break
    if updated_lines and updated_lines[-1].strip() == linux_header and not reopen:
        updated_lines[-1] = f"{ohos_header}{newline}"
    else:
        updated_lines.append(f"{ohos_header}{newline}")
    updated_lines.append(lines[x11_index])
    if reopen:
        updated_lines.append(f"{linux_header}{newline}")
    updated_lines.extend(rest)
    new_cargo = "".join(updated_lines)

new_lib = re.sub(
    r'(?m)^([ \t]*)#\[cfg\(target_os\s*=\s*"linux"\)\]([ \t]*\r?\n[ \t]*pub\s+use\s+x11\s*;)',
    r'\1#[cfg(all(target_os = "linux", not(target_env = "ohos")))]\2',
    lib_text,
)

if new_cargo != cargo_text or new_lib != lib_text:
    backup_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(cargo_toml, backup_dir / "Cargo.toml")
    shutil.copy2(lib_rs, backup_dir / "lib.rs")
    if new_cargo != cargo_text:
        cargo_toml.write_text(new_cargo, encoding="utf-8")
    if new_lib != lib_text:
        lib_rs.write_text(new_lib, encoding="utf-8")
    print("Applied temporary hbb_common#630 OHOS x11 cfg guard", file=sys.stderr)
PY
}

restore_hbb_common_ohos_guard() {
  if [[ -n "${backup:-}" && -d "$backup/hbb_common" ]]; then
    if [[ -f "$backup/hbb_common/Cargo.toml" ]]; then
      cp -p "$backup/hbb_common/Cargo.toml" "$core_root/libs/hbb_common/Cargo.toml"
    fi
    if [[ -f "$backup/hbb_common/lib.rs" ]]; then
      cp -p "$backup/hbb_common/lib.rs" "$core_root/libs/hbb_common/src/lib.rs"
    fi
    rm -rf "$backup/hbb_common"
  fi
}

cleanup() {
  restore_hbb_common_ohos_guard
  if [[ "$created_inline_rs" == 1 ]]; then
    rm -f "$core_root/src/ui/inline.rs"
  fi
  if [[ "$pubspec_backed_up" == 1 ]]; then
    cp "$backup/pubspec.yaml" "$repo_root/flutter/pubspec.yaml"
    if [[ -f "$backup/pubspec.lock" ]]; then
      cp "$backup/pubspec.lock" "$repo_root/flutter/pubspec.lock"
    else
      rm -f "$repo_root/flutter/pubspec.lock"
    fi
  fi
  rm -rf "$backup"
}
trap cleanup EXIT

if [[ "$check_arkts" == 0 ]]; then
  cp flutter/pubspec.yaml "$backup/pubspec.yaml"
  if [[ -f flutter/pubspec.lock ]]; then cp flutter/pubspec.lock "$backup/pubspec.lock"; fi
  pubspec_backed_up=1
  python3 scripts/prepare-ohos-flutter.py
  (cd flutter && flutter pub get)
  # FRB 1.x scans cfg-disabled desktop modules too.
  if [[ ! -f "$core_root/src/ui/inline.rs" ]]; then
    printf '%s\n' '// FRB source-graph stub; desktop inline UI is not built on OHOS.' > "$core_root/src/ui/inline.rs"
    created_inline_rs=1
  fi
  "$codegen" --skip-deps-check --class-name Rustdesk \
    --rust-input "$core_root/src/flutter_ffi.rs" --rust-crate-dir "$core_root" \
    --rust-output "$core_root/src/bridge_generated.rs" \
    --c-output "$repo_root/target/ohos-port-build/bridge_generated.h" \
    --dart-output "$repo_root/flutter/lib/generated_bridge.dart" --skip-add-mod-to-lib \
    --llvm-path "$OHOS_NDK_HOME/native/llvm" \
    --llvm-compiler-opts="--sysroot=$OHOS_NDK_HOME/native/sysroot -isystem $OHOS_NDK_HOME/native/sysroot/usr/include/aarch64-linux-ohos"
  python3 scripts/patch-ohos-frb-dart.py flutter/lib/generated_bridge.dart
  (cd flutter && dart format lib/generated_bridge.dart && dart analyze lib/generated_bridge.dart)
fi

if ! python3 - <<'PY'
import os
from pathlib import Path
import sys

cargo_home = Path(os.environ.get("CARGO_HOME") or Path.home() / ".cargo")
sys.exit(0 if list((cargo_home / "registry/src").glob("*/openssl-src-*/openssl/Configure")) else 1)
PY
then
  # Ensure locked crates (e.g. openssl-src, zstd-sys) are fetched on cold caches before prebuilding OpenSSL.
  (cd "$core_root" && cargo fetch --locked --target aarch64-unknown-linux-ohos)
fi

# Locked crates have been fetched; do not pass exFAT metadata to C builders.
python3 scripts/clean-ohos-cargo-metadata.py "$core_root/Cargo.lock"
# Keep the locked OpenSSL build/install on NAS. Its vendored builder's
# remove_dir_all cleanup fails on the configured exFAT volume after install.
openssl_prefix="$(python3 scripts/build-openssl-ohos.py "$core_root/Cargo.lock" "$(ohos_build_jobs)")"
export AARCH64_UNKNOWN_LINUX_OHOS_OPENSSL_NO_VENDOR=1
export AARCH64_UNKNOWN_LINUX_OHOS_OPENSSL_LIB_DIR="$openssl_prefix/lib"
export AARCH64_UNKNOWN_LINUX_OHOS_OPENSSL_INCLUDE_DIR="$openssl_prefix/include"
export AARCH64_UNKNOWN_LINUX_OHOS_OPENSSL_STATIC=1

apply_hbb_common_ohos_guard
if [[ "$check_arkts" == 1 ]]; then
  status=0
  (cd "$core_root" && cargo check --locked --lib --release \
    --target aarch64-unknown-linux-ohos --no-default-features --features use_dasp) || status=$?
  restore_hbb_common_ohos_guard
  exit "$status"
fi

operation=build
if [[ "$check_only" == 1 ]]; then operation=check; fi
mkdir -p target/ohos-port-build
messages="$repo_root/target/ohos-port-build/cargo-artifacts.jsonl"
status=0
(cd "$core_root" && cargo "$operation" --locked --lib --release \
  --target aarch64-unknown-linux-ohos --no-default-features --features flutter,use_dasp \
  --message-format=json-render-diagnostics) > "$messages" || status=$?
restore_hbb_common_ohos_guard
python3 - "$messages" <<'PY'
import json
import sys
from pathlib import Path
for line in Path(sys.argv[1]).read_text(encoding='utf-8').splitlines():
    message = json.loads(line)
    if message.get('reason') == 'compiler-message':
        print(message['message'].get('rendered', ''), file=sys.stderr, end='')
PY
if [[ "$status" != 0 ]]; then exit "$status"; fi
if [[ "$check_only" == 1 ]]; then exit 0; fi
artifact="$(python3 - "$messages" "$core_root/Cargo.toml" <<'PY'
import json
from pathlib import Path
import sys
artifacts = set()
for line in Path(sys.argv[1]).read_text(encoding='utf-8').splitlines():
    message = json.loads(line)
    if (message.get('reason') == 'compiler-artifact'
            and message.get('target', {}).get('name') == 'librustdesk'
            and Path(message['manifest_path']).resolve() == Path(sys.argv[2]).resolve()):
        artifacts.update(name for name in message['filenames'] if name.endswith('.so'))
if len(artifacts) != 1:
    raise SystemExit(f'Expected one Cargo-reported core cdylib, got {sorted(artifacts)}')
print(artifacts.pop())
PY
)"
exports="$("$OHOS_NDK_HOME/native/llvm/bin/llvm-nm" -D --defined-only "$artifact")"
for symbol in session_get_rgba wire_session_start wire_main_init \
  ohos_init ohos_init_video ohos_deinit_video ohos_server_start \
  ohos_capture_start ohos_capture_stop ohos_capture_running \
  ohos_flutter_host_input_status ohos_flutter_set_host_input_permission \
  init_frb_dart_api_dl free_WireSyncReturn; do
  if ! grep -qE " [A-Za-z] ${symbol}$" <<< "$exports"; then
    echo "OHOS core is missing required Flutter symbol: $symbol" >&2; exit 1
  fi
done
library_dir="$repo_root/flutter/ohos/entry/libs/arm64-v8a"
libcxx="$OHOS_NDK_HOME/native/llvm/lib/aarch64-linux-ohos/libc++_shared.so"
test -s "$libcxx"
mkdir -p "$library_dir"
cp "$artifact" "$library_dir/liblibrustdesk.so"
cp "$libcxx" "$library_dir/libc++_shared.so"
python3 scripts/ohos-port-core.py record --core-root "$core_root" --artifact "$artifact"
python3 scripts/ohos-port-core.py verify
