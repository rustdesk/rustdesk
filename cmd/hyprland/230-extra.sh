source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=hyprland
echo "### a gamma tool holds the outputs: privacy mode refuses before asking Hyprland"
sess_bg gs 'gammastep -P -O 4000'; sleep 4; vm 'pgrep -a gammastep'
rc_start tool
rc login; rc on; sleep 1; screen tool-on
vm 'pkill gammastep'; sleep 3
echo "### the tool is gone: privacy mode works on the same outputs"
rc on; sleep 1; screen tool-gone-on
rc off; sleep 1; screen tool-gone-off
echo "### a headless output appears while privacy mode is on"
ev_start
rc on; sleep 1; screen headless-on
sess 'hyprctl output create headless; hyprctl monitors | grep -E "^Monitor"'
rc pump 4
screen headless-after; input headless-after
rc_end
rdlogs "Privacy mode" 8
unplug_headless
