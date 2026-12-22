#!/bin/bash
# One test per job: ITEM (a1, l4, l1) on the VARIANT APK. Runs inside the emulator step.
set -u
PY="$RUNNER_TEMP/venv/bin/python"
APK="$RUNNER_TEMP/apk/$VARIANT.apk"
case "$ITEM" in
  a1) exec "$PY" -I e2e/a1.py "$APK" "$RUNNER_TEMP/out" ;;
  l4) exec "$PY" -I e2e/l4.py "$APK" "$RUNNER_TEMP/out" ;;
  l4b) exec "$PY" -I e2e/l4b.py "$APK" "$RUNNER_TEMP/out" ;;
  l4c) exec "$PY" -I e2e/l4c.py "$APK" "$RUNNER_TEMP/out" ;;
  badkey) exec "$PY" -I e2e/badkey.py "$APK" "$RUNNER_TEMP/out" ;;
  jni) exec "$PY" -I e2e/jni.py "$APK" "$RUNNER_TEMP/out" ;;
  keys) exec "$PY" -I e2e/keys.py "$APK" "$RUNNER_TEMP/out" ;;
  l1) exec "$PY" -I e2e/l1.py "$APK" "$RUNNER_TEMP/udpping" "$RUNNER_TEMP/out" ;;
  *) echo "unknown item $ITEM"; exit 1 ;;
esac
