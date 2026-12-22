#!/usr/bin/env python3
"""r17407 L1 retest on an Android host (throwaway): which LAN discovery pings get a pong.

  l1.py <apk> <udpping binary> <out dir>        (password in RD_PW)

The app runs as the host with LAN discovery on; its responder (UDP 21119) starts with the service.
  R   from the runner through the emulator's UDP redir (the guest sees the emulator's router 10.0.2.2,
      a private source);
  N*  from a second network namespace inside the emulator, joined to the main one by a veth pair.
      Every source address is assigned to that namespace and routed, nothing is spoofed:
        main namespace  rdv0 198.51.100.10/25 (public address, /25)
        peer namespace  rdv1 198.51.100.20/24, 198.51.100.200/24, 203.0.113.20/24, 10.88.0.20/24
      The main namespace routes 198.51.100.128/25, 203.0.113.0/24 and 10.88.0.0/24 to rdv0, with
      `ip rule ... lookup main pref 100` for those prefixes (Android's netd rules skip "main").
Each case sends one ping (RendezvousMessage.peer_discovery cmd=ping) and collects pongs for 3 s. The
pong's identifying fields are masked in the output.
"""
import json
import os
import re
import socket
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import app  # noqa: E402
from app import adb, keep, log, save, sh  # noqa: E402

APK, BIN, OUT = (os.path.abspath(a) for a in sys.argv[1:4])
app.init(OUT)
PING = bytes.fromhex('b201060a0470696e67')  # RendezvousMessage{peer_discovery{cmd:"ping"}}
RESULTS = []


def varint(b, i):
    v = s = 0
    while True:
        c = b[i]
        i += 1
        v |= (c & 0x7F) << s
        s += 7
        if not c & 0x80:
            return v, i


def fields(b):
    out, i = {}, 0
    while i < len(b):
        key, i = varint(b, i)
        if key & 7 == 2:
            n, i = varint(b, i)
            out[key >> 3] = b[i:i + n]
            i += n
        elif key & 7 == 0:
            out[key >> 3], i = varint(b, i)
        else:
            return out
    return out


def mask(s):
    if not s:
        return '(empty)'
    return s[0] + '*' * max(len(s) - 2, 0) + s[-1] + ' (len %d)' % len(s) if len(s) > 2 else '*' * len(s)


def mask_mac(m):
    if not m:
        return '(empty)'
    p = m.split(':')
    return ':'.join([p[0]] + ['**'] * (len(p) - 2) + [p[-1]]) if len(p) > 2 else '<mac>'


def pong(data, frm):
    try:
        pd = fields(fields(data).get(22, b''))
        s = {k: pd.get(k, b'').decode(errors='replace') for k in range(1, 8)}
    except Exception as e:
        return {'from': frm, 'unparsed': '%s' % e, 'bytes': len(data)}
    return {'from': frm, 'cmd': s[1], 'id': '<%d digits>' % len(s[3]), 'mac': mask_mac(s[2]), 'hostname': mask(s[5]),
            'username': mask(s[4]), 'platform': s[6], 'bytes': len(data)}


def case(name, expect_fix, out):
    pongs = []
    for line in out.splitlines():
        m = re.match(r'REPLY (\S+) (\d+) ([0-9a-f]+)', line.strip())
        if m:
            pongs.append(pong(bytes.fromhex(m.group(3)), m.group(1)))
    sent = [l.strip() for l in out.splitlines() if l.startswith(('SENT', 'ERR'))]
    r = {'case': name, 'sent': sent, 'pongs': pongs, 'expect_fix': expect_fix}
    RESULTS.append(r)
    log('[%s] %s pong(s) %s %s' % (name, len(pongs), json.dumps(pongs), sent))
    return r


def ns(cmd, timeout=30):
    return sh("nsenter --net=/proc/%s/ns/net -- sh -c '%s'" % (NS, cmd), timeout=timeout)


def ns_ping(name, src, dst, expect_fix):
    return case(name, expect_fix, ns('/data/local/tmp/udpping send %s %s 21119 %s 3000' % (src, dst, PING.hex())))


def runner_ping(name, expect_fix):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(0.3)
    s.sendto(PING, ('127.0.0.1', 21119))
    out = ['SENT runner->127.0.0.1:21119 (emulator redir)']
    end = time.time() + 3
    while time.time() < end:
        try:
            d, a = s.recvfrom(4096)
        except socket.timeout:
            continue
        out.append('REPLY %s:%d %d %s' % (a[0], a[1], len(d), d.hex()))
    return case(name, expect_fix, '\n'.join(out))


