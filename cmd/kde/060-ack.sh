source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
update_probe
vmcp $F/portal-cast.py $F/kde-picker.py root@127.0.0.1:/usr/local/bin/
vm 'pkill -f "[p]rivacy-probe"; pkill -f "[p]ortal-cast"; true'
sess 'kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false'
kdbg() {
  local nm=kdbg$RANDOM
  vm "cat > /tmp/$nm.js <<\"JS\"
try { for (const w of workspace.windowList()) if (w.layer >= 5 || w.resourceClass == \"privacy-probe\") print(\"KDBG \" + JSON.stringify({c: w.caption, rc: w.resourceClass, pid: w.pid, layer: w.layer, excl: w.excludeFromCapture, x: w.x, w: w.width})); } catch (e) { print(\"KDBG error \" + e); }
JS
chmod 644 /tmp/$nm.js"
  local since=$(vm 'date +%s')
  sess "id=\$(qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript /tmp/$nm.js $nm); qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start; sleep 1; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript $nm >/dev/null"
  vm "journalctl -b --no-pager --since @$since -o cat | grep -E 'KDBG' | cut -c1-200"
}
st() { echo "-- $1: $(shot kde-u-$1 | sed 's/.*mean=//')"; }
echo "### id collision setup"
vm 'echo "print(\"dummyA\")" > /tmp/dA.js; echo "print(\"dummyB\")" > /tmp/dB.js; chmod 644 /tmp/dA.js /tmp/dB.js'
sess 'qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript /tmp/dA.js dummyA; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript /tmp/dB.js dummyB; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start; sleep 1; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript dummyA; sleep 1'
echo "### probe with ack"
sess_bg probe7 "$P kwin --secs 200"; sleep 5; vm 'grep -v globals /tmp/probe7.log'
st 01-on
kdbg
sess 'spectacle -b -n -f -o /tmp/cap-u.png'; fetch /tmp/cap-u.png kde-u-cap.png
echo "### portal dialog open (live previews), then a 40 s cast"
vm 'rm -f /tmp/pc-*.png'
sess_bg pcast4 'python3 /usr/local/bin/portal-cast.py /tmp/pc-%03d.png 40'
for i in 1 2 3 4 5 6; do sleep 3; st 02-dialog-$i; done
sess 'python3 /usr/local/bin/kde-picker.py share' | grep press
for i in $(seq 1 10); do sleep 3; st 03-cast-$i; done
sleep 12; vm 'cat /tmp/pcast4.log | cut -c1-160; ls /tmp/pc-*.png | wc -l'
for f in $(vm 'ls /tmp/pc-*.png' | sed -n '1p;5p;10p;$p'); do fetch $f kde-u-$(basename $f); done
kdbg
echo "### notify-send activation (no plasmashell)"
sess_bg ns 'timeout 30 notify-send -u critical "CRITICAL TEST" "body"'
for i in 1 2 3 4 5 6 7 8 9; do sleep 3; st 04-notify-$i; done
sess_bg konsole4 'konsole --nofork --fullscreen'; sleep 4; st 05-fullscreen
kdbg
vm 'grep -v globals /tmp/probe7.log'
vm 'journalctl -b --no-pager --since "-4min" -o short-precise | grep -vE "systemd-run|Started \[systemd|AtSpiAdaptor|has no notify|KDBG" | grep -iE "kwin|portal|privacy|notif|dummy|script" | tail -25 | cut -c1-220'
vm 'pkill -f "[p]rivacy-probe kwin"; true'
