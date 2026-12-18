# Privacy mode scenarios on a real RustDesk session. Sourced after common.sh; $DE names the desktop.

# The local output. VKMS: the CRC must stay put for 2 s while a clock terminal ticks; KDE (virtio):
# QEMU's scanout must be black but for the cursor.
screen() {
  if [ "$DE" = kde ]; then
    mon "screendump /tmp/qshot.ppm" >/dev/null; sleep 0.5
    local m=$(convert /tmp/qshot.ppm -colorspace gray -format '%[fx:mean]' info:)
    convert /tmp/qshot.ppm -resize 50% "$W/out/screen-$1.png"
    awk -v m="$m" -v t="$1" 'BEGIN { printf "SCREEN %s %s mean=%s\n", t, (m < 0.003 ? "BLACK" : "SHOWN"), m }'
  else
    # Black: one CRC holds (nearly) every sample although the clock terminal redraws 3 times a second.
    local r=$(vm 'vkms-crc 2')
    local n=$(echo "$r" | sed -n 's/.*samples=\([0-9]*\).*/\1/p')
    local top=$(echo "$r" | sed -n 's/.*top= *\([0-9]*\) .*/\1/p')
    echo "SCREEN $1 $([ "${n:-0}" -gt 0 ] && [ $((${top:-0} * 10)) -ge $((n * 9)) ] && echo BLACK || echo SHOWN) $r"
  fi
}

# Controller session: rdctl reads commands from a FIFO; rc sends one and prints its output.
rc_start() {
  RCL=$W/out/rdctl-$1.log; RCN=0; RCP=0
  rm -f $W/rc.fifo; mkfifo $W/rc.fifo
  (cd $W/pb && RD_PW=$RDPW exec python3 -u rdctl.py 127.0.0.1 21118 $W/out/frames < $W/rc.fifo > $RCL 2>&1) &
  exec 3>$W/rc.fifo
}
rc() {
  RCN=$((RCN + 1)); echo "$*" >&3
  local hook=
  [ "$1" = login ] && { share_hook > $W/share.log 2>&1 & hook=$!; }
  local i; for i in $(seq 1 120); do grep -q "DONE $RCN " $RCL && break; sleep 0.5; done
  [ -n "$hook" ] && { wait $hook; cat $W/share.log; }
  tail -n +$((RCP + 1)) $RCL; RCP=$(wc -l < $RCL)
}
rc_end() { exec 3>&-; sleep 3; tail -n +$((RCP + 1)) $RCL; }

# Local input: events an ordinary evdev reader gets from QEMU's PS/2 keyboard and mouse.
ev_start() {
  vm 'systemctl stop evw 2>/dev/null; systemctl reset-failed evw 2>/dev/null; rm -f /tmp/ev.log; systemd-run -q --unit=evw -p StandardOutput=append:/tmp/ev.log python3 -u /usr/local/bin/evwatch.py'
  sleep 3
}
phys() { vm "grep '^EV' /tmp/ev.log | grep -vc \"'RustDesk UInput Keyboard'\\|'mouce-library-fake-mouse'\\|'Some Other Keyboard'\""; }
foreign() { vm "grep -c \"^EV 'Some Other Keyboard'\" /tmp/ev.log"; }
input() {
  local a=$(phys)
  mon "sendkey shift" >/dev/null; mon "mouse_move 12 12" >/dev/null; sleep 1.5
  echo "INPUT $1: $(( $(phys) - a )) physical events reached a reader"
}
foreign_input() {
  local a=$(foreign)
  vm 'uinput-type "Some Other Keyboard" "yy"'; sleep 1
  echo "INPUT $1: $(( $(foreign) - a )) events of a foreign uinput keyboard reached a reader"
}

# Hands the portal its answer after a login (KDE shows a screen picker); a no-op elsewhere.
share_hook() { :; }

session_id() { vm "loginctl list-sessions --no-legend | awk '\$3 == \"alice\" && \$0 ~ /seat0/ {print \$1; exit}'"; }

# 1-3: on and off in one session; the remote keeps seeing the desktop, the local screen and input do not.
basic() {
  ev_start
  echo "### base"; screen base; input base
  rc_start basic
  rc login; rc shot base
  echo "### on"; rc on; sleep 1
  screen on; rc shot on; input on; foreign_input on
  echo "### off"; rc off; sleep 1
  screen off; rc shot off; input off
  rc_end
  rdlogs
}

