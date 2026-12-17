source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
sess "$P x11-dump"
cap() { sess "import -window root /tmp/$1.png"; fetch /tmp/$1.png x11-$1.png; }
echo "### base"; vm 'vkms-crc 3'; cap cap-01-base
echo "### A: RandR zero, restore"
sess_bg x1 "$P x11 --secs 20"; sleep 4; vm 'cat /tmp/x1.log; vkms-crc 3'; cap cap-02-on
echo "other gamma writer mid-way:"; sess 'xrandr --output $(xrandr | awk "/ connected/{print \$1; exit}") --gamma 1:1:1'; vm 'vkms-crc 1'; sleep 1; vm 'vkms-crc 2'
sleep 16; vm 'cat /tmp/x1.log; vkms-crc 3'
echo "### B: kill -9 then repair"
sess_bg x2 "$P x11 --secs 60"; sleep 4; vm 'pkill -9 -f "[p]rivacy-probe x11"'; sleep 2; vm 'vkms-crc 3'; sess "$P x11-dump"
sess "$P x11-repair"; vm 'vkms-crc 3'
echo "### C: input grab"
grab_test
