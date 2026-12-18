# Sourced by cmd/*.sh after lib.sh: the window tests, run against one variant.

# main_test <variant> <scenario>: fresh config, launch the main window, three
# clicks on the maximize/restore button, one double-click on the title bar,
# then a second launch that restores the saved frame.
main_test() {
  local V=$1 S=$2 RD=/opt/rd-$1/usr/share/rustdesk/rustdesk P x y w h i run
  TRACE=/tmp/e2e/trace-$S-$V-main.log
  vm "rm -rf /home/alice/.config/rustdesk /home/alice/.local/share/logs/RustDesk; rm -f $TRACE /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null $TRACE"
  for run in 1 2; do
    mark "$S $V main launch$run"
    hy e2e-launch $RD $TRACE
    sleep 15
    P=$(vm cat /tmp/e2e/rd.pid)
    park; sleep 1
    read x y w h < <(hgeo $P)
    echo "launch$run: $(hwin $P)"
    shot $S-$V-main-l$run $x $y $w $h
    if [ $run = 1 ]; then
      for i in 1 2 3; do
        read x y w h < <(hgeo $P)
        mark "$S $V main click$i at $((x + w - 41)),$((y + 14))"
        click $((x + w - 41)) $((y + 14)); sleep 0.3; park; sleep 2
        read x y w h < <(hgeo $P)
        echo "after click$i: $(hwin $P)"
        shot $S-$V-main-c$i $x $y $w $h
      done
      read x y w h < <(hgeo $P)
      mark "$S $V main double-click at $((x + w / 2)),$((y + 14))"
      dclick $((x + w / 2)) $((y + 14)); sleep 0.3; park; sleep 2
      read x y w h < <(hgeo $P)
      echo "after double-click: $(hwin $P)"
      shot $S-$V-main-d1 $x $y $w $h
    fi
    read x y w h < <(hgeo $P)
    mark "$S $V main close$run at $((x + w - 14)),$((y + 14))"
    click $((x + w - 14)) $((y + 14)); sleep 0.3; park; sleep 3
    vm "grep -h 'frame' /home/alice/.config/rustdesk/RustDesk_local.toml"
    mark "$S $V main kill$run"
    vm "kill -TERM -- -$P; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
    sleep 2
  done
  vm "grep -h 'Saving frame\|restore lpos' $TRACE | tail -4"
  vmcp root@127.0.0.1:$TRACE $OUTD/ >/dev/null
  python3 -I $E/analyze.py $OUTD/$(basename $TRACE) > $OUTD/analysis-$S-$V-main.txt
  gzip -f $OUTD/$(basename $TRACE)
  cat $OUTD/analysis-$S-$V-main.txt
}

