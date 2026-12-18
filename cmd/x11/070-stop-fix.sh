source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=x11
PR_UNIT=1
for how in stop pacman deb; do echo "### fix (7653e1f4f), the PR unit: $how"; stopped fix $how; restore_rd $how lib-pr.so; done
