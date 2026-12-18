# Lock after session end, per way the connection ends. Sourced after common.sh.

rc_start() {
  RCL=$W/out/rdctl-$1.log; RCN=0; RCP=0
  rm -f $W/rc.fifo; mkfifo $W/rc.fifo
  (cd $W/pb && RD_PW=$RDPW exec python3 -u rdctl.py 127.0.0.1 21118 $W/out/frames < $W/rc.fifo > $RCL 2>&1) &
  exec 3>$W/rc.fifo
}
rc() {
  RCN=$((RCN + 1)); echo "$*" >&3
  local i; for i in $(seq 1 240); do grep -q "DONE $RCN " $RCL && break; sleep 0.5; done
  tail -n +$((RCP + 1)) $RCL; RCP=$(wc -l < $RCL)
}
rc_end() { exec 3>&-; sleep 3; tail -n +$((RCP + 1)) $RCL; }

SID=
sid() { [ -n "$SID" ] || SID=$(vm "loginctl list-sessions --no-legend | awk '\$3 == \"alice\" && \$0 ~ /seat0/ {print \$1; exit}'"); echo $SID; }
locked() { vm "loginctl show-session $(sid) -p LockedHint --value"; }
unlock() { vm "loginctl unlock-session $(sid)"; sleep 3; }
closed() { # the last "Connection closed" line of the user's --server
  vm "grep -h 'Connection closed' /home/alice/.local/share/logs/RustDesk/server/*.log 2>/dev/null | tail -1 | sed 's/^.*Connection closed/Connection closed/'"
}

# Busy screen: a terminal printing random text, so video keeps flowing.
busy() {
  sess_bg busy 'kgx -- bash -c "while :; do head -c 3000 /dev/urandom | base64; sleep 0.03; done"'
  sleep 4
}

# trial <label> <login flags> <commands...>: log in with lock after session end, run the commands,
# then report whether the session locked and how the connection closed.
trial() {
  local label=$1 flags=$2; shift 2
  unlock
  local before=$(locked)
  rc_start "$label"
  rc login lock $flags > /tmp/rc.txt; grep -E "LOGIN|EOF" /tmp/rc.txt
  rc pump 3 > /dev/null
  local t0=$(date +%s.%N)
  local c; for c in "$@"; do
    case $c in
      linkoff:*) mon "set_link n0 off" > /dev/null; echo "link off $(date +%T)"; sleep ${c#linkoff:}; mon "set_link n0 on" > /dev/null; echo "link on $(date +%T)"; sleep 3 ;;
      *) rc $c | grep -E "RST|STALL|EOF|PEER-CLOSE" ;;
    esac
  done
  sleep 6
  echo "TRIAL $label: locked_before=$before locked_after=$(locked) | $(closed)" | tee -a $W/out/trials.txt
  rc_end > /dev/null
}

# The ways a remote-control connection can end, each with lock after session end on.
round() { # $1 = build label
  busy
  echo "### $1: control (the peer closes)"
  trial $1-close "" close
  echo "### $1: RST (a crashed client, read and write race)"
  local i; for i in $(seq 1 10); do trial $1-rst$i "" rst; done
  echo "### $1: stalled client, 4 KiB receive buffer, best quality (send timeout 12 s vs read timeout 30 s)"
  for i in 1 2; do trial $1-stall$i "small best" "stall 45" rst; done
  echo "### $1: guest link down 45 s"
  for i in 1 2; do trial $1-linkoff$i "best" linkoff:45; done
  echo "### $1 summary"
  grep -h "^TRIAL $1-" $W/out/trials.txt | sed 's/^/  /'
  unlock
}
