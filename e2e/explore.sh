#!/bin/bash
# What the emulator offers for the L1 e2e (no RustDesk involved): its interfaces and netmasks, policy
# routing, whether a second network namespace joined by a veth pair works, and whether a UDP datagram
# from the runner reaches the guest through the emulator's "redir" (and from which source).
#   explore.sh <udpping binary> <out dir>
set -u
BIN=$1; OUT=$2; mkdir -p "$OUT"
exec > >(tee -a "$OUT/explore.txt") 2>&1
a() { adb shell "$@" 2>&1; }
adb wait-for-device; adb root; sleep 3; adb wait-for-device
for i in $(seq 1 60); do [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ] && break; sleep 2; done
echo "== props"
for p in ro.build.version.release ro.build.version.sdk ro.build.type ro.debuggable ro.kernel.android.checkjni \
         dalvik.vm.checkjni dalvik.vm.heapgrowthlimit dalvik.vm.heapsize dalvik.vm.heapstartsize; do
  echo "$p=$(adb shell getprop $p | tr -d '\r')"
done
a uname -r; a getenforce; a id
echo "== ip -4 addr (main namespace)"; a ip -4 addr
echo "== links"; a ip -br link | sed -E 's/([0-9a-f]{2}:){5}[0-9a-f]{2}/<mac>/g'
echo "== ip rule"; a ip rule
echo "== routes (all tables, unicast only)"; a "ip route show table all | grep -v -E '^(local|broadcast|unreachable|multicast) |fe80|ff00|^anycast'" | head -60
echo "== netns"; a 'ip netns list; ls -la /data/vendor/var/run/netns /var/run/netns 2>&1 | head'
echo "== toybox applets"; a toybox | tr -s ' \r\n' '\n' | grep -x -E 'unshare|nsenter|nc|netcat|sysctl|setsid|pgrep|nohup|timeout|ping' | tr '\n' ' '; echo
echo "== rp_filter"; a 'for f in /proc/sys/net/ipv4/conf/*/rp_filter; do echo "$f $(cat $f)"; done'
echo "== iptables INPUT"; a 'iptables -S INPUT; iptables -S fw_INPUT | head -5; iptables -S bw_INPUT | head -5'
echo "== process namespaces"; a 'ls -l /proc/1/ns/net /proc/self/ns/net'

adb push "$BIN" /data/local/tmp/udpping >/dev/null && a chmod 755 /data/local/tmp/udpping
echo "== helper: $(a /data/local/tmp/udpping 2>&1 | head -1)"

echo "== second namespace + veth"
a 'setsid unshare -n sleep 98765 </dev/null >/dev/null 2>&1 &'
sleep 2
NS=$(a pgrep -f 'sleep 98765' | tr -d '\r' | head -1)
echo "ns holder pid: ${NS:-none}"
if [ -n "$NS" ]; then
  a "ls -l /proc/$NS/ns/net"
  a "ip link add rdv0 type veth peer name rdv1 && ip link set rdv1 netns $NS && echo veth-ok"
  a "ip addr add 198.51.100.10/25 dev rdv0 && ip link set rdv0 up && echo rdv0-ok"
  echo "nsenter forms:"; a "nsenter --net=/proc/$NS/ns/net -- readlink /proc/self/ns/net"; a "nsenter -n=/proc/$NS/ns/net readlink /proc/self/ns/net"; a "nsenter -t $NS -n -- readlink /proc/self/ns/net"
  a "nsenter --net=/proc/$NS/ns/net -- sh -c 'ip link set lo up; ip link set rdv1 up; ip addr add 198.51.100.20/24 dev rdv1; ip addr add 198.51.100.200/24 dev rdv1; ip addr add 203.0.113.20/24 dev rdv1; ip addr add 10.88.0.20/24 dev rdv1; ip route add default dev rdv1; ip -4 addr; ip route'"
  a "ip route add 198.51.100.128/25 dev rdv0; ip route add 203.0.113.0/24 dev rdv0; ip route add 10.88.0.0/24 dev rdv0;
     for n in 198.51.100.0/24 203.0.113.0/24 10.88.0.0/24; do ip rule add to \$n lookup main pref 100; done;
     echo 0 > /proc/sys/net/ipv4/conf/all/rp_filter; echo 0 > /proc/sys/net/ipv4/conf/rdv0/rp_filter; ip rule | head -8"
  a 'setsid /data/local/tmp/udpping listen 21119 40 > /data/local/tmp/listen.txt 2>&1 < /dev/null &'
  sleep 1
  for src in 198.51.100.20 198.51.100.200 203.0.113.20 10.88.0.20; do
    echo "-- from $src (unicast)"; a "nsenter --net=/proc/$NS/ns/net -- /data/local/tmp/udpping send $src 198.51.100.10 21119 b201060a0470696e67 1500"
  done
  echo "-- from 198.51.100.20 (broadcast)"; a "nsenter --net=/proc/$NS/ns/net -- /data/local/tmp/udpping send 198.51.100.20 255.255.255.255 21119 b201060a0470696e67 1500"
fi

echo "== runner -> guest via emulator redir"
adb emu redir add udp:21119:21119 2>&1 | head -3
adb emu redir list 2>&1 | head -5
python3 - <<'EOF'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(3)
s.sendto(bytes.fromhex('b201060a0470696e67'), ('127.0.0.1', 21119))
try:
    d, a = s.recvfrom(4096)
    print('runner got', len(d), 'bytes', d[:8], 'from', a)
except socket.timeout:
    print('runner got nothing within 3 s')
EOF
sleep 2
echo "== guest listener saw"; a cat /data/local/tmp/listen.txt
echo "== done"