# 4: --server killed while on: the service releases input, the restarted --server repairs the outputs.
killed() {
  ev_start
  rc_start killed
  rc login; rc on; sleep 1; screen killed-on; input killed-on
  vm 'pkill -9 -f "[r]ustdesk --server"; date +%T.%N'
  rc pump 2
  sleep 2; input killed-2s
  for i in 1 2 3 4 5 6; do sleep 3; screen killed-$((i * 3 + 2))s | tee /tmp/s.txt; grep -q SHOWN /tmp/s.txt && break; done
  rc_end
  vm 'pgrep -a -f "[r]ustdesk --server"'
  rdlogs "Privacy mode|stale|repair" 15
}

# 5: lock after session end: the session must report the lock before the desktop shows again.
lock_first() {
  local sid=$(session_id); echo "session $sid"
  vm "loginctl unlock-session $sid"; sleep 2
  rc_start lock
  rc login lock; rc on; sleep 2; screen lock-on
  if [ "$DE" = kde ]; then
    (for i in $(seq 1 40); do
      mon "screendump /tmp/lq.ppm" >/dev/null
      echo "$(date +%s.%N) $(convert /tmp/lq.ppm -colorspace gray -format '%[fx:mean]' info:) $(vm "loginctl show-session $sid -p LockedHint --value")"
    done > $W/out/lock-kde.txt) &
    local poll=$!
    sleep 1; rc close; wait $poll
    awk '{ shown = ($2 >= 0.003); printf "%s mean=%s locked=%s%s\n", $1, $2, $3, (shown && !seen++ ? "  <- first SHOWN" : "") }' $W/out/lock-kde.txt | head -40
  else
    vm "systemctl stop lockw 2>/dev/null; systemctl reset-failed lockw 2>/dev/null; rm -f /tmp/lock.log; systemd-run -q --unit=lockw -p StandardOutput=append:/tmp/lock.log python3 -u /usr/local/bin/lockwatch.py $sid 12"
    sleep 1; rc close; sleep 12
    vm 'cat /tmp/lock.log'
  fi
  rc_end
  screen lock-after
  vm "loginctl show-session $sid -p LockedHint"
  rdlogs "Privacy mode|lock" 10
  vm "loginctl unlock-session $sid"
}

# 6: which devices the grab takes: a power button array stays with logind, a hotkey device with a
# power key is grabbed with it.
filter() {
  vmcp $F/uinput-keys.py $F/grab-probe.py root@127.0.0.1:/usr/local/bin/; vm 'chmod 755 /usr/local/bin/uinput-keys.py /usr/local/bin/grab-probe.py'
  vm 'systemctl stop ukeys 2>/dev/null; systemctl reset-failed ukeys 2>/dev/null; systemd-run -q --unit=ukeys -p StandardOutput=append:/tmp/ukeys.log python3 -u /usr/local/bin/uinput-keys.py 60'
  sleep 2
  echo "### before"; vm 'grab-probe.py "E2E Power Array" "E2E Hotkeys"'
  rc_start filter
  rc login; rc on; sleep 2
  echo "### on"; vm 'grab-probe.py "E2E Power Array" "E2E Hotkeys"'; input filter-on
  rc off; sleep 1
  echo "### off"; vm 'grab-probe.py "E2E Power Array" "E2E Hotkeys"'
  rc_end
  vm 'systemctl stop ukeys'
}

