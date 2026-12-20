#!/bin/bash
# mac.sh <secret> <RustDesk.app> <out>: post-merge keyboard smoke, macOS controller (Input source 2) against the Linux peer (de layout).
set -euo pipefail
SEC=$1; APP=$2; O=$3; mkdir -p "$O"
HP=$(sed -n 1p "$SEC"); PW=$(sed -n 2p "$SEC")
echo "${HP%:*} smoke-host.test" | sudo tee -a /etc/hosts >/dev/null
CFG=~/Library/Preferences/com.carriez.RustDesk; mkdir -p "$CFG"
printf "[options]\ncustom-rendezvous-server = '127.0.0.1:1'\nenable-lan-discovery = 'N'\n" > "$CFG/RustDesk2.toml"
printf "[options]\ninput-source = 'Input source 2'\nenable-check-update = 'N'\n" > "$CFG/RustDesk_local.toml"
EV=$RUNNER_TEMP/ev
open -n "$APP" --args --connect "smoke-host.test:${HP##*:}" --password "$PW"
sleep 45
"$EV" geom | tee "$O/geom.txt"
screencapture -x "$O/session.png" || true
read -r SW SH < <(awk '/^screen/{print $2, $3}' "$O/geom.txt")
read -r X Y W H < <(awk '/^win/{if ($4*$5 > best) {best=$4*$5; l=$2" "$3" "$4" "$5}} END{print l}' "$O/geom.txt")
CX=$((X + W / 2)); CY=$((Y + H / 2 + 20))
if [ $((X + W + 80)) -lt "$SW" ]; then PX=$((X + W + 40)); PY=$CY
elif [ "$X" -gt 80 ]; then PX=$((X - 40)); PY=$CY
elif [ $((Y + H + 80)) -lt "$SH" ]; then PX=$CX; PY=$((Y + H + 40))
else PX=$CX; PY=3; fi
IN="$CX,$CY"; OUTP="$PX,$PY"
echo "in=$IN out=$OUTP" | tee -a "$O/geom.txt"
run() { "$EV" seq "$1" | tee -a "$O/timeline.txt"; }
TYPE="l:type_ab t:0 s:150 t:11 s:1500"
CLEAN="l:==_cleanup m:$IN s:300 md:58 s:150 mu:58 s:200 md:61 s:150 mu:61 s:300 t:36 s:1500"
run "l:==_start c:$IN s:2000 t:36 s:1500"
run "l:==_T1_type_hello t:4 s:120 t:14 s:120 t:37 s:120 t:37 s:120 t:31 s:120 t:36 s:1500"
run "l:==_G1_Option_R+Q_twice_(de_peer:_@@) md:61 s:150 t:12 s:150 t:12 s:150 mu:61 s:300 t:36 s:1500"
screencapture -x "$O/typed.png" || true
for i in 1 2; do
  run "l:==_M1_both_Option_keys_held,_pointer_leaves_[r$i] md:58 s:300 md:61 s:400 m:$OUTP s:800 mu:61 s:200 mu:58 s:400 m:$IN s:1500 $TYPE"
  screencapture -x "$O/m1-r$i.png" || true; run "$CLEAN"
  run "l:==_M2_Option_L_held,_Option_R_tapped,_pointer_leaves_[r$i] md:58 s:300 md:61 s:200 mu:61 s:300 m:$OUTP s:800 mu:58 s:400 m:$IN s:1500 $TYPE"
  screencapture -x "$O/m2-r$i.png" || true; run "$CLEAN"
  run "l:==_M0_Option_L_only,_pointer_leaves_[r$i] md:58 s:300 m:$OUTP s:800 mu:58 s:400 m:$IN s:1500 $TYPE"
  screencapture -x "$O/m0-r$i.png" || true; run "$CLEAN"
done
run "l:==_T1_again t:4 s:120 t:14 s:120 t:37 s:120 t:37 s:120 t:31 s:120 t:36 s:1500"
run "l:==_end"
