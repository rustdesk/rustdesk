# Run 3, sourced after lib.sh and tests.sh: generic window tests for sway and GNOME, and
# Display menu > Adjust Window in a remote session on every desktop.

# dgeo <desk> <pid> <title regex>: "x y w h state" of the first matching window.
dgeo() {
  local D=$1 P=$2 T=$3 x y w h mh mv
  case $D in
    hypr) hy hyprctl clients -j | jq -r --argjson p "$P" --arg t "$T" '[.[] | select(.pid == $p and (.title | test($t)))][0] | "\(.at[0]) \(.at[1]) \(.size[0]) \(.size[1]) maxmode=\(.fullscreen)"' ;;
    kde) read x y w h mh mv < <(kgeo "$T"); echo "$x $y $w $h max=$mh/$mv" ;;
    sway) ds swaymsg -t get_tree | jq -r --argjson p "$P" --arg t "$T" '[recurse(.nodes[]?, .floating_nodes[]?) | select(.pid? == $p and ((.name // "") | test($t)))][0] | "\(.rect.x) \(.rect.y) \(.rect.width) \(.rect.height) \(.type)"' ;;
    gnome) ds e2e-gwin "$P" | jq -r --arg t "$T" '[.[] | select(.t | test($t))][0] | "\(.x) \(.y) \(.w) \(.h) max=\(.m)"' ;;
  esac
}
drun() { local D=$1; shift; case $D in hypr) hy "$@" ;; kde) kd "$@" ;; *) ds "$@" ;; esac; }
analyze() { # <name>: copy $TRACE out, redact, summarize the xdg_toplevel requests
  vmcp root@127.0.0.1:$TRACE $OUTD/ >/dev/null
  redact $OUTD/$(basename $TRACE)
  python3 -I $E/analyze.py $OUTD/$(basename $TRACE) > $OUTD/analysis-$1.txt
  gzip -f $OUTD/$(basename $TRACE)
  grep -v configure $OUTD/analysis-$1.txt
}
# /tmp is a tmpfs: every session switch (reboot) loses /tmp/e2e and the peer password file.
tmp_e2e() {
  vm "install -d -o alice -g alice -m 700 /tmp/e2e; test -s /tmp/e2e/pw" && return 0
  vmcp $W/rdpw root@127.0.0.1:/tmp/e2e/pw >/dev/null; vm 'chown alice:alice /tmp/e2e/pw; chmod 600 /tmp/e2e/pw'
}
fresh() { tmp_e2e; vm "rm -rf /home/alice/.config/rustdesk; rm -f $TRACE /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null $TRACE"; }
stop_rd() { vm "kill -TERM -- -$1 2>/dev/null; sleep 3; kill -KILL -- -$1 2>/dev/null; true"; sleep 2; }

# GNOME asks "Allow inhibiting shortcuts" when a remote-session window first takes focus, and the
# modal dialog eats every click. Answer it with Return (its default button, Allow), as a user would.
gnome_allow() {
  local i
  for i in 1 2 3; do
    [ "$(vm "$DS e2e-gwin -e 'Main.modalCount'")" = 0 ] && return 0
    echo "gnome: modal dialog open, pressing Return"
    mon "sendkey ret"; sleep 1.5
  done
}

# wtest <desk> <variant> <name> <title regex> [args...]: fresh config, launch, three clicks on the
# maximize/restore button, one title-bar double-click, close, then a second launch.
wtest() {
  local D=$1 V=$2 n=$3 T=$4 RD=/opt/rd-$2/usr/share/rustdesk/rustdesk P x y w h st i run
  shift 4
  TRACE=/tmp/e2e/trace-$D-$V-$n.log; fresh
  for run in 1 2; do
    mark "$D $V $n launch$run"
    drun $D e2e-launch $RD $TRACE "$@"
    sleep 20
    P=$(vm cat /tmp/e2e/rd.pid)
    park; sleep 1
    [ $D = gnome ] && gnome_allow
    read x y w h st < <(dgeo $D $P "$T")
    echo "$D $V $n launch$run: $x,$y ${w}x$h $st"
    qshot $D-$V-$n-l$run $x $y $w $h
    if [ $run = 1 ]; then
      for i in 1 2 3; do
        mark "$D $V $n click$i at $((x + w - 41)),$((y + 14))"
        click $((x + w - 41)) $((y + 14)); sleep 0.3; park; sleep 2
        read x y w h st < <(dgeo $D $P "$T")
        echo "$D $V $n after click$i: $x,$y ${w}x$h $st"
        qshot $D-$V-$n-c$i $x $y $w $h
      done
      mark "$D $V $n double-click at $((x + w / 2)),$((y + 14))"
      dclick $((x + w / 2)) $((y + 14)); sleep 0.3; park; sleep 2
      read x y w h st < <(dgeo $D $P "$T")
      echo "$D $V $n after double-click: $x,$y ${w}x$h $st"
      qshot $D-$V-$n-d1 $x $y $w $h
    fi
    mark "$D $V $n close$run"
    click $((x + w - 14)) $((y + 14)); sleep 0.3; park; sleep 3
    vm "grep -h 'frame' /home/alice/.config/rustdesk/RustDesk_local.toml"
    stop_rd $P
  done
  analyze $D-$V-$n
}

