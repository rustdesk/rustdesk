source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=hyprland
echo '### second pass: 0bc4581f1'
rebuild_pr lp-stop.diff && pr_unit && vm_rd_pr Y
