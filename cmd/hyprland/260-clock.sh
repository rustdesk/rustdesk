source $HOME/w/src/lib/common.sh
DE=hyprland
echo '### the clock terminal after the reboot'
vm 'pgrep -a foot; pgrep -a watch' || echo 'no foot'
sess_bg clock 'foot -e watch -n 0.3 date'; sleep 4
vm 'pgrep -a foot'
