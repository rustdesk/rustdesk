source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=x11
PR_UNIT=1
for how in stop pacman deb; do echo "### fix (0bc4581f1), the PR unit: $how"; stopped fix3 $how; restore_rd $how lib-pr.so; done
