#!/usr/bin/env bash
# Install / restart the RustDesk HarmonyOS app on the connected device and
# print the controlled-side credentials from hilog.
#
# Usage:
#   bash harmonyos/run.sh                 # install the signed HAP, restart, print ID/password
#   bash harmonyos/run.sh --no-install    # restart the already installed app only
#   bash harmonyos/run.sh --device <id>   # pick an hdc target (default: first connected)
#   bash harmonyos/run.sh --hap <file>    # install a specific .hap
#
# Environment overrides: HDC, HDC_TARGET, HAP, WAIT_SECONDS (default 20).
set -u -o pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HDC="${HDC:-$HOME/command-line-tools/sdk/default/openharmony/toolchains/hdc}"
HAP="${HAP:-$REPO_ROOT/harmonyos/entry/build/default/outputs/default/entry-default-signed.hap}"
TARGET="${HDC_TARGET:-}"
WAIT_SECONDS="${WAIT_SECONDS:-20}"
BUNDLE="com.rustdesk.ohos"
ABILITY="EntryAbility"
INSTALL=1

usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --no-install) INSTALL=0 ;;
    --device) TARGET="${2:-}"; shift ;;
    --hap) HAP="${2:-}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

[ -x "$HDC" ] || { echo "ERROR: hdc not found at $HDC (set HDC=/path/to/hdc)" >&2; exit 1; }

if [ -z "$TARGET" ]; then
  TARGET="$("$HDC" list targets 2>/dev/null | grep -v -E '^\[Empty\]|^$' | head -1)"
fi
[ -n "$TARGET" ] || { echo "ERROR: no HarmonyOS device connected (hdc list targets is empty)" >&2; exit 1; }
HDC_CMD=("$HDC" -t "$TARGET")

echo "INFO: device $TARGET"

if [ "$INSTALL" -eq 1 ]; then
  [ -f "$HAP" ] || { echo "ERROR: HAP not found: $HAP" >&2; exit 1; }
  echo "INFO: installing $(basename "$HAP")"
  if ! "${HDC_CMD[@]}" install -r "$HAP" 2>&1 | tail -2; then
    echo "ERROR: install failed" >&2
    exit 1
  fi
fi

# Clear hilog so the credentials read below belong to this launch only.
"${HDC_CMD[@]}" shell "hilog -r >/dev/null 2>&1; aa force-stop $BUNDLE" >/dev/null 2>&1
"${HDC_CMD[@]}" shell "aa start -b $BUNDLE -a $ABILITY" 2>&1 | tail -1

# Wait for the app to print the rendezvous ID and the temp password.
line=""
i=0
while [ "$i" -lt "$WAIT_SECONDS" ]; do
  sleep 1
  i=$((i + 1))
  line="$("${HDC_CMD[@]}" shell "hilog -x -T RustDeskAbility 2>/dev/null" 2>/dev/null \
    | grep -a 'rustdesk_id=' | tail -1)"
  [ -n "$line" ] && break
done

if [ -z "$line" ]; then
  echo "ERROR: app did not report an ID within ${WAIT_SECONDS}s; check: hdc -t $TARGET shell \"hilog -x\"" >&2
  exit 1
fi

id="$(printf '%s' "$line" | sed -n 's/.*rustdesk_id=\([^ ]*\).*/\1/p')"
pwd="$(printf '%s' "$line" | sed -n 's/.*rustdesk_pwd=\([^ ]*\).*/\1/p')"
perm="$(printf '%s' "$line" | sed -n 's/.*rustdesk_has_perm_pwd=\([^ ]*\).*/\1/p')"

hilog="$("${HDC_CMD[@]}" shell "hilog -x -T RustDeskAbility 2>/dev/null" 2>/dev/null)"
perms_line="$(printf '%s' "$hilog" | grep -a 'one-time permissions' | tail -1)"
capture_line="$(printf '%s' "$hilog" | grep -a 'auto capture start' | tail -1)"

echo
echo "==== RustDesk (HarmonyOS) ===="
echo "ID:                 $id"
echo "Temporary password: $pwd"
if [ "$perm" = "1" ]; then
  echo "Permanent password: configured"
else
  echo "Permanent password: not set"
fi
[ -n "$perms_line" ] && echo "Permissions:        $(printf '%s' "$perms_line" | sed 's/.*one-time permissions: //')"
[ -n "$capture_line" ] && echo "Screen capture:     $(printf '%s' "$capture_line" | sed 's/.*auto capture start //')"

RUST_LOG="$("${HDC_CMD[@]}" shell "ls /data/app/el2/100/base/$BUNDLE/haps/entry/files/home/.local/share/logs/RustDesk/rustdesk-ohos/rs_rCURRENT.log 2>/dev/null" 2>/dev/null)"
if [ -n "$RUST_LOG" ]; then
  echo "Rust log:           $RUST_LOG"
fi
echo "Restart later with: HDC=$HDC HDC_TARGET=$TARGET bash $REPO_ROOT/harmonyos/run.sh --no-install"
