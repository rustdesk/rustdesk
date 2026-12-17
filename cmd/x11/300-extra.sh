source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=x11
echo "### another program resets the gamma while privacy mode is on"
rc_start gamma
rc login; rc on; sleep 1; screen gamma-on
sess 'xrandr --output $(xrandr | awk "/ connected/{print \$1; exit}") --gamma 1:1:1'; vm 'vkms-crc 1'
sleep 1; screen gamma-rewritten
rc off; sleep 1; screen gamma-off
rc_end
