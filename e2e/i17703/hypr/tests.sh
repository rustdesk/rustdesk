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

# --- KDE Plasma (KWin) session, after cmd/100 ---
# KWin picks the first free socket name (wayland-1 here); expanded in the VM.
KD='sudo -u alice env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=$(cd /run/user/1000 && ls -d wayland-[0-9] | head -1) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus'
kd() { vm "$KD $*"; }
# "x y w h maxH maxV" of the first window whose caption matches $1 (KWin window runner + getWindowInfo).
kgeo() {
  local id
  for id in $(kd busctl --user --json=short call org.kde.KWin /WindowsRunner org.kde.krunner1 Match s RustDesk | jq -r '.data[0][][0]' | sed 's/^[0-9]*_//' | sort -u); do
    kd busctl --user --json=short call org.kde.KWin /KWin org.kde.KWin getWindowInfo s "'$id'" | jq -r --arg t "$1" '.data[0] | select(.caption.data | test($t)) | "\(.x.data|floor) \(.y.data|floor) \(.width.data|floor) \(.height.data|floor) \(.maximizeHorizontal.data) \(.maximizeVertical.data)"'
  done | head -1
}
kshot() { # name x y w h
  local n=$1 x=$2 y=$3 w=$4 h=$5
  mon "screendump $W/k.ppm"; sleep 1; convert $W/k.ppm $OUTD/shots/$n.png
  convert $OUTD/shots/$n.png -crop 186x44+$(( x + w - 180 ))+$(( y > 6 ? y - 6 : 0 )) +repage -scale 300% $OUTD/shots/$n-corner.png
}
# kde_test <variant> <name> <title regex> [args...]: like main_test/sub_test on KWin.
kde_test() {
  local V=$1 n=$2 T=$3 RD=/opt/rd-$1/usr/share/rustdesk/rustdesk P x y w h mh mv i run
  shift 3
  TRACE=/tmp/e2e/trace-kde-$V-$n.log
  vm "rm -rf /home/alice/.config/rustdesk; rm -f $TRACE /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null $TRACE"
  for run in 1 2; do
    mark "kde $V $n launch$run"
    kd e2e-launch $RD $TRACE "$@"
    sleep 20
    P=$(vm cat /tmp/e2e/rd.pid)
    park; sleep 1
    read x y w h mh mv < <(kgeo "$T")
    echo "kde $V $n launch$run: $x,$y ${w}x$h maximized=$mh/$mv"
    kshot kde2-$V-$n-l$run $x $y $w $h
    if [ $run = 1 ]; then
      for i in 1 2 3; do
        mark "kde $V $n click$i at $((x + w - 41)),$((y + 14))"
        click $((x + w - 41)) $((y + 14)); sleep 0.3; park; sleep 2
        read x y w h mh mv < <(kgeo "$T")
        echo "kde $V $n after click$i: $x,$y ${w}x$h maximized=$mh/$mv"
        kshot kde2-$V-$n-c$i $x $y $w $h
      done
      mark "kde $V $n double-click at $((x + w / 2)),$((y + 14))"
      dclick $((x + w / 2)) $((y + 14)); sleep 0.3; park; sleep 2
      read x y w h mh mv < <(kgeo "$T")
      echo "kde $V $n after double-click: $x,$y ${w}x$h maximized=$mh/$mv"
      kshot kde2-$V-$n-d1 $x $y $w $h
    fi
    mark "kde $V $n close$run"
    click $((x + w - 14)) $((y + 14)); sleep 0.3; park; sleep 3
    vm "grep -h 'frame' /home/alice/.config/rustdesk/RustDesk_local.toml"
    vm "kill -TERM -- -$P 2>/dev/null; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
    sleep 2
  done
  vmcp root@127.0.0.1:$TRACE $OUTD/ >/dev/null
  redact $OUTD/$(basename $TRACE)
  python3 -I $E/analyze.py $OUTD/$(basename $TRACE) > $OUTD/analysis-kde-$V-$n.txt
  gzip -f $OUTD/$(basename $TRACE)
  grep -v configure $OUTD/analysis-kde-$V-$n.txt
}

# kde_rule_test <variant>: a KWin rule maximizes RustDesk's main window initially.
# Run 1 has no saved frame; if the window opened maximized the button restores it,
# and the close button saves the frame. Run 2 starts from that restored frame.
kde_rule_test() {
  local V=$1 RD=/opt/rd-$1/usr/share/rustdesk/rustdesk P x y w h mh mv run
  TRACE=/tmp/e2e/trace-kderule-$V-main.log
  vm "rm -rf /home/alice/.config/rustdesk; rm -f $TRACE /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null $TRACE"
  for run in 1 2; do
    mark "kderule $V main launch$run"
    kd e2e-launch $RD $TRACE
    sleep 20
    P=$(vm cat /tmp/e2e/rd.pid)
    park; sleep 1
    read x y w h mh mv < <(kgeo '^RustDesk$')
    echo "kderule $V launch$run: $x,$y ${w}x$h maximized=$mh/$mv"
    kshot kderule-$V-l$run $x $y $w $h
    if [ $run = 1 ] && { [ "$mh" = true ] || [ "$mh" = 1 ]; }; then
      mark "kderule $V main restore click at $((x + w - 41)),$((y + 14))"
      click $((x + w - 41)) $((y + 14)); sleep 0.3; park; sleep 2
      read x y w h mh mv < <(kgeo '^RustDesk$')
      echo "kderule $V after restore click: $x,$y ${w}x$h maximized=$mh/$mv"
      kshot kderule-$V-c1 $x $y $w $h
    fi
    mark "kderule $V main close$run"
    click $((x + w - 14)) $((y + 14)); sleep 0.3; park; sleep 3
    vm "grep -h 'wm_Main' /home/alice/.config/rustdesk/RustDesk_local.toml"
    vm "kill -TERM -- -$P 2>/dev/null; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
    sleep 2
  done
  vmcp root@127.0.0.1:$TRACE $OUTD/ >/dev/null
  redact $OUTD/$(basename $TRACE)
  python3 -I $E/analyze.py $OUTD/$(basename $TRACE) > $OUTD/analysis-kderule-$V-main.txt
  gzip -f $OUTD/$(basename $TRACE)
  grep -v configure $OUTD/analysis-kderule-$V-main.txt
}
