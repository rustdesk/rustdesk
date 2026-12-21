# Peer: timestamped XI2 raw key/button events on DISPLAY :87 -> /work/xi2.log
import datetime, os, subprocess
p = subprocess.Popen(['xinput', 'test-xi2', '--root'], stdout=subprocess.PIPE, text=True, env=dict(os.environ, DISPLAY=':87'))
ev = None
with open('/work/xi2.log', 'a') as out:
    for line in p.stdout:
        line = line.strip()
        if line.startswith('EVENT type'):
            ev = line.split('(')[-1].rstrip(')')
        elif line.startswith('detail:') and ev in ('RawKeyPress', 'RawKeyRelease', 'RawButtonPress', 'RawButtonRelease'):
            out.write(f"{datetime.datetime.utcnow().strftime('%H:%M:%S.%f')[:-3]} {ev} {line.split()[1]}\n"); out.flush()
