source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=hyprland
PR_UNIT=1
echo '### fix (0bc4581f1), the PR unit: stop (clock running)'
stopped fix3b stop
restore_rd stop lib-pr.so
