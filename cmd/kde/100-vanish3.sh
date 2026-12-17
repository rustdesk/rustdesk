source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
vmcp $F/privacy-probe-r1 root@127.0.0.1:/usr/local/bin/; vm 'chmod 755 /usr/local/bin/privacy-probe-r1'
vm 'loginctl unlock-sessions; pkill -f "[p]rivacy-probe"; pkill -f "[p]ortal-cast"; true'; sleep 2
st() { echo "-- $1: $(shot kde-z-$1 | sed 's/.*mean=//')"; }
run_seq() { # $1 = tag
  sess 'spectacle -b -n -f -o /tmp/cap-z.png'; fetch /tmp/cap-z.png kde-z-$1-cap.png
  sess_bg pc$1 'python3 /usr/local/bin/portal-cast.py /tmp/pc.png'; sleep 6; st $1-dialog
  sess 'python3 /usr/local/bin/kde-picker.py focus' | tail -1; mon 'sendkey spc' >/dev/null; sleep 1
  sess 'python3 /usr/local/bin/kde-picker.py dump' > /dev/null; st $1-dumped
  sess 'qdbus6 org.kde.plasmashell /org/kde/osdService org.kde.osdService.volumeChanged 50 100' 2>&1 | tail -1; st $1-osd
  sess_bg ns$1 'timeout 30 notify-send -u critical "CRITICAL TEST" "body"'
  for i in $(seq 1 12); do sleep 3; st $1-n$i; done
  vm 'pkill -f "[p]ortal-cast"; true'; sleep 2; st $1-end
}
echo "### C: current probe"
sess_bg probeC "$P kwin --secs 70"; sleep 5; st C-on
run_seq C
vm 'grep -v globals /tmp/probeC.log | tail -4'; sleep 8
echo "### D: round-1 probe binary"
sess_bg probeD "/usr/local/bin/privacy-probe-r1 kwin --secs 70"; sleep 6; st D-on
run_seq D
vm 'grep -v globals /tmp/probeD.log | tail -4'
vm 'journalctl -b --no-pager --since "-3min" -o short-precise | grep -vE "systemd-run|Started \[systemd|AtSpiAdaptor|has no notify|PipeWire remote|Stream error" | grep -iE "kwin|portal|privacy|notif|plasma" | tail -25 | cut -c1-220'
