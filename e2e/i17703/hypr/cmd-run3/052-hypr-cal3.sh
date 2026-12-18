source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
# Calibration 3: expand the toolbar, open the Display menu (-37,+54 from the window's top centre).
RD=/opt/rd-pr/usr/share/rustdesk/rustdesk
TRACE=/tmp/e2e/trace-cal3.log
vm "rm -rf /home/alice/.config/rustdesk; rm -f $TRACE /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null $TRACE"
hy e2e-launch $RD $TRACE --connect 10.0.2.2:21118 --password @PW@
sleep 25
P=$(vm cat /tmp/e2e/rd.pid)
park; sleep 2
read x y w h < <(hgeo $P 'Remote Desktop')
cx=$((x + w / 2))
click $((cx + 20)) $((y + 42)); sleep 2
click $((cx - 37)) $((y + 54)); sleep 2; qshot cal3-display-menu
vm "kill -TERM -- -$P; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
true