# Toolbar offsets "dx dy" from the remote window's top centre (from cmd/050 calibration).
# TB_HANDLE is clicked first when set (expands a collapsed toolbar).
TB_HANDLE=${TB_HANDLE-20 42}
TB_DISPLAY=${TB_DISPLAY:--37 54}
TB_ADJUST=${TB_ADJUST:-10 85}

# adj_test <desk> <variant> [maximize-first 1|0]: a remote session, optionally maximized with the
# title-bar button, then Display menu > Adjust Window.
adj_test() {
  local D=$1 V=$2 M=${3:-1} T='Remote Desktop' RD=/opt/rd-$2/usr/share/rustdesk/rustdesk P x y w h st cx
  TRACE=/tmp/e2e/trace-$D-$V-adj.log; fresh
  mark "$D $V adj launch"
  drun $D e2e-launch $RD $TRACE --connect 10.0.2.2:21118 --password @PW@
  sleep 25
  P=$(vm cat /tmp/e2e/rd.pid)
  park; sleep 1
  [ $D = gnome ] && gnome_allow
  read x y w h st < <(dgeo $D $P "$T")
  echo "$D $V adj launch: $x,$y ${w}x$h $st"
  qshot $D-$V-adj-l1 $x $y $w $h
  if [ $M = 1 ]; then
    mark "$D $V adj maximize"
    click $((x + w - 41)) $((y + 14)); sleep 0.3; park; sleep 2
    read x y w h st < <(dgeo $D $P "$T")
    echo "$D $V adj after maximize: $x,$y ${w}x$h $st"
    qshot $D-$V-adj-m1 $x $y $w $h
  fi
  cx=$((x + w / 2))
  mark "$D $V adj display menu"
  if [ -n "$TB_HANDLE" ]; then click $((cx + ${TB_HANDLE% *})) $((y + ${TB_HANDLE#* })); sleep 1.5; fi
  click $((cx + ${TB_DISPLAY% *})) $((y + ${TB_DISPLAY#* })); sleep 1.5
  qshot $D-$V-adj-menu
  mark "$D $V adj Adjust Window"
  click $((cx + ${TB_ADJUST% *})) $((y + ${TB_ADJUST#* })); sleep 0.3; park; sleep 3
  read x y w h st < <(dgeo $D $P "$T")
  echo "$D $V adj after Adjust Window: $x,$y ${w}x$h $st"
  qshot $D-$V-adj-a1 $x $y $w $h
  stop_rd $P
  analyze $D-$V-adj
}

# x11_adj_test <variant>: the same on Xvfb :5 + openbox (started by the caller), via xdotool.
xclick() { vm "$X5 xdotool mousemove $1 $2 click 1 sleep 0.3 mousemove 5 995"; }
x11_adj_test() {
  local V=$1 RD=/opt/rd-$1/usr/share/rustdesk/rustdesk P WID X Y WIDTH HEIGHT cx L=/tmp/e2e/x11adj-$1.log s
  tmp_e2e
  vm "rm -rf /home/alice/.config/rustdesk; rm -f $L /tmp/e2e/rd.pid"
  vm "$X5 setsid -f bash -c 'echo \$\$ > /tmp/e2e/rd.pid; exec env GDK_BACKEND=x11 $RD --connect 10.0.2.2:21118 --password \$(cat /tmp/e2e/pw)' >> $L 2>&1 < /dev/null"
  sleep 25
  P=$(vm cat /tmp/e2e/rd.pid)
  WID=$(vm "$X5 xdotool search --onlyvisible --name 'Remote Desktop'" | tail -1)
  for s in l1 m1 menu a1; do
    case $s in
      m1) xclick $((X + WIDTH - 41)) $((Y + 14)); sleep 2 ;;
      menu) cx=$((X + WIDTH / 2))
            if [ -n "$TB_HANDLE" ]; then xclick $((cx + ${TB_HANDLE% *})) $((Y + ${TB_HANDLE#* })); sleep 1.5; fi
            vm "$X5 xdotool mousemove $((cx + ${TB_DISPLAY% *})) $((Y + ${TB_DISPLAY#* })) click 1"; sleep 1.5 ;;
      a1) xclick $((cx + ${TB_ADJUST% *})) $((Y + ${TB_ADJUST#* })); sleep 3 ;;
    esac
    eval "$(vm "$X5 xdotool getwindowgeometry --shell $WID" | grep -E '^(X|Y|WIDTH|HEIGHT)=')"
    echo "x11 $V adj $s: geometry ${X},${Y} ${WIDTH}x${HEIGHT}; $(vm "$X5 xprop -id $WID _NET_WM_STATE")"
    vm "$X5 import -window root /tmp/e2e/x11.png" && vmcp root@127.0.0.1:/tmp/e2e/x11.png $OUTD/shots/x11-$V-adj-$s.png >/dev/null
    convert $OUTD/shots/x11-$V-adj-$s.png -crop 186x44+$((X + WIDTH - 180))+$(( Y > 6 ? Y - 6 : 0 )) +repage -scale 300% $OUTD/shots/x11-$V-adj-$s-corner.png
  done
  stop_rd $P
}

# gauto_test <variant>: GNOME auto-maximize on a small screen (the caller switched to 800x600).
# Run 1 has no saved frame; run 2 starts from a seeded restored frame of 640x400.
gauto_test() {
  local V=$1 RD=/opt/rd-$1/usr/share/rustdesk/rustdesk P x y w h st run
  TRACE=/tmp/e2e/trace-gauto-$V-main.log; fresh
  for run in 1 2; do
    if [ $run = 2 ]; then
      vm "install -d -o alice -g alice /home/alice/.config/rustdesk; printf '%s\n' '[ui_flutter]' 'wm_Main = '\''{\"width\":640.0,\"height\":400.0,\"offsetWidth\":60.0,\"offsetHeight\":80.0,\"isMaximized\":false,\"isFullscreen\":false}'\''' > /home/alice/.config/rustdesk/RustDesk_local.toml; chown alice:alice /home/alice/.config/rustdesk/RustDesk_local.toml"
    fi
    mark "gauto $V main launch$run"
    ds e2e-launch $RD $TRACE
    sleep 20
    P=$(vm cat /tmp/e2e/rd.pid)
    park; sleep 1
    read x y w h st < <(dgeo gnome $P '^RustDesk$')
    echo "gauto $V launch$run: $x,$y ${w}x$h $st"
    qshot gauto-$V-l$run $x $y $w $h
    stop_rd $P
    vm "rm -rf /home/alice/.config/rustdesk"
  done
  analyze gauto-$V-main
}

# envcheck <launch prefix function>: start the pr build once and print whether its
# environment has HYPRLAND_INSTANCE_SIGNATURE (1) or not (0).
envcheck() {
  tmp_e2e
  vm "rm -f /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null /tmp/e2e/envcheck.log"
  $1 e2e-launch /opt/rd-pr/usr/share/rustdesk/rustdesk /tmp/e2e/envcheck.log; sleep 10
  local P=$(vm cat /tmp/e2e/rd.pid)
  echo "envcheck $1: HYPRLAND_INSTANCE_SIGNATURE set=$(vm "tr '\0' '\n' < /proc/$P/environ | grep -c '^HYPRLAND_INSTANCE_SIGNATURE='")"
  vm "kill -TERM -- -$P; sleep 3; kill -KILL -- -$P 2>/dev/null; true"; sleep 2
}
kd() { vm "$KD $*"; }

# gauto_env <label> <VAR=value>: first run of the pr build on the 800x600 GNOME
# screen with one extra environment variable.
gauto_env() {
  local L=$1 RD=/opt/rd-pr/usr/share/rustdesk/rustdesk P x y w h st
  TRACE=/tmp/e2e/trace-gauto-$L-main.log; fresh
  mark "gauto $L main launch1"
  ds "$2" e2e-launch $RD $TRACE
  sleep 20
  P=$(vm cat /tmp/e2e/rd.pid)
  park; sleep 1
  read x y w h st < <(dgeo gnome $P '^RustDesk$')
  echo "gauto $L launch1: $x,$y ${w}x$h $st"
  qshot gauto-$L-l1 $x $y $w $h
  stop_rd $P
  vm "rm -rf /home/alice/.config/rustdesk"
  analyze gauto-$L-main
}
