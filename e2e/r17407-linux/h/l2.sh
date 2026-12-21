#!/bin/bash
# L2 (#17396): Linux FUSE file clipboard, unrequested responses. Usage: l2.sh [paste|disconnect] [N] [SZ]
set -u
D=$HOME/rd-r17407-linux; P=$D/p.sh; IMG=rd17407
MODE=${1:-paste}; N=${2:-300}; SZ=${3:-1048576}; OUT=$D/logs/l2-$MODE-$N.txt
PW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
$P ps -aq --filter "name=^l2host\$" | xargs -r $P rm -f -t 0 >/dev/null
$P run -d --name l2host --network none --device /dev/fuse --cap-add SYS_ADMIN --security-opt apparmor=unconfined \
  -e RD_PW=$PW -v $D/h:/h:ro $IMG bash /h/host.sh >/dev/null
for i in $(seq 1 30); do $P exec l2host sh -c 'ss -tlnp | grep -q ":21118 "' && break; sleep 1; done
SPID=$($P exec l2host pgrep -o -f -- '--server')
echo "server pid $SPID" | tee $OUT
$P exec -e RD_PW=$PW -e MODE=$MODE -e N=$N -e SZ=$SZ l2host python3 -u /h/fuse_ctl.py $SPID 2>&1 | tee -a $OUT
echo "== host log" | tee -a $OUT
$P exec l2host sh -c 'f=/root/.local/share/logs/RustDesk/server; echo "stream id mismatch lines: $(cat $f/*.log | grep -c "stream id mismatch")"; grep -h -i "fuse\|file contents response\|format data response" $f/*.log | grep -v "stream id mismatch" | cut -c1-220 | tail -15' | tee -a $OUT
$P rm -f -t 0 l2host >/dev/null
