source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=hyprland
echo '### second pass: b82968c5e'
rebuild_pr lp-stop.diff && pr_unit && vm_rd_pr Y
