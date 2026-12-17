source $HOME/w/src/lib/common.sh
# Which windows can appear above the privacy overlay (KWin OverlayLayer peers), and whether
# workspace.constrain(other, overlay) from a KWin script keeps the overlay on top.
P=/usr/local/bin/privacy-probe
st() { echo "-- $1: $(shot kde-s-$1 | sed 's/.*mean=//')"; }
vm 'loginctl unlock-sessions; pkill -f "[p]rivacy-probe"; true'
sess_bg inhib 'python3 -c "import dbus,time; b=dbus.SessionBus(); s=b.get_object(\"org.freedesktop.ScreenSaver\",\"/ScreenSaver\"); print(\"inhibit\", s.Inhibit(\"e2e\",\"test\",dbus_interface=\"org.freedesktop.ScreenSaver\"), flush=True); time.sleep(100000)"'
vm 'pgrep -a plasmashell || true; pgrep -a Xwayland || true; pacman -Q kwin plasma-workspace plasma-desktop spectacle 2>&1'
sess 'systemctl --user show-environment | grep -E "^(DISPLAY|WAYLAND_DISPLAY)="'
sess_bg term1 'konsole'; sleep 2; sess_bg term2 'konsole --separate'; sleep 4

vm 'cat > /tmp/ovr.py <<"PY"
import sys, time
from Xlib import X, display
d = display.Display(); s = d.screen()
w = s.root.create_window(80, 80, 1500, 900, 0, s.root_depth, X.InputOutput, X.CopyFromParent,
                         background_pixel=s.white_pixel, override_redirect=1)
w.map(); d.sync(); print("mapped", flush=True); time.sleep(float(sys.argv[1]))
PY
cat > /tmp/close.js <<"JS"
workspace.windowList().forEach(function (w) { if (w.caption.indexOf("Debug Console") >= 0) w.closeWindow(); });
JS'
kjs() { # $1 name, $2 file: (re)load a KWin script and start it
  sess "qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript $1 >/dev/null; sleep 0.5; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript $2 $1; qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start"
}
round() { # $1 tag
  mon "sendkey alt-tab 4000" >/dev/null; sleep 1.5; st $1-alttab; sleep 4
  sess "qdbus6 org.kde.KWin /KWin org.kde.KWin.showDebugConsole" >/dev/null 2>&1; sleep 2; st $1-debugconsole
  if [ "$1" = guard ]; then
    sess 'rm -f /tmp/cap.png; spectacle -b -n -f -o /tmp/cap.png; sleep 3; ls -la /tmp/cap.png'
    fetch /tmp/cap.png kde-s-guard-capture-with-console.png
  fi
  kjs e2e-close /tmp/close.js >/dev/null; sleep 1
  sess_bg ovr 'python3 /tmp/ovr.py 7'; sleep 3; st $1-x11popup; sleep 5
  sess_bg spec 'spectacle -r'; sleep 5; st $1-spectacle; vm 'pkill -x spectacle; true'; sleep 2
  sess 'notify-send -t 8000 "Secret title" "secret body text"'; sleep 2; st $1-notify
  sess "qdbus6 org.kde.plasmashell /org/kde/osdService org.kde.osdService.volumeChanged 50 100" >/dev/null 2>&1; sleep 0.7; st $1-osd
  sleep 8
}
echo "### no privacy: every trigger must change the screen"
st base; round none
echo "### overlay only"
sess_bg probeS "$P kwin --secs 600"; sleep 6; st on
round overlay
echo "### overlay + constrain guard"
PID=$(vm 'pgrep -f "^/usr/local/bin/privacy-probe kwin" | head -1')
echo "probe pid $PID"
vm "cat > /tmp/guard.js <<JS
const PID = $PID;
const ours = [];
function add(w) {
  if (w.pid === PID) {
    ours.push(w);
    workspace.windowList().forEach(function (x) { if (x.pid !== PID) workspace.constrain(x, w); });
    print('e2e-guard ours ' + w.caption);
  } else {
    ours.forEach(function (o) { workspace.constrain(w, o); });
    print('e2e-guard below ' + w.resourceClass + ' | ' + w.caption);
  }
}
workspace.windowList().forEach(add);
workspace.windowAdded.connect(add);
workspace.windowRemoved.connect(function (w) { const i = ours.indexOf(w); if (i >= 0) ours.splice(i, 1); });
JS"
kjs e2e-guard /tmp/guard.js; sleep 2; st guard-on
round guard
echo "### guard removed with the overlay: windows stack normally again"
vm 'pkill -f "[p]rivacy-probe kwin"; true'; sleep 3; st off
sess "qdbus6 org.kde.KWin /KWin org.kde.KWin.showDebugConsole" >/dev/null 2>&1; sleep 2; st off-debugconsole; kjs e2e-close /tmp/close.js >/dev/null
vm 'journalctl -b --no-pager -o cat | grep -E "e2e-guard|js:|rustdesk-privacy" | tail -40'
vm 'grep -v globals /tmp/probeS.log | tail -8'
