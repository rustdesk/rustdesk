source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
PR_UNIT=1
echo '### fix (0bc4581f1), calibration backend: stop'
stopped calib-fix3 stop; restore_rd stop lib-pr.so
legacy_lib lp-stop.diff || exit 1
for how in stop pacman deb; do echo "### fix (0bc4581f1), SetCrtcGamma backend, the PR unit: $how"; stopped legacy-fix3 $how; restore_rd $how lib-legacy.so; done
vm_rd_pr Y
