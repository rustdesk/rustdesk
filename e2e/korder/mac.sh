#!/bin/bash
# mac.sh <secret> <dir with base/ and pr/ RustDesk.app> <out>: macOS controller (Input source 2), builds alternate.
set -euo pipefail
SEC=$1; RD=$2; O=$3; mkdir -p "$O"
HP=$(sed -n 1p "$SEC"); PW=$(sed -n 2p "$SEC")
echo "${HP%:*} korder-host.test" | sudo tee -a /etc/hosts >/dev/null
CFG=~/Library/Preferences/com.carriez.RustDesk; mkdir -p "$CFG"
printf "[options]\ncustom-rendezvous-server = '127.0.0.1:1'\nenable-lan-discovery = 'N'\n" > "$CFG/RustDesk2.toml"
printf "[options]\ninput-source = 'Input source 2'\nenable-check-update = 'N'\n" > "$CFG/RustDesk_local.toml"
KT=$RUNNER_TEMP/kt; T=AbCdEfGhIjKlMnOpQrStUvWxYz
session() {
  local b=$1 r=$2
  "$KT" log "== session $b r$r" | tee -a "$O/timeline.txt"
  open -n "$RD/$b/RustDesk.app" --args --connect "korder-host.test:${HP##*:}" --password "$PW"
  sleep 40
  "$KT" geom > "$O/geom-$b-r$r.txt"; cat "$O/geom-$b-r$r.txt"
  read -r X Y W H < <(awk '/^win/{if ($4*$5 > best) {best=$4*$5; l=$2" "$3" "$4" "$5}} END{print l}' "$O/geom-$b-r$r.txt")
  "$KT" click "$((X + W / 2)),$((Y + H / 2 + 20))" | tee -a "$O/timeline.txt"; sleep 1.5
  "$KT" enter >/dev/null; sleep 1.5
  screencapture -x "$O/$b-r$r-start.png" || true
  for i in $(seq 1 12); do "$KT" pass "mac0 [mac0-map-$b-$r-$i]" 0 "$T"; done | tee -a "$O/timeline.txt"
  for i in $(seq 1 6); do "$KT" pass "macg15 [macg15-map-$b-$r-$i]" 15 "$T"; done | tee -a "$O/timeline.txt"
  for i in $(seq 1 6); do "$KT" pass "macg30 [macg30-map-$b-$r-$i]" 30 "$T"; done | tee -a "$O/timeline.txt"
  screencapture -x "$O/$b-r$r-end.png" || true
  pkill -x RustDesk || true; sleep 3; pkill -9 -x RustDesk || true; sleep 3
}
"$KT" log "== start $(sw_vers -productVersion)" | tee -a "$O/timeline.txt"
for r in 1 2; do for b in base pr; do session $b $r; done; done
"$KT" log "== end" | tee -a "$O/timeline.txt"
