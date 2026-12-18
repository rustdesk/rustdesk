source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
PR_UNIT=1
legacy_lib lp-stop.diff || exit 1
for how in stop pacman deb; do echo "### fix (7653e1f4f), SetCrtcGamma backend, the PR unit: $how"; stopped legacy-fix $how; restore_rd $how lib-legacy.so; done