# sub_test <variant> <scenario> <flag> <title regex>: a sub window to the peer
# (fresh config), three clicks on its maximize/restore button, then a second
# launch that restores the saved frame.
sub_test() {
  local V=$1 S=$2 FLAG=$3 T=$4 RD=/opt/rd-$1/usr/share/rustdesk/rustdesk P x y w h i run n=${3#--}
  TRACE=/tmp/e2e/trace-$S-$V-$n.log
  vm "rm -rf /home/alice/.config/rustdesk /home/alice/.local/share/logs/RustDesk; rm -f $TRACE /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null $TRACE"
  for run in 1 2; do
    mark "$S $V $n launch$run"
    hy e2e-launch $RD $TRACE $FLAG 10.0.2.2:21118 --password @PW@
    sleep 20
    P=$(vm cat /tmp/e2e/rd.pid)
    park; sleep 1
    echo "launch$run windows: $(hwin $P)"
    read x y w h < <(hgeo $P "$T")
    shot $S-$V-$n-l$run $x $y $w $h
    if [ $run = 1 ]; then
      for i in 1 2 3; do
        read x y w h < <(hgeo $P "$T")
        mark "$S $V $n click$i at $((x + w - 41)),$((y + 14))"
        click $((x + w - 41)) $((y + 14)); sleep 0.3; park; sleep 2
        read x y w h < <(hgeo $P "$T")
        echo "after click$i: $(hwin $P)"
        shot $S-$V-$n-c$i $x $y $w $h
      done
    fi
    read x y w h < <(hgeo $P "$T")
    mark "$S $V $n close$run at $((x + w - 14)),$((y + 14))"
    click $((x + w - 14)) $((y + 14)); sleep 0.3; park; sleep 3
    vm "grep -h 'frame' /home/alice/.config/rustdesk/RustDesk_local.toml"
    mark "$S $V $n kill$run"
    vm "kill -TERM -- -$P; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
    sleep 2
  done
  vmcp root@127.0.0.1:$TRACE $OUTD/ >/dev/null
  redact $OUTD/$(basename $TRACE)
  python3 -I $E/analyze.py $OUTD/$(basename $TRACE) > $OUTD/analysis-$S-$V-$n.txt
  gzip -f $OUTD/$(basename $TRACE)
  cat $OUTD/analysis-$S-$V-$n.txt
}

# x11_test <variant>: the main window on Xvfb :5 under openbox (both started by
# cmd/090), fresh config, three button clicks and a second launch. State from
# _NET_WM_STATE, pointer from xdotool.
X5='sudo -u alice env DISPLAY=:5 XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus'
x11_test() {
  local V=$1 RD=/opt/rd-$1/usr/share/rustdesk/rustdesk P WID X Y WIDTH HEIGHT i run
  local L=/tmp/e2e/x11-$V.log
  vm "rm -rf /home/alice/.config/rustdesk; rm -f $L /tmp/e2e/rd.pid"
  for run in 1 2; do
    vm "$X5 setsid -f bash -c 'echo \$\$ > /tmp/e2e/rd.pid; exec env GDK_BACKEND=x11 $RD' >> $L 2>&1 < /dev/null"
    sleep 15
    P=$(vm cat /tmp/e2e/rd.pid)
    WID=$(vm "$X5 xdotool search --onlyvisible --pid $P" | tail -1)
    for i in 0 1 2 3; do
      if [ $i -gt 0 ]; then
        [ $run = 2 ] && break
        eval "$(vm "$X5 xdotool getwindowgeometry --shell $WID" | grep -E '^(X|Y|WIDTH|HEIGHT)=')"
        vm "$X5 xdotool mousemove $((X + WIDTH - 41)) $((Y + 14)) click 1 sleep 0.3 mousemove 5 995"
        sleep 2
      fi
      eval "$(vm "$X5 xdotool getwindowgeometry --shell $WID" | grep -E '^(X|Y|WIDTH|HEIGHT)=')"
      echo "x11 $V run$run step$i: geometry ${X},${Y} ${WIDTH}x${HEIGHT}; $(vm "$X5 xprop -id $WID _NET_WM_STATE")"
      vm "$X5 import -window root /tmp/e2e/x11.png" && vmcp root@127.0.0.1:/tmp/e2e/x11.png $OUTD/shots/x11-$V-r$run-s$i.png >/dev/null
      convert $OUTD/shots/x11-$V-r$run-s$i.png -crop 186x44+$((X + WIDTH - 180))+$(( Y > 6 ? Y - 6 : 0 )) +repage -scale 300% $OUTD/shots/x11-$V-r$run-s$i-corner.png
    done
    eval "$(vm "$X5 xdotool getwindowgeometry --shell $WID" | grep -E '^(X|Y|WIDTH|HEIGHT)=')"
    vm "$X5 xdotool mousemove $((X + WIDTH - 14)) $((Y + 14)) click 1 sleep 0.3 mousemove 5 995"; sleep 3
    vm "grep -h 'frame' /home/alice/.config/rustdesk/RustDesk_local.toml"
    vm "kill -TERM -- -$P; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
    sleep 2
  done
}
