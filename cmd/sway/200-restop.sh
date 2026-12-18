source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=sway
rebuild_pr lp-stop.diff && pr_unit && vm_rd_pr Y