# 7: the stale-state check of a fresh --server is still running when a peer turns privacy mode on.
# An e2e-only gate (/run/e2e-repair-hold) holds the check until 3 s after the request. It must not
# undo the new blackout: no frame shows the desktop (VKMS CRC), X11 restores the user's own gamma
# afterwards, KDE keeps its script (an X11 popup stays under the overlay).
XOUT='$(xrandr | awk "/ connected/{print \$1; exit}")'
race() {
  local t=$1 rel
  mon "sendkey shift" >/dev/null; mon "mouse_move 5 5" >/dev/null; sleep 1
  if [ "$DE" = x11 ]; then
    sess "xrandr --output $XOUT --gamma 0.6:0.6:0.6"; echo "gamma before: $(sess 'xrandr --verbose | grep -m1 Gamma')"
  fi
  [ "$DE" = kde ] && vm 'cat > /tmp/ovr.py <<"PY"
import time, Xlib.display, Xlib.X
d = Xlib.display.Display(); s = d.screen()
w = s.root.create_window(100, 100, 1500, 900, 0, s.root_depth, background_pixel=s.white_pixel, override_redirect=True)
w.map(); d.flush(); time.sleep(8)
PY'
  # The old --server can still listen for a moment after the restart: wait for a new listener.
  # [r]: the service kills every process whose command line matches "rustdesk +--server".
  vm 'old=$(pgrep -f "^/usr/share/rustdesk/[r]ustdesk --server" | head -1); touch /run/e2e-repair-hold; systemctl restart rustdesk
for i in $(seq 1 40); do sleep 1; p=$(ss -ltnpH "sport = :21118" | grep -o "pid=[0-9]*" | head -1 | cut -d= -f2); [ -n "$p" ] && [ "$p" != "$old" ] && break; done
echo "new listener pid=$p (old $old) after ${i}s"; sleep 3; pgrep -a -f "[r]ustdesk --server"'
  rc_start race-$t
  rc login
  grep -q "LOGIN ok" $RCL || { sleep 5; rc login; }
  (sleep 3; vm 'rm -f /run/e2e-repair-hold; echo "hold released $(date +%T.%N)"') > $W/release.log 2>&1 &
  rel=$!
  echo "on requested $(vm 'date +%T.%N')"
  rc on
  echo "on replied $(vm 'date +%T.%N')"
  if [ "$DE" = kde ]; then
    wait $rel; cat $W/release.log; sleep 3
    echo "script loaded: $(sess 'qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.isScriptLoaded rustdesk-privacy')"
    screen race-$t-on
    sess_bg ovr 'DISPLAY=:1 python3 /tmp/ovr.py'; sleep 3; screen race-$t-x11popup
  else
    vm 'vkms-crcrun 6'
    wait $rel; cat $W/release.log
    screen race-$t-on
  fi
  rc shot race-$t-remote
  rc off; sleep 2; screen race-$t-off
  [ "$DE" = x11 ] && echo "gamma after off: $(sess 'xrandr --verbose | grep -m1 Gamma')"
  rc_end
  rdlogs "Privacy mode|E2E" 12
  [ "$DE" = x11 ] && sess "xrandr --output $XOUT --gamma 1:1:1"
  vm 'rm -f /run/e2e-repair-hold'
}

# 8: the service stops while privacy mode is on: `systemctl stop`, the Arch package's removal, or the
# deb prerm (which deletes /usr/bin/rustdesk before it stops the service). The stop kills --server
# before it can restore; the PR's unit runs the stale-state check from ExecStopPost.
stopped() { # $1 = tag, $2 = stop|pacman|deb
  ev_start
  rc_start stop-$1-$2
  rc login
  grep -q "LOGIN ok" $RCL || { sleep 5; rc login; }
  rc on; sleep 1; screen $1-$2-on; input $1-$2-on
  echo "marker while on: $(vm 'ls /tmp/RustDesk-service/ipc_uinput_privacy 2>&1')"
  echo "ExecStopPost: $(vm 'systemctl show rustdesk -p ExecStopPost --value' | grep -o 'argv\[\]=[^;]*' || echo none)"
  case $2 in
    stop) vm 'echo "stop $(date +%T.%N)"; time systemctl stop rustdesk; echo "stopped $(date +%T.%N)"' ;;
    pacman) vm 'echo "remove $(date +%T.%N)"; time pacman -R --noconfirm rustdesk > /tmp/pacman-rm.log 2>&1; echo "pacman=$? $(date +%T.%N)"; tail -3 /tmp/pacman-rm.log' ;;
    deb) vmcp $F/prerm root@127.0.0.1:/root/prerm
      vm 'echo "prerm $(date +%T.%N)"; time bash /root/prerm remove; echo "prerm=$? $(date +%T.%N)"; ls -l /usr/bin/rustdesk 2>&1 | tail -1' ;;
  esac
  vm 'pgrep -a -f "[r]ustdesk --" || echo "no rustdesk process left"'
  echo "marker after stop: $(vm 'ls /tmp/RustDesk-service/ipc_uinput_privacy 2>&1')"
  sleep 1; input $1-$2-stopped
  local i; for i in 1 2 3 4; do screen $1-$2-stopped-$i; sleep 1; done
  [ "$DE" = x11 ] && echo "gamma: $(sess 'xrandr --verbose | grep -m1 Gamma')"
  rc_end
  vm 'systemctl show rustdesk -p ExecStopPost --value 2>/dev/null | grep -o "start_time=[^;]*; stop_time=[^;]*;.*" | tail -1'
  vm 'for f in /root/.local/share/logs/RustDesk/repair-privacy-mode/*.log /home/alice/.local/share/logs/RustDesk/repair-privacy-mode/*.log; do [ -f "$f" ] && { echo "== $f"; grep -v -i "password\|DEBUG" "$f" | tail -6; }; done; true'
}

