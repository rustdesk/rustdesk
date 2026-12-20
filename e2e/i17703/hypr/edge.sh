# Sourced by cmd/*.sh after lib.sh: PR #17714 edge-resize check (throwaway, not for merge).
# RustDesk's own resize areas (DragToResizeArea, 5 px) on a floating Hyprland window:
# press a few px inside the left edge and the bottom-right corner, drag, release, and
# count the xdg_toplevel.resize requests the press sent (WAYLAND_DEBUG trace).
# Screenshots and traces go to $W/secret and leave the runner only sealed (seal below).

SEC=$W/secret
mkdir -p $SEC/shots

# QEMU screendump plus a crop of the title-bar buttons.
sshot() { # name x y w h
  local n=$1
  mon "screendump $W/q.ppm"; sleep 1; convert $W/q.ppm $SEC/shots/$n.png
  convert $SEC/shots/$n.png -crop 186x44+$(( $2 + $4 - 180 ))+$(( $3 > 6 ? $3 - 6 : 0 )) +repage -scale 300% $SEC/shots/$n-corner.png
}

reqs() { # first trace line; counts of resize and move requests from there on
  local r m
  r=$(vm "tail -n +$1 $TRACE | grep -cE -- '-> xdg_toplevel[@#][0-9]+[.]resize[(]' || true")
  m=$(vm "tail -n +$1 $TRACE | grep -cE -- '-> xdg_toplevel[@#][0-9]+[.]move[(]' || true")
  echo "resize requests $r, move requests $m"
  vm "tail -n +$1 $TRACE | grep -E -- '-> xdg_toplevel[@#][0-9]+[.](resize|move)[(]' | head -3 | sed -E 's/(wl_seat[@#][0-9]+), [0-9]+/\1, SERIAL/; s/^.*-> /    -> /'"
}

drag() { # label x0 y0 dx dy
  local L=$1 x0=$2 y0=$3 dx=$4 dy=$5 n0 i
  n0=$(vm "wc -l < $TRACE")
  mark "$L press $x0,$y0 drag $dx,$dy"
  ptr $x0 $y0; sleep 0.6; btn down; sleep 0.3
  for i in $(seq 1 10); do ptr $((x0 + dx * i / 10)) $((y0 + dy * i / 10)); sleep 0.05; done
  sleep 0.3; btn up; sleep 0.3; park; sleep 1.5
  echo "$L: $(reqs $((n0 + 1)))"
}

probe() { # label: left edge, then bottom-right corner, of the window of $P
  local L=$1 x y w h dx
  read x y w h < <(hgeo $P)
  echo "$L before: $(hwin $P)"
  sshot $L $x $y $w $h
  dx=-150; [ "$x" -lt 160 ] && dx=150
  drag "$L left-edge" $((x + 2)) $((y + h / 2)) $dx 0
  echo "$L after left-edge: $(hwin $P)"
  read x y w h < <(hgeo $P)
  drag "$L bottom-right" $((x + w - 3)) $((y + h - 3)) -150 -100
  echo "$L after bottom-right: $(hwin $P)"
  read x y w h < <(hgeo $P)
  sshot $L-after $x $y $w $h
}

# edge_test <variant>: fresh config, launch the main window, probe; then two clicks on
# the maximize/restore button, probing after each.
edge_test() {
  local V=$1 RD=/opt/rd-$1/usr/share/rustdesk/rustdesk x y w h i
  TRACE=/tmp/e2e/trace-edge-$V.log
  vm "rm -rf /home/alice/.config/rustdesk /home/alice/.local/share/logs/RustDesk; rm -f $TRACE /tmp/e2e/rd.pid; install -o alice -g alice -m 644 /dev/null $TRACE"
  mark "edge $V launch"
  hy e2e-launch $RD $TRACE
  sleep 15
  P=$(vm cat /tmp/e2e/rd.pid)
  park; sleep 1
  probe edge-$V-l0
  for i in 1 2; do
    read x y w h < <(hgeo $P)
    mark "edge $V click$i at $((x + w - 41)),$((y + 14))"
    click $((x + w - 41)) $((y + 14)); sleep 0.3; park; sleep 2
    echo "edge $V after click$i: $(hwin $P)"
    probe edge-$V-c$i
  done
  echo "edge $V whole run: $(reqs 1)"
  mark "edge $V kill"
  vm "kill -TERM -- -$P; sleep 3; kill -KILL -- -$P 2>/dev/null; true"
  sleep 2
  vmcp root@127.0.0.1:$TRACE $SEC/ >/dev/null
  python3 -I $E/analyze.py $SEC/$(basename $TRACE) > $OUTD/analysis-edge-$V.txt
  grep -v configure $OUTD/analysis-edge-$V.txt
}

# seal <name>: $W/secret as tar.gz, AES-256 with a random key, the key RSA-OAEP sealed
# to files/edge-pub.pem (private key stays on the maintainer's machine).
seal() {
  local k=$W/seal.k
  openssl rand -hex 32 > $k
  tar -C $SEC -czf $W/secret.tgz .
  openssl enc -aes-256-cbc -md sha256 -pbkdf2 -iter 100000 -salt -pass file:$k -in $W/secret.tgz -out $OUTD/$1.bin
  openssl pkeyutl -encrypt -pubin -inkey $F/files/edge-pub.pem -pkeyopt rsa_padding_mode:oaep -in $k -out $OUTD/$1.key
  rm -f $k $W/secret.tgz
  ls -l $OUTD/$1.bin $OUTD/$1.key
}
