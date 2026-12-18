# Sourced by every cmd/*.sh. Throwaway credentials only: logs and the -out branch are public.
W=$HOME/w
E=$W/src/e2e/i17703
F=$E/hypr
OUTD=$W/out
OSPW=e2epass1
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -i $W/vmkey"
vm() { ssh $SSHO -p 2222 root@127.0.0.1 "$@"; }
vmcp() { scp $SSHO -P 2222 "$@"; }
mon() { echo "$*" | socat - UNIX-CONNECT:$W/mon.sock >/dev/null; }
wait_ssh() { for i in $(seq 1 120); do vm true 2>/dev/null && return 0; sleep 5; done; echo "ssh timeout"; return 1; }
# Run a command as alice inside her Wayland session.
HY='H=$(ls /run/user/1000/hypr/ 2>/dev/null | head -1); sudo -u alice env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE=$H DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus'
hy() { vm "$HY $*"; }
redact() { # $@ = files under $W/out
  [ -s $W/rdpw ] || return 0
  local pw; pw=$(cat $W/rdpw)
  for f in "$@"; do [ -f "$f" ] && sed -i "s/$pw/REDACTED/g" "$f"; done
  if grep -rqF "$pw" $W/out; then echo "password in out, wiping"; rm -rf $W/out/*; fi
}

# Pointer: QEMU usb-tablet through QMP, absolute output pixels (one 1600x1000 output).
SW=1600 SH=1000
qmp() { printf '{"execute":"qmp_capabilities"}\n%s\n' "$1" | socat - UNIX-CONNECT:$W/qmp.sock >/dev/null; }
ptr() { # x y
  local ax=$(( $1 * 32767 / (SW - 1) )) ay=$(( $2 * 32767 / (SH - 1) ))
  qmp "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"abs\",\"data\":{\"axis\":\"x\",\"value\":$ax}},{\"type\":\"abs\",\"data\":{\"axis\":\"y\",\"value\":$ay}}]}}"
}
btn() { # down|up
  local d=false; [ "$1" = down ] && d=true
  qmp "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"btn\",\"data\":{\"down\":$d,\"button\":\"left\"}}]}}"
}
click() { ptr "$1" "$2"; sleep 0.4; btn down; sleep 0.08; btn up; }
dclick() { ptr "$1" "$2"; sleep 0.4; btn down; sleep 0.06; btn up; sleep 0.12; btn down; sleep 0.06; btn up; }
park() { ptr 5 $((SH - 5)); }   # pointer off the title bar, so no hover highlight in the shots

# Hyprland view of the window(s) of a pid.
hwin() { hy hyprctl clients -j | jq -c --argjson p "$1" '[.[] | select(.pid == $p) | {title, at, size, floating, fullscreen, fullscreenClient, workspace: .workspace.name}]'; }
# Geometry "x y w h" of the window of pid $1 whose title matches $2 (default: any).
hgeo() { hy hyprctl clients -j | jq -r --argjson p "$1" --arg t "${2:-}" '[.[] | select(.pid == $p and (.title | test($t)))][0] | "\(.at[0]) \(.at[1]) \(.size[0]) \(.size[1])"'; }

# Full screenshot plus a crop of the top-right corner of the given geometry.
shot() { # name x y w h
  local n=$1 x=$2 y=$3 w=$4 h=$5
  hy grim /tmp/e2e/$n.png && vmcp root@127.0.0.1:/tmp/e2e/$n.png $OUTD/shots/ >/dev/null
  local cx=$(( x + w - 180 )) cy=$(( y > 6 ? y - 6 : 0 ))
  convert $OUTD/shots/$n.png -crop 186x44+${cx}+${cy} +repage -scale 300% $OUTD/shots/$n-corner.png
}
mark() { vm "echo 'E2E-MARK $*' >> $TRACE"; echo "== $*"; }

# --- Run 3 (GNOME, sway, Adjust Window) ---
# Any Wayland session but Hyprland: alice's env with the first Wayland socket and sway's IPC socket if any.
DS='sudo -u alice env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=$(cd /run/user/1000 && ls -d wayland-[0-9] | head -1) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus SWAYSOCK=$(ls /run/user/1000/sway-ipc.*.sock 2>/dev/null | head -1)'
ds() { vm "$DS $*"; }
# QEMU screendump of the whole output (works for every compositor), plus a title-bar corner crop.
qshot() { # name [x y w h]
  local n=$1
  mon "screendump $W/q.ppm"; sleep 1; convert $W/q.ppm $OUTD/shots/$n.png
  [ $# -ge 5 ] && convert $OUTD/shots/$n.png -crop 186x44+$(( $2 + $4 - 180 ))+$(( $3 > 6 ? $3 - 6 : 0 )) +repage -scale 300% $OUTD/shots/$n-corner.png
  true
}
