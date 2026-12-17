source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
vm 'loginctl unlock-sessions; pkill -f "[p]rivacy-probe"; true'; sleep 2
st() { echo "-- $1: $(shot kde-f-$1 | sed 's/.*mean=//')"; }
E='qdbus6 org.kde.KWin /Effects'
sess "$E org.kde.kwin.Effects.loadedEffects" | tr '\n' ' '; echo
sess "$E org.kde.kwin.Effects.listOfEffects" | tr '\n' ' '; echo
sess_bg probeF "$P kwin --secs 300"; sleep 5; st 00-on
trig() { # $1 shortcut
  sess "qdbus6 org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.invokeShortcut '$1'" >/dev/null 2>&1
  sleep 1.5; st "$2-${1// /_}"
  sess "qdbus6 org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.invokeShortcut '$1'" >/dev/null 2>&1; sleep 1.5
}
echo "### with effects loaded"
for sc in Overview "Grid View" "Cycle Overview" "Expose" "ExposeClass"; do trig "$sc" loaded; done
echo "### unload"
for fx in overview windowview; do sess "$E org.kde.kwin.Effects.unloadEffect $fx"; echo "$fx loaded=$(sess "$E org.kde.kwin.Effects.isEffectLoaded $fx")"; done
for sc in Overview "Grid View" "Cycle Overview" "Expose" "ExposeClass"; do trig "$sc" unloaded; done
echo "### top-left hot corner via uinput absolute pointer"
vm 'cat > /tmp/corner.py <<"PY"
import time
from evdev import UInput, AbsInfo, ecodes as e
cap = {e.EV_KEY: [e.BTN_LEFT], e.EV_ABS: [(e.ABS_X, AbsInfo(0, 0, 65535, 0, 0, 0)), (e.ABS_Y, AbsInfo(0, 0, 65535, 0, 0, 0))]}
ui = UInput(cap, name="RustDesk UInput Mouse-test", input_props=[e.INPUT_PROP_DIRECT])
time.sleep(2)
for x, y in [(30000, 30000), (0, 0), (0, 0)]:
    ui.write(e.EV_ABS, e.ABS_X, x); ui.write(e.EV_ABS, e.ABS_Y, y); ui.syn(); time.sleep(0.4)
time.sleep(1.5)
ui.close()
PY'
vm 'python3 /tmp/corner.py' & sleep 4.5; st corner-unloaded; wait
echo "### reload"
for fx in overview windowview; do sess "$E org.kde.kwin.Effects.loadEffect $fx"; done
sess "$E org.kde.kwin.Effects.loadedEffects" | tr '\n' ' '; echo
vm 'python3 /tmp/corner.py' & sleep 4.5; st corner-loaded; wait
sleep 2; trig Overview reloaded
vm 'pkill -f "[p]rivacy-probe kwin"; true'
