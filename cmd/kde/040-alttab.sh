source $HOME/w/src/lib/common.sh
# Alt+Tab over the overlay: is it the highlightwindow effect? And can the KWin script reload the
# unloaded effects itself when all overlay windows are gone (crash of the client)?
P=/usr/local/bin/privacy-probe
E='qdbus6 org.kde.KWin /Effects org.kde.kwin.Effects'
st() { echo "-- $1: $(shot kde-t-$1 | sed 's/.*mean=//')"; }
kjs() { sess "qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript $1 >/dev/null; sleep 0.5; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript $2 $1; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start"; }
fx() { for f in overview windowview tileseditor highlightwindow; do echo -n "$f=$(sess "$E.isEffectLoaded $f") "; done; echo; }
vm 'pkill -f "[p]rivacy-probe"; true'; sleep 2
alttab() { mon "sendkey alt-tab 5000" >/dev/null; for t in 1 2 3 4 5 6; do sleep 0.8; st $1-$t; done; sleep 3; }
echo "### no privacy"; alttab none
sess_bg probeT "$P kwin --secs 900"; sleep 6
PID=$(vm 'pgrep -f "^/usr/local/bin/privacy-probe kwin" | head -1'); echo "probe pid $PID"
vm "cat > /tmp/guard.js <<JS
const PID = $PID;
const EFFECTS = ['overview', 'windowview', 'tileseditor', 'highlightwindow'];
const ours = [];
function add(w) {
  if (w.pid === PID) {
    ours.push(w);
    workspace.windowList().forEach(function (x) { if (x.pid !== PID) workspace.constrain(x, w); });
  } else {
    ours.forEach(function (o) { workspace.constrain(w, o); });
  }
}
workspace.windowList().forEach(add);
workspace.windowAdded.connect(add);
workspace.windowRemoved.connect(function (w) {
  const i = ours.indexOf(w);
  if (i < 0) return;
  ours.splice(i, 1);
  if (ours.length === 0) {
    print('e2e-guard restoring effects');
    EFFECTS.forEach(function (n) { callDBus('org.kde.KWin', '/Effects', 'org.kde.kwin.Effects', 'loadEffect', n); });
  }
});
JS"
kjs e2e-guard /tmp/guard.js; sleep 2; st on
echo "effects: $(fx)"
echo "### overlay + guard, highlightwindow loaded"; alttab hl
sess "$E.unloadEffect highlightwindow"; echo "effects: $(fx)"
echo "### overlay + guard, highlightwindow unloaded"; alttab nohl
echo "### debug console alone"
sess "qdbus6 org.kde.KWin /KWin org.kde.KWin.showDebugConsole" >/dev/null 2>&1
for t in 1 2 3; do sleep 1; st console-$t; done
vm 'cat > /tmp/close.js <<"JS"
workspace.windowList().forEach(function (w) { if (w.caption.indexOf("Debug Console") >= 0) w.closeWindow(); });
JS'
kjs e2e-close /tmp/close.js >/dev/null; sleep 1
echo "### crash: unload the scene effects, kill -9 the client, the script reloads them"
for f in overview windowview tileseditor; do sess "$E.unloadEffect $f" >/dev/null; done
echo "before kill: $(fx)"
vm 'pkill -9 -f "[p]rivacy-probe kwin"; true'; sleep 3; st killed
echo "after kill: $(fx)"
vm 'journalctl -b --no-pager -o cat | grep -E "e2e-guard" | tail -5'
