#!/bin/bash
# L1: which discovery pings get a pong, and what a real discoverer saves. Usage: l1.sh <variant: master|pr>
# All networks are --internal (no route out). Same topology as the reproduction (refs/e2e/r17407-linux-harness).
set -u
V=$1
D=$HOME/rt-linux/fixlinux; P=$D/p.sh; OUT=$D/logs/l1-$V.txt; IMG=fixlinux-rt-$V
: > $OUT
log() { echo "$*" | tee -a $OUT; }
bash $D/h/l1-clean.sh >/dev/null 2>&1
$P network create --internal --subnet 10.77.1.0/24 fixlinux-A >/dev/null
$P network create --internal --subnet 10.77.2.0/24 fixlinux-B >/dev/null
$P network create --internal --subnet 198.51.100.0/24 fixlinux-C >/dev/null
$P network create --internal --subnet 203.0.113.0/24 fixlinux-P >/dev/null
$P run -d --name fixlinux-l1resp --hostname rdresp --cap-add NET_ADMIN \
  --network fixlinux-A:ip=10.77.1.10,mac=02:00:00:00:00:a1 --network fixlinux-P:ip=203.0.113.10,mac=02:00:00:00:00:b1 \
  -v $D/h:/h:ro $IMG bash /h/l1-resp.sh >/dev/null
$P run -d --name fixlinux-l1rtr --cap-add NET_ADMIN --sysctl net.ipv4.ip_forward=1 \
  --network fixlinux-A:ip=10.77.1.2 --network fixlinux-B:ip=10.77.2.2 --network fixlinux-C:ip=198.51.100.2 $IMG sleep infinity >/dev/null
$P run -d --name fixlinux-l1pa --cap-add NET_ADMIN --network fixlinux-A:ip=10.77.1.20 -v $D/h:/h:ro $IMG bash -c 'ip route replace default via 10.77.1.2; sleep infinity' >/dev/null
$P run -d --name fixlinux-l1pb --cap-add NET_ADMIN --network fixlinux-B:ip=10.77.2.20 -v $D/h:/h:ro $IMG bash -c 'ip route replace default via 10.77.2.2; sleep infinity' >/dev/null
$P run -d --name fixlinux-l1pc --cap-add NET_ADMIN --network fixlinux-C:ip=198.51.100.20 -v $D/h:/h:ro $IMG bash -c 'ip route replace default via 198.51.100.2; sleep infinity' >/dev/null
$P run -d --name fixlinux-l1pp --cap-add NET_ADMIN --network fixlinux-P:ip=203.0.113.20 -v $D/h:/h:ro $IMG bash -c 'ip route replace default dev eth0; sleep infinity' >/dev/null
for i in $(seq 1 30); do $P exec fixlinux-l1resp sh -c 'ss -ulnp | grep -q ":21119 "' && break; sleep 1; done
log "== variant $V, image $IMG, rustdesk $($P exec fixlinux-l1resp dpkg-query -W -f '${Version}' rustdesk)"
log "== responder"
$P exec fixlinux-l1resp sh -c 'ip -4 -br addr; ip route; ss -ulnp | grep 21119' | tee -a $OUT
{ $P exec fixlinux-l1resp sh -c 'grep -h "lan discovery listener" /root/.local/share/logs/RustDesk/server/*.log 2>/dev/null'; $P logs fixlinux-l1resp 2>&1 | grep "lan discovery listener"; } | tail -1 | tee -a $OUT
for c in pa pb pc pp; do log "== route $c"; $P exec fixlinux-l1$c ip route | tee -a $OUT; done
run() { $P exec fixlinux-l1$1 python3 /h/lanping.py "$2" "$3" | tee -a $OUT; }
log "== pings (discovery on, default)"
run pa a-same-subnet-broadcast 255.255.255.255
run pa a-same-subnet-unicast 10.77.1.10
run pb b-routed-private-unicast 10.77.1.10
run pb b-routed-private-broadcast 255.255.255.255
run pc c-routed-public-unicast 10.77.1.10
run pp p-public-lan-broadcast 255.255.255.255
run pp p-public-lan-unicast 203.0.113.10
log "== control: enable-lan-discovery N"
$P exec fixlinux-l1resp /usr/bin/rustdesk --option enable-lan-discovery N 2>&1 | tail -1 | tee -a $OUT
sleep 2
run pa a-same-subnet-broadcast-off 255.255.255.255
run pp p-public-lan-broadcast-off 255.255.255.255
run pc c-routed-public-unicast-off 10.77.1.10
$P exec fixlinux-l1resp /usr/bin/rustdesk --option enable-lan-discovery Y 2>&1 | tail -1 | tee -a $OUT
sleep 2
run pa a-same-subnet-broadcast-on-again 255.255.255.255
run pc c-routed-public-unicast-on-again 10.77.1.10
log "== real discoverer (Flutter UI, Discovered tab): what it saves (Wake-on-LAN uses ip_mac)"
$P exec fixlinux-l1pa bash /h/l1-disc.sh a-same-subnet-flutter | tee -a $OUT
$P exec fixlinux-l1pp bash /h/l1-disc.sh p-public-lan-flutter | tee -a $OUT
$P exec fixlinux-l1pc bash /h/l1-disc.sh c-routed-public-flutter | tee -a $OUT
log "== responder interfaces (MAC last octet per NIC)"
$P exec fixlinux-l1resp sh -c 'ip -br link' | sed -E 's/(02):[0-9a-f]{2}:[0-9a-f]{2}:[0-9a-f]{2}:[0-9a-f]{2}:/\1:**:**:**:**:/' | tee -a $OUT
bash $D/h/l1-clean.sh >/dev/null 2>&1
