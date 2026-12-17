source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
vmcp $F/kde-picker.py root@127.0.0.1:/usr/local/bin/
kdbg() {
  vm 'cat > /tmp/kdbg.js <<"JS"
try {
for (const w of workspace.windowList()) print("KDBG " + JSON.stringify({c: w.caption, rc: w.resourceClass, pid: w.pid, layer: w.layer, min: w.minimized, hidden: w.hidden, op: w.opacity, excl: w.excludeFromCapture, x: w.x, y: w.y, w: w.width, h: w.height}));
} catch (e) { print("KDBG error " + e); }
JS
chmod 644 /tmp/kdbg.js'
  local since=$(vm 'date +%s')
  sess 'dbus-send --session --dest=org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript string:kdbg; id=$(dbus-send --session --print-reply=literal --dest=org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript string:/tmp/kdbg.js string:kdbg | awk "{print \$2}"); echo script=$id; dbus-send --session --dest=org.kde.KWin /Scripting/Script$id org.kde.kwin.Script.run; sleep 1'
  vm "journalctl -b --no-pager --since @$since -o cat | grep -iE 'KDBG|kdbg|script' | cut -c1-300"
}
st() { echo "-- $1: $(shot kde-s-$1 | sed 's/.*mean=//')"; }
sess_bg probe5 "$P kwin --secs 200"; sleep 5; st 01-on
kdbg
sess_bg pcast2 'python3 /usr/local/bin/portal-cast.py /tmp/pcast2.png'; sleep 6; st 02-dialog
kdbg
sess 'python3 /usr/local/bin/kde-picker.py focus'; sleep 1; st 03-focus
mon 'sendkey spc' >/dev/null; sleep 2; st 04-space
sess 'python3 /usr/local/bin/kde-picker.py share'; sleep 6; st 05-share
vm 'cat /tmp/pcast2.log'; fetch /tmp/pcast2.png kde-pcast2.png
kdbg
sess 'qdbus6 org.kde.plasmashell /org/kde/osdService org.kde.osdService.volumeChanged 50 100'; sleep 1; st 06-osd
sess 'timeout 30 notify-send -u critical "CRITICAL TEST" "body"'; sleep 1; st 07-notify
kdbg
vm 'journalctl -b --no-pager --since "-3min" -o short-precise | grep -vE "systemd-run|Started \[systemd" | grep -iE "kwin|portal|layer|privacy|notif|plasma" | tail -40 | cut -c1-250'
vm 'pkill -f "[p]rivacy-probe kwin"; pkill -f "[p]ortal-cast"'
