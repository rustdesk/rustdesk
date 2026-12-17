source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=sway
echo "### an output without gamma appears while privacy mode is on: privacy mode ends, the peer is told"
ev_start
rc_start hotplug
rc login; rc on; sleep 1; screen hotplug-on
sess 'swaymsg create_output; swaymsg -t get_outputs | grep -E "\"name\""'
rc pump 4
screen hotplug-after; input hotplug-after
rc_end
rdlogs "Privacy mode" 6
unplug_headless
