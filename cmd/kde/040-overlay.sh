source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
sess_bg konsole1 'konsole --nofork -e bash -c "cat > /tmp/typed-kde.txt"'
sleep 6
shot kde-01-base
sess 'spectacle -b -n -f -o /tmp/cap-base.png'; fetch /tmp/cap-base.png kde-cap-01-base.png
echo "### A: overlay + script, 45 s"
sess_bg probe1 "$P kwin --secs 45"
sleep 6; vm 'cat /tmp/probe1.log'
shot kde-02-on
sess 'spectacle -b -n -f -o /tmp/cap-on.png'; fetch /tmp/cap-on.png kde-cap-02-on.png
sess 'qdbus6 org.kde.plasmashell /org/kde/osdService org.kde.osdService.showText dialog-information "OSD TEST"'; sleep 0.7; shot kde-03-osd
vm 'uinput-type "RustDesk UInput Keyboard" "hello privacy\n"'; sleep 1; echo "typed through overlay: $(vm 'cat /tmp/typed-kde.txt')"
sess_bg konsole2 'konsole --nofork --fullscreen'; sleep 4; shot kde-04-fullscreen
sess 'spectacle -b -n -f -o /tmp/cap-fs.png'; fetch /tmp/cap-fs.png kde-cap-04-fullscreen.png
vm 'journalctl -M alice@ --user -b --no-pager 2>/dev/null | grep -i "rustdesk-privacy" | tail -5; journalctl -b --no-pager | grep -i "rustdesk-privacy" | tail -5'
sleep 30; vm 'cat /tmp/probe1.log'; shot kde-05-restored
vm 'systemctl -M alice@ --user stop konsole2' 2>/dev/null
echo "### B: kill -9"
sess_bg probe2 "$P kwin --secs 60"; sleep 6; shot kde-06-on2
vm 'pkill -9 -f "privacy-probe kwin"'; sleep 2; shot kde-07-killed
sess "$P kwin-unload"
echo "### C: overlay without exclusion (control)"
sess_bg probe3 "$P kwin-noscript --secs 15"; sleep 6
sess 'spectacle -b -n -f -o /tmp/cap-noscript.png'; fetch /tmp/cap-noscript.png kde-cap-08-noscript.png
sleep 12; vm 'cat /tmp/probe3.log'
echo "### D: input grab"
grab_test
