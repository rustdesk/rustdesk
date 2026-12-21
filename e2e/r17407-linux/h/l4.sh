#!/bin/bash
# L4: clipboard decompression budget. Each case gets a fresh host so VmHWM starts clean.
set -u
D=$HOME/rd-r17407-linux; P=$D/p.sh; IMG=rd17407; OUT=$D/logs/l4.txt
run_case() {  # msgs entries fmt
  PW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
  $P ps -aq --filter "name=^l4host\$" | xargs -r $P rm -f -t 0 >/dev/null
  $P run -d --name l4host --network none -e RD_PW=$PW -v $D/h:/h:ro $IMG bash /h/host.sh >/dev/null
  for i in $(seq 1 30); do $P exec l4host sh -c 'ss -tlnp | grep -q ":21118 "' && break; sleep 1; done
  SPID=$($P exec l4host pgrep -o -f -- '--server')
  $P exec -e RD_PW=$PW l4host python3 -u /h/clipflood.py $SPID "$@" 2>&1 | tee -a $OUT
  $P exec l4host sh -c 'grep -h -i "clipboard" /root/.local/share/logs/RustDesk/server/*.log | grep -v -i "audit" | cut -c1-200 | tail -4' | tee -a $OUT
  $P rm -f -t 0 l4host >/dev/null
}
for c in "$@"; do run_case $c; done
