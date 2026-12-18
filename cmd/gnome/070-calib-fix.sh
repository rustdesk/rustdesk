source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
PR_UNIT=1
echo '### fix (b82968c5e), calibration backend, the PR unit: systemctl stop'
stopped calib-fix stop; restore_rd stop lib-pr.so
