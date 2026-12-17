source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
sess "$P mutter-dump"; sess "colormgr get-devices-by-kind display" | grep -iE "Device ID|Profile|Model"
CON=$(sess "$P mutter-dump" | awk '/output id/ && !/crtc -1/ {print $NF; exit}'); echo "connector=$CON"
cast() { sess "python3 /usr/local/bin/mutter-cast.py $CON /tmp/$1.png"; fetch /tmp/$1.png gnome-$1.png; }
echo "### base"; vm 'vkms-crc 3'; cast cast-01-base
echo "### A: calibration, identity then Stop"
sess_bg cal1 "$P mutter-cal --secs 25"; sleep 5; vm 'cat /tmp/cal1.log; vkms-crc 3'; cast cast-02-cal-on
sess "$P mutter-dump"; sess "colormgr get-devices-by-kind display" | grep -iE "Device ID|Profile|Model"
sleep 23; vm 'cat /tmp/cal1.log; vkms-crc 3'
echo "### B: calibration, Stop only (unprofiled restore check)"
sess_bg cal2 "$P mutter-cal --secs 6 --stop-only"; sleep 10; vm 'cat /tmp/cal2.log; vkms-crc 3'; sess "$P mutter-dump"
sess "$P mutter-repair"; vm 'vkms-crc 3'
echo "### C: calibration, kill -9"
sess_bg cal3 "$P mutter-cal --secs 60"; sleep 5; vm 'vkms-crc 2; pkill -9 -f "[p]rivacy-probe mutter-cal"'; sleep 3; vm 'vkms-crc 3'; sess "$P mutter-dump"
sess "$P mutter-repair"; vm 'vkms-crc 3'
echo "### D: legacy SetCrtcGamma with night light turned on mid-way"
sess_bg leg "$P mutter-legacy --secs 30"; sleep 4; vm 'vkms-crc 3'; cast cast-03-legacy-on
sess 'S=org.gnome.settings-daemon.plugins.color; gsettings set $S night-light-schedule-automatic false; gsettings set $S night-light-schedule-from 0.0; gsettings set $S night-light-schedule-to 23.99; gsettings set $S night-light-temperature 2700; gsettings set $S night-light-enabled true'
for i in 1 2 3 4; do vm 'vkms-crc 2'; done
sleep 12; vm 'cat /tmp/leg.log; vkms-crc 3'
echo "### E: calibration while night light is on"
sess_bg cal4 "$P mutter-cal --secs 15"; sleep 4; for i in 1 2 3; do vm 'vkms-crc 2'; done
sess 'gsettings set org.gnome.settings-daemon.plugins.color night-light-temperature 4000'; vm 'vkms-crc 2'
sleep 10; vm 'cat /tmp/cal4.log; vkms-crc 3'; sess "$P mutter-dump"
sess 'gsettings set org.gnome.settings-daemon.plugins.color night-light-enabled false'
echo "### F: XWayland gamma"
sess "DISPLAY=:0 $P x11-dump"
echo "### G: input grab"
grab_test
