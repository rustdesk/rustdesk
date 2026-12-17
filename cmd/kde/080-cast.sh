source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
vm 'loginctl unlock-sessions; pkill -f "[p]rivacy-probe"; true'; sleep 2
st() { echo "-- $1: $(shot kde-x-$1 | sed 's/.*mean=//')"; }
st 00-unlocked
sess_bg probe8 "$P kwin --secs 200"; sleep 5; vm 'grep -E "script|ACK|BLACKOUT" /tmp/probe8.log'
st 01-on
sess 'spectacle -b -n -f -o /tmp/cap-x.png'; fetch /tmp/cap-x.png kde-x-cap.png
vm 'rm -f /tmp/pc-*.png'
sess_bg pcast5 'python3 /usr/local/bin/portal-cast.py /tmp/pc-%03d.png 40'
for i in 1 2 3 4 5 6; do sleep 3; st 02-dialog-$i; done
sess 'python3 /usr/local/bin/kde-picker.py share' | grep press
for i in $(seq 1 10); do sleep 3; st 03-cast-$i; done
sleep 12; vm 'cat /tmp/pcast5.log | cut -c1-160; ls /tmp/pc-*.png | wc -l'
for f in $(vm 'ls /tmp/pc-*.png' | sed -n '1p;5p;10p;$p'); do fetch $f kde-x-$(basename $f); done
sess_bg ns2 'timeout 30 notify-send -u critical "CRITICAL TEST" "body"'
for i in 1 2 3 4 5 6 7 8 9; do sleep 3; st 04-notify-$i; done
sess_bg konsole5 'konsole --nofork --fullscreen'; sleep 4; st 05-fullscreen
vm 'grep -v globals /tmp/probe8.log'
vm 'pkill -f "[p]rivacy-probe kwin"; true'
