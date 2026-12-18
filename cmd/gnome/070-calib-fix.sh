source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
PR_UNIT=1
echo '### fix (7653e1f4f), calibration backend, the PR unit: systemctl stop'
stopped calib-fix stop; restore_rd stop lib-pr.so
