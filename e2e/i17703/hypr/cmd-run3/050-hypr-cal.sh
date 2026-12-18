source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
# Calibrate the remote toolbar: where its handle, the Display menu and "Adjust Window" are.
RD=/opt/rd-pr/usr/share/rustdesk/rustdesk
TRACE=/tmp/e2e/trace-cal.log
vm "rm -rf /home/alice/.config/rustdesk; rm -f $TRACE /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null $TRACE"
hy e2e-launch $RD $TRACE --connect 10.0.2.2:21118 --password @PW@
sleep 25
P=$(vm cat /tmp/e2e/rd.pid)
park; sleep 2
read x y w h < <(hgeo $P 'Remote Desktop')
echo "cal geometry: $x $y $w $h ($(hwin $P))"
qshot cal-0
ptr $((x + w / 2)) $((y + 45)); sleep 2; qshot cal-1-hover
click $((x + w / 2)) $((y + 45)); sleep 2; qshot cal-2-click
ptr $((x + w / 2)) $((y + 60)); sleep 2; qshot cal-3-hover60
vm "kill -TERM -- -$P; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
true
