source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=hyprland
echo '### second pass: f9f488f94'
rebuild_pr lp-stop.diff && pr_unit && vm_rd_pr Y
