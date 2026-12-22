#!/bin/bash
# L3 driver. Usage: l3.sh <variant: master|pr> [cases...]  (default A B C D E F G H I J)
set -u
V=$1; shift
D=$HOME/rt-linux/fixlinux; P=$D/p.sh; IMG=fixlinux-rt-$V; OUT=$D/logs/l3-$V.txt
CASES=${*:-A B C D E F G H I J}
[ -n "${APPEND:-}" ] || : > $OUT
echo "== variant $V, image $IMG" | tee -a $OUT
for CASE in $CASES; do
  PW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
  N=fixlinux-l3$CASE
  $P ps -aq --filter "name=^$N\$" | xargs -r $P rm -f -t 0 >/dev/null
  $P run -d --name $N --network none -e RD_PW=$PW -v $D/h:/h:ro $IMG bash /h/l3-host.sh $CASE >/dev/null
  SPID=
  for i in $(seq 1 60); do SPID=$($P exec $N pgrep -u ubuntu -o -f -- '--server'); [ -n "$SPID" ] && break; sleep 1; done
  for i in $(seq 1 30); do $P exec $N sh -c 'ss -tln | grep -q ":21118 "' && break; sleep 1; done
  {
  echo "=== case $CASE"
  $P exec $N sh -c 'echo "rustdesk $(dpkg-query -W -f "\${Version}" rustdesk)"; echo "/etc/fakelogin: $(tr "\n" " " < /etc/fakelogin)"; echo "ls -l /tmp/.X11-unix (owner name):"; ls -l /tmp/.X11-unix/ | tail -n +2 | awk "{print \"  \" \$3, \$NF}"; for x in $(pgrep -x Xvfb); do echo "  Xvfb pid $x user $(ps -o user= -p $x) args $(tr "\\0" " " < /proc/$x/cmdline | cut -d" " -f2-7)"; done'
  echo "service log:"; { $P exec $N sh -c 'grep -rh "DISPLAY:\|XAUTHORITY:" /root/.local/share/logs/RustDesk/ 2>/dev/null'; $P logs $N 2>&1 | grep "DISPLAY:\|XAUTHORITY:"; } | cut -c1-160
  echo "user --server pid=$SPID env:"; [ -n "$SPID" ] && $P exec $N sudo -u ubuntu sh -c "tr '\0' '\n' < /proc/$SPID/environ | grep -E '^(DISPLAY|XAUTHORITY)='"
  echo "probe:"; $P exec -e RD_PW=$PW $N timeout 60 python3 -u /h/x11probe.py
  } 2>&1 | tee -a $OUT
  [ -n "${KEEP:-}" ] || $P rm -f -t 0 $N >/dev/null
done
