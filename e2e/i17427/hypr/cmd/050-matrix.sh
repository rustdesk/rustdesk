source $HOME/w/src/e2e/i17427/hypr/lib.sh
cd $W
mkdir -p $W/out/hypr
CTRL=$(vm cat /tmp/e2e/ctrl.pid)
hits() { vm 'if [ -f /tmp/e2e/binds.log ]; then wc -l < /tmp/e2e/binds.log; else echo 0; fi'; }
press_n() { # Super+W through the VM's own keyboard, n times; prints how many fired the bind
  local h0 k
  h0=$(hits)
  for k in $(seq 1 "$1"); do mon "sendkey meta_l-w"; sleep 0.7; done
  sleep 1
  echo $(( $(hits) - h0 ))
}
focus_pid() { hy "hyprctl dispatch 'hl.dsp.focus({ window = \"pid:$1\" })'" >/dev/null; sleep 1; }
active() { hy hyprctl activewindow -j | jq -r '"\(.pid) \(.title)"'; }
win_of() { hy hyprctl clients -j | jq -r --argjson p "$1" '[.[] | select(.pid == $p)] | map(.title) | join(";")'; }

R=$W/out/hypr/results.md
echo "Hyprland $(hy hyprctl version -j | jq -r .tag), keys sent with QEMU sendkey meta_l-w" > $R
for V in master-ci base pr; do
  RD=/opt/rd-$V/usr/share/rustdesk/rustdesk
  focus_pid $CTRL
  echo "control focused: $(active)"
  c0=$(press_n 3)
  {
    echo
    echo "### variant \`$V\` (control window: Super+W fired $c0/3)"
    echo
    echo "| window | focused window during the presses | inhibit_shortcuts requests | inhibitor active | Super+W fired the bind (of 3) | control window after (of 1) |"
    echo "|---|---|---|---|---|---|"
  } >> $R
  for c in remote:--connect file-transfer:--file-transfer port-forward:--port-forward view-camera:--view-camera terminal:--terminal; do
    name=${c%%:*} flag=${c#*:}
    T=/tmp/e2e/trace-$V-$name.log
    echo "== $V $name $(date -u +%T)"
    vm 'rm -f /tmp/e2e/rd.pid'
    hy e2e-launch $RD $flag $T
    sleep 18
    P=$(vm cat /tmp/e2e/rd.pid)
    echo "windows of $P: $(win_of $P)"
    focus_pid $CTRL; focus_pid $P
    a=$(active)
    n=$(press_n 3)
    hy grim /tmp/e2e/shot-$V-$name.png && vmcp root@127.0.0.1:/tmp/e2e/shot-$V-$name.png $W/out/hypr/ >/dev/null
    focus_pid $CTRL
    post=$(press_n 1)
    vm "kill -TERM -- -$P; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
    vmcp root@127.0.0.1:$T $W/out/hypr/ >/dev/null
    L=$W/out/hypr/$(basename $T)
    redact $L
    python3 -I $E/analyze.py $L > $W/out/hypr/analysis-$V-$name.txt
    inh=$(grep -c 'inhibit_shortcuts(' $L)
    act=$(grep -c 'zwp_keyboard_shortcuts_inhibitor_v1[#@][0-9]*\.active()' $L)
    echo "| $name | ${a#* } | $inh | $act | $n | $post |" >> $R
    gzip -f $L
    sleep 2
  done
done
vm 'cat /tmp/e2e/binds.log' > $W/out/hypr/binds.log
docker exec peer sh -c 'for f in /home/ubuntu/.local/share/logs/RustDesk/server/*.log; do echo "== $f"; cat "$f"; done' > $W/out/hypr/peer-logs.txt 2>&1
redact $W/out/hypr/peer-logs.txt
cat $R
