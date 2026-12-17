source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
vm 'loginctl unlock-sessions; pkill -f "[p]rivacy-probe"; true'; sleep 2
st() { echo "-- $1: $(shot kde-g-$1 | sed 's/.*mean=//')"; }
sess_bg probeG "$P kwin --secs 120"; sleep 5; st 00-on
sess "qdbus6 org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.invokeShortcut 'Edit Tiles'" 2>&1 | tail -1; sleep 1.5; st tiles
sess "qdbus6 org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.invokeShortcut 'Edit Tiles'" >/dev/null 2>&1; mon 'sendkey esc' >/dev/null; sleep 1.5; st tiles-off
vm 'loginctl lock-sessions'; sleep 4; st locked
vm 'loginctl unlock-sessions'; sleep 4; st unlocked
sleep 5; st unlocked-5s
vm 'grep -v globals /tmp/probeG.log | tail -3; pkill -f "[p]rivacy-probe kwin"; true'
