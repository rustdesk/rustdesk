source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
kdbg() { # dump KWin's window list into the journal and print it
  vm 'cat > /tmp/kdbg.js <<"JS"
for (const w of workspace.windowList()) print("KDBG", JSON.stringify({c: w.caption, rc: w.resourceClass, pid: w.pid, layer: w.layer, min: w.minimized, hidden: w.hidden, op: w.opacity, excl: w.excludeFromCapture, x: w.x, y: w.y, w: w.width, h: w.height, out: w.output ? w.output.name : null, desk: w.desktops ? w.desktops.length : null, all: w.onAllDesktops, act: w.activities, del: w.deleted}));
print("KDBG outputs", workspace.screens.map(s => s.name + "@" + JSON.stringify(s.geometry)).join(" "));
print("KDBG active", workspace.activeWindow ? workspace.activeWindow.caption : null, "desk", workspace.currentDesktop ? workspace.currentDesktop.name : null, "act", workspace.currentActivity);
JS
chmod 644 /tmp/kdbg.js'
  local since=$(vm 'date +%s')
  sess 'id=$(dbus-send --session --print-reply=literal --dest=org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript string:/tmp/kdbg.js string:kdbg | awk "{print \$2}"); dbus-send --session --dest=org.kde.KWin /Scripting/Script$id org.kde.kwin.Script.run; sleep 1; dbus-send --session --dest=org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript string:kdbg'
  vm "journalctl -b --no-pager --since @$since -o cat | grep KDBG | cut -c1-400"
}
vm 'pgrep -a plasmashell; pgrep -a kwin; journalctl -b --no-pager -o cat --user-unit plasma-plasmashell 2>/dev/null | tail -5; journalctl -b --no-pager | grep -iE "plasmashell" | tail -8'
sess 'qdbus6 org.kde.plasmashell /org/kde/osdService' | head -30
sess 'busctl --user list | grep -iE "notif|plasma" '
echo "### idle overlay, shots every 5 s"
sess_bg probe4 "$P kwin --secs 150"; T0=$(date +%s)
for i in $(seq 1 14); do sleep 5; m=$(shot kde-v-$i | sed 's/.*mean=//'); echo "t=$(( $(date +%s)-T0 )) mean=$m"; done
kdbg
vm 'journalctl -b --no-pager --since "-90s" -o short-precise | grep -iE "kwin|layer|privacy|output|dpms|idle|powerdevil" | tail -30'
vm 'cat /tmp/probe4.log' | grep -v globals
