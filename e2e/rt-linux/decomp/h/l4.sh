#!/bin/bash
# L4 repro, one fresh host per case so VmHWM starts clean: l4.sh <image> <out> "<msgs> <entries> <fmt>"...
set -u
D=$HOME/rt-linux/decomp; P=$D/p.sh; IMG=$1; OUT=$2; shift 2
run_case() {  # msgs entries fmt
  PW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
  $P ps -aq --filter "name=^fixdecomp-l4host\$" | xargs -r $P rm -f -t 0 >/dev/null
  $P run -d --name fixdecomp-l4host --network none -e RD_PW=$PW -v $D/h:/h:ro $IMG bash /h/host.sh >/dev/null
  for i in $(seq 1 30); do $P exec fixdecomp-l4host sh -c 'ss -tlnp | grep -q ":21118 "' && break; sleep 1; done
  SPID=$($P exec fixdecomp-l4host pgrep -o -f -- '--server')
  echo "== $IMG case: $*" | tee -a $OUT
  $P exec -e RD_PW=$PW fixdecomp-l4host python3 -u /h/clipflood.py $SPID "$@" 2>&1 | tee -a $OUT
  $P exec fixdecomp-l4host sh -c 'grep -h -i "clipboard" /root/.local/share/logs/RustDesk/server/*.log | grep -v -i "audit\|listener" | cut -c1-220 | tail -6' | tee -a $OUT
  $P rm -f -t 0 fixdecomp-l4host >/dev/null
}
for c in "$@"; do run_case $c; done