# --- setup ---------------------------------------------------------------------------------------
app.boot_and_install(APK)
app.configure('Y')
if not app.start_service():
    log('FAIL: the service did not start')
    sys.exit(1)
for _ in range(30):
    if re.search(r':527F ', sh('cat /proc/net/udp').upper()):
        break
    time.sleep(2)
log('UDP 21119 bound: %s' % [l.split()[1] for l in sh('cat /proc/net/udp').splitlines() if ':527F ' in l.upper()])
log('listener log: %s in %s' % ([l[-60:] for l in app.app_logs('lan discovery listener')][-2:], app.app_log_files()))
net = sh('ip -4 addr; echo; ip rule; echo; ip route show table all | grep -v -E "^(local|broadcast|unreachable|multicast) |fe80|ff00"')
save('net-before.txt', net)
for l in sh('ip -4 -br addr').splitlines():
    log('  addr %s' % l.strip())

# --- R: from the runner through the emulator ----------------------------------------------------
log('redir: %s' % adb('emu', 'redir', 'add', 'udp:21119:21119').strip().replace('\n', ' | '))
runner_ping('R-runner-via-emulator-redir', True)

# --- N: from a second namespace ------------------------------------------------------------------
adb('push', BIN, '/data/local/tmp/udpping')
sh('chmod 755 /data/local/tmp/udpping')
sh('setsid unshare -n sleep 98765 </dev/null >/dev/null 2>&1 &')
time.sleep(2)
NS = (sh("pgrep -f 'sleep 98765'").split() or [''])[0]
log('peer namespace holder: %s' % bool(NS))
log(sh('ip link add rdv0 type veth peer name rdv1 && ip link set rdv1 netns %s && '
       'ip addr add 198.51.100.10/25 dev rdv0 && ip link set rdv0 up && echo veth-ok' % NS).strip())
log(ns('ip link set lo up; ip link set rdv1 up; ip addr add 198.51.100.20/24 dev rdv1; '
       'ip addr add 198.51.100.200/24 dev rdv1; ip addr add 203.0.113.20/24 dev rdv1; '
       'ip addr add 10.88.0.20/24 dev rdv1; ip route add default dev rdv1; ip -4 -br addr; ip route').strip())
log(sh('ip route add 198.51.100.128/25 dev rdv0; ip route add 203.0.113.0/24 dev rdv0; '
       'ip route add 10.88.0.0/24 dev rdv0; '
       'for n in 198.51.100.0/24 203.0.113.0/24 10.88.0.0/24; do ip rule add to $n lookup main pref 100; done; '
       'echo 0 > /proc/sys/net/ipv4/conf/all/rp_filter; echo 0 > /proc/sys/net/ipv4/conf/rdv0/rp_filter; '
       'ip -4 -br addr show rdv0; ip rule | head -5').strip())
time.sleep(2)
ns_ping('N1-public-same-subnet-unicast (198.51.100.20 in rdv0 /25)', '198.51.100.20', '198.51.100.10', True)
ns_ping('N2-public-same-subnet-broadcast (198.51.100.20 -> 255.255.255.255)', '198.51.100.20', '255.255.255.255', True)
ns_ping('N3-public-outside-the-/25 (198.51.100.200)', '198.51.100.200', '198.51.100.10', False)
ns_ping('N4-routed-public (203.0.113.20)', '203.0.113.20', '198.51.100.10', False)
ns_ping('N5-routed-private (10.88.0.20)', '10.88.0.20', '198.51.100.10', True)
# The same sources again, to rule out a lost first datagram.
ns_ping('N3-again', '198.51.100.200', '198.51.100.10', False)
ns_ping('N4-again', '203.0.113.20', '198.51.100.10', False)
runner_ping('R-again', True)

# --- verdicts ------------------------------------------------------------------------------------
save('net-after.txt', sh('ip -4 addr; echo; ip rule; echo; ip route; echo; cat /proc/net/udp'))
keep(app.dump(), 'end')
with open(os.path.join(OUT, 'results.json'), 'w') as f:
    json.dump(RESULTS, f, indent=1)
log('--- summary (VARIANT=%s); "fix expects" is the behaviour the fixed build should show' % os.environ.get('VARIANT', '?'))
for r in RESULTS:
    got = bool(r['pongs'])
    log('%-70s %-5s fix expects %-5s %s' % (r['case'], 'pong' if got else 'none', 'pong' if r['expect_fix'] else 'none',
                                            'MATCH' if got == r['expect_fix'] else 'DIFF'))
sh('kill %s' % NS)
sys.exit(0)
