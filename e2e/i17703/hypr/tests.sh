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
