# In the VM: print every change of connector status/enabled (enabled = the connector has an
# encoder, i.e. the compositor's modeset drove it) for argv[1] seconds, 10 ms apart.
import datetime, glob, sys, time
dur = float(sys.argv[1])
dirs = sorted(p.rsplit('/', 1)[0] for p in glob.glob('/sys/class/drm/card*-*/status'))
def read():
    st = []
    for d in dirs:
        try:
            st.append('%s=%s/%s' % (d.rsplit('/', 1)[1], open(d + '/status').read().strip(),
                                     open(d + '/enabled').read().strip()))
        except OSError:
            st.append('%s=?' % d)
    return ' '.join(st)
prev = None
t0 = time.time()
while time.time() - t0 < dur:
    cur = read()
    if cur != prev:
        print(datetime.datetime.now().strftime('%H:%M:%S.%f')[:-3], cur, flush=True)
        prev = cur
    time.sleep(0.01)
