source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
vm 'loginctl unlock-sessions; pkill -f "[p]rivacy-probe"; pkill -f "[p]ortal-cast"; true'; sleep 2
st() { echo "-- $1: $(shot kde-e-$1 | sed 's/.*mean=//')"; }
# watcher: log every state change of the probe's windows
vm 'cat > /tmp/kwatch.js <<"JS"
function watch(w) {
  if (w.resourceClass.indexOf("privacy-probe") < 0) return;
  const tag = "KWATCH " + w.internalId + " ";
  print(tag + "added layer=" + w.layer + " excl=" + w.excludeFromCapture);
  const sigs = ["hiddenChanged", "minimizedChanged", "opacityChanged", "layerChanged", "frameGeometryChanged", "outputChanged", "readyForPaintingChanged", "desktopsChanged", "activitiesChanged", "excludeFromCaptureChanged", "closed", "visibleChanged", "skipSwitcherChanged", "keepAboveChanged"];
  for (const s of sigs) { if (w[s] && w[s].connect) w[s].connect(function () { print(tag + s + " hidden=" + w.hidden + " min=" + w.minimized + " op=" + w.opacity + " layer=" + w.layer + " excl=" + w.excludeFromCapture + " geo=" + w.x + "," + w.y + "," + w.width + "x" + w.height); }); }
}
workspace.windowList().forEach(watch);
workspace.windowAdded.connect(watch);
workspace.windowRemoved.connect(function (w) { if (w.resourceClass.indexOf("privacy-probe") >= 0) print("KWATCH " + w.internalId + " removed"); });
JS
chmod 644 /tmp/kwatch.js'
sess 'qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript kwatch >/dev/null; sleep 0.5; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript /tmp/kwatch.js kwatch; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start'
sess 'qdbus6 org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.shortcutNames' | tr '\n' ' ' | head -c 3000; echo
sess_bg probeE "$P kwin --secs 600"; sleep 5; st 00-on
echo "### effects"
for sc in Overview "Expose" "ExposeAll" "Grid View" "Show Desktop" "Walk Through Windows" "view_zoom_in"; do
  sess "qdbus6 org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.invokeShortcut '$sc'" 2>&1 | tail -1
  sleep 1.5; st "fx-${sc// /_}"
  sess "qdbus6 org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.invokeShortcut '$sc'" >/dev/null 2>&1
  [ "$sc" = "Walk Through Windows" ] && mon 'sendkey esc' >/dev/null
  [ "$sc" = "view_zoom_in" ] && sess "qdbus6 org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.invokeShortcut view_actual_size" >/dev/null 2>&1
  sleep 1.5; st "fx-${sc// /_}-off"
done
echo "### soak 7 min: windows, portal dialogs, notifications, typing"
for r in $(seq 1 7); do
  sess_bg sk$r 'konsole --nofork'; sleep 3
  sess_bg sp$r 'timeout 25 python3 /usr/local/bin/portal-cast.py /tmp/sp.png'; sleep 5
  vm 'uinput-type "RustDesk UInput Keyboard" "ls\n"' 
  sess_bg sn$r 'timeout 20 notify-send "soak" "round"'
  for i in 1 2 3 4 5; do sleep 6; st soak-$r-$i; done
  vm "systemctl -M alice@ --user stop sk$r sp$r sn$r 2>/dev/null; true"
done
vm 'journalctl -b --no-pager --since "-12min" -o short-precise | grep -E "KWATCH" | cut -c1-260 | tail -60'
vm 'grep -v globals /tmp/probeE.log | tail -6; pkill -f "[p]rivacy-probe kwin"; true'