# The PR's unit (ExecStopPost); the nightly package installs the one from before it.
pr_unit() {
  vmcp $F/rustdesk.service root@127.0.0.1:/etc/systemd/system/rustdesk.service
  vm 'systemctl daemon-reload; systemctl show rustdesk -p ExecStopPost --value | grep -o "argv\[\]=[^;]*"'
}

# After `stopped`: the package back if it was removed, library /root/$2, the PR's unit if PR_UNIT is
# set, the service started again (its new --server repairs what the old unit left black).
restore_rd() { # $1 = stop|pacman|deb, $2 = library
  [ "$1" = stop ] || vm 'pacman -U --noconfirm /root/nightly.pkg.tar.zst > /tmp/pacman-re.log 2>&1; echo pacman=$?; ls -l /usr/bin/rustdesk'
  [ -n "${PR_UNIT:-}" ] && pr_unit
  vm "systemctl stop rustdesk; sleep 2; cp /root/$2 /usr/share/rustdesk/lib/librustdesk.so && sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl enable -q rustdesk; systemctl start rustdesk"
  vm 'for i in $(seq 1 40); do sleep 1; ss -ltnH "sport = :21118" | grep -q . && break; done; echo "listening after ${i}s"; sleep 4; pgrep -a -f "[r]ustdesk --server"'
  screen restored-$1
}

# 9: what the unit costs when privacy mode was never on: two restarts, then a reboot whose stop
# the previous boot's journal times.
stop_timing() {
  vm 'for i in 1 2; do /usr/bin/time -f "restart %e s" systemctl restart rustdesk; sleep 12; done 2>&1'
  vm 'systemctl show rustdesk -p ExecStopPost --value | grep -o "start_time=[^;]*; stop_time=[^;]*;.*"'
  vm 'systemctl reboot' || true
  sleep 20; wait_ssh; sleep 45
  vm 'journalctl -b -1 -o short-precise --no-pager | grep -E "Stopping (rustdesk|RustDesk)|Stopped (rustdesk|RustDesk)|rustdesk.service: (Deactivated|Consumed|Control process)|systemd-shutdown|Reached target.*(Shutdown|Power-Off|Reboot)" | tail -8'
  vm 'journalctl -b -1 -o short-precise --no-pager | grep -E "rustdesk|RustDesk" | tail -6'
}

# 9b: stop cost of the unit without privacy mode (no marker), then with a stale marker (the
# session lookup it saves), then a reboot timed from the previous boot's journal.
stop_timing2() {
  vm 'for i in 1 2 3; do echo "restart, no marker: $( { time systemctl restart rustdesk; } 2>&1 | grep real)"; sleep 12; done'
  vm 'systemctl show rustdesk -p ExecStopPost --value | grep -o "start_time=[^;]*; stop_time=[^;]*;.*"'
  vm 'touch /tmp/RustDesk-service/ipc_uinput_privacy; echo "restart, stale marker: $( { time systemctl restart rustdesk; } 2>&1 | grep real)"; ls /tmp/RustDesk-service/ipc_uinput_privacy 2>&1; sleep 12'
  vm 'systemctl reboot' || true
  sleep 20; wait_ssh; sleep 45
  vm 'journalctl -b -1 -o short-precise --no-pager | grep -E "Stopping RustDesk|Stopped RustDesk|repair-privacy-mode" | tail -4'
}

# 10: the marker cannot be created (a directory in its place): turning on must fail and leave the
# screen and input alone.
marker_fail() {
  vm 'rm -f /tmp/RustDesk-service/ipc_uinput_privacy; mkdir /tmp/RustDesk-service/ipc_uinput_privacy'
  ev_start
  rc_start markerfail
  rc login
  grep -q "LOGIN ok" $RCL || { sleep 5; rc login; }
  rc on; sleep 1; screen markerfail-on; input markerfail-on
  rc_end
  vm 'rmdir /tmp/RustDesk-service/ipc_uinput_privacy'
  rdlogs "Privacy mode|marker" 8
}
