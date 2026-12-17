source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
vm 'loginctl unlock-sessions; pkill -f "[p]rivacy-probe"; pkill -f "[p]ortal-cast"; pkill -f "[k]onsole --nofork --fullscreen"; true'; sleep 2
st() { echo "-- $1: $(shot kde-y-$1 | sed 's/.*mean=//')"; }
sess_bg probe9 "$P kwin --secs 280"; sleep 5; vm 'grep -E "ACK_RECV" /tmp/probe9.log'
st 00-on
echo "### A: dialog open 45 s, no keys"
sess_bg pcastA 'python3 /usr/local/bin/portal-cast.py /tmp/pcA.png'
for i in $(seq 1 15); do sleep 3; st A-$i; done
vm 'pkill -f "[p]ortal-cast"; true'; sleep 3; st A-closed
echo "### B: dialog + focus + space, 60 s"
sess_bg pcastB 'python3 /usr/local/bin/portal-cast.py /tmp/pcB.png'; sleep 6; st B-dialog
sess 'python3 /usr/local/bin/kde-picker.py focus' | tail -1
mon 'sendkey spc' >/dev/null
for i in $(seq 1 20); do sleep 3; st B-$i; done
sess 'python3 /usr/local/bin/kde-picker.py dump' | grep -vE "^\s*\[(filler|separator|label)\] ''" | head -40
vm 'cat /tmp/pcastB.log | cut -c1-200'
vm 'journalctl -b --no-pager --since "-2min" -o short-precise | grep -vE "systemd-run|Started \[systemd|AtSpiAdaptor|has no notify" | grep -iE "kwin|portal|privacy|region|virtual" | tail -25 | cut -c1-220'
vm 'grep -v globals /tmp/probe9.log | tail -5; pkill -f "[p]rivacy-probe kwin"; pkill -f "[p]ortal-cast"; true'
