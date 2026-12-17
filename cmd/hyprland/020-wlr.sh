source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
echo "### base"; vm 'vkms-crc 3'; sess 'grim /tmp/cap-base.png'; fetch /tmp/cap-base.png hypr-cap-01-base.png
echo "### A: gamma control, restore by destroy"
sess_bg g1 "$P wlr --secs 20"; sleep 4; vm 'cat /tmp/g1.log; vkms-crc 3'; sess 'grim /tmp/cap-on.png'; fetch /tmp/cap-on.png hypr-cap-02-on.png
echo "second client while held:"; sess "$P wlr --secs 2"
sleep 18; vm 'cat /tmp/g1.log; vkms-crc 3'
echo "### B: kill -9"
sess_bg g2 "$P wlr --secs 60"; sleep 4; vm 'cat /tmp/g2.log; vkms-crc 2; pkill -9 -f "[p]rivacy-probe wlr"'; sleep 2; vm 'vkms-crc 3'
echo "### C: input grab"
grab_test
