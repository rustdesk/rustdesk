# Peer xterm program: logs every character the terminal receives, with UTC time.
import datetime, os, sys, tty
fd = sys.stdin.fileno(); tty.setcbreak(fd)
out = open('/work/typed.log', 'a', buffering=1)
while True:
    s = os.read(fd, 16).decode('utf-8', 'replace')
    t = datetime.datetime.now(datetime.timezone.utc).strftime('%H:%M:%S.%f')[:-3]
    out.write(f"{t} typed {s!r}\n"); sys.stdout.write(s if s.isprintable() else repr(s)); sys.stdout.flush()
