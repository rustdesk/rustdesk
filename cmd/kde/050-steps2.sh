source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
vm 'loginctl unlock-sessions'; sleep 3
sess 'kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false; kwriteconfig6 --file kscreenlockerrc --group Daemon --key Timeout 0; systemctl --user stop plasma-powerdevil.service; dbus-send --session --dest=org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver.SetActive boolean:false'
kdbg() {
  local nm=kdbg$RANDOM
  vm "cat > /tmp/$nm.js <<\"JS\"
try { for (const w of workspace.windowList()) print(\"KDBG \" + JSON.stringify({c: w.caption, rc: w.resourceClass, pid: w.pid, layer: w.layer, min: w.minimized, hidden: w.hidden, op: w.opacity, excl: w.excludeFromCapture, x: w.x, y: w.y, w: w.width, h: w.height})); } catch (e) { print(\"KDBG error \" + e); }
JS
chmod 644 /tmp/$nm.js"
  local since=$(vm 'date +%s')
  sess "id=\$(qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript /tmp/$nm.js $nm); echo script=\$id; qdbus6 org.kde.KWin /Scripting/Script\$id org.kde.kwin.Script.run; sleep 1; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript $nm"
  vm "journalctl -b --no-pager --since @$since -o cat | grep -E 'KDBG' | cut -c1-260"
}
st() { echo "-- $1: $(shot kde-t-$1 | sed 's/.*mean=//')"; }
st 00-unlocked
sess_bg probe6 "$P kwin --secs 240"; sleep 5; st 01-on
kdbg
sess 'spectacle -b -n -f -o /tmp/cap-t.png'; fetch /tmp/cap-t.png kde-t-cap.png; st 02-after-spectacle
sess_bg pcast3 'python3 /usr/local/bin/portal-cast.py /tmp/pcast3.png'; sleep 6; st 03-dialog
kdbg
sess 'python3 /usr/local/bin/kde-picker.py focus'; sleep 1; st 04-focus
mon 'sendkey spc' >/dev/null; sleep 2; st 05-space
sess 'python3 /usr/local/bin/kde-picker.py share'; sleep 6; st 06-share
vm 'cat /tmp/pcast3.log | cut -c1-200'; fetch /tmp/pcast3.png kde-t-pcast.png
kdbg
sess 'timeout 30 notify-send -u critical "CRITICAL TEST" "body"'; sleep 1; st 07-notify
vm 'uinput-type "RustDesk UInput Keyboard" "abc\n"'; sleep 1; st 08-typed
sess_bg konsole3 'konsole --nofork --fullscreen'; sleep 4; st 09-fullscreen
kdbg
vm 'cat /tmp/probe6.log' | grep -v globals
vm 'journalctl -b --no-pager --since "-2min" -o short-precise | grep -vE "systemd-run|Started \[systemd|AtSpiAdaptor|has no notify" | grep -iE "kwin|portal|layer|privacy|notif|plasma|screenlock" | tail -30 | cut -c1-220'
vm 'pkill -f "[p]rivacy-probe kwin"; pkill -f "[p]ortal-cast"; true'
